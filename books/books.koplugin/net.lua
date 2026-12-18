--[[--
Books: network. Every transfer runs in a forked subprocess (FFIUtil.runInSubProcess) that writes its result to a file;
the UI process only polls for the end, so a slow server never freezes the screen and a transfer can be cancelled.
fetchToFile and the tasks below run in the child; runJob, fetchPage, fetchCovers and download are called from the UI.
--]]--

local DataStorage = require("datastorage")
local FFIUtil = require("ffi/util")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end
local Logic = mod("logic")

local Net = {}

-- Children cannot set the UI's flags, so a child that found www.gutenberg.org failing (and the mirror working)
-- leaves this file; the UI reads it once the job ends and goes straight to the mirror for the rest of the session.
local MIRROR_FLAG = DataStorage:getDataDir() .. "/cache/books/mirror.flag"
os.remove(MIRROR_FLAG)
Net.mirror_first = false

local USER_AGENT = "KOReader-Books/1.0 (e-reader plugin; https://koreader.rocks)"
local MAX_REDIRECTS = 6
local POLL_SECONDS = 0.3
local PAGE_TIMEOUTS = { 15, 40 } -- block, total seconds: Gutendex can be slow
local COVER_TIMEOUTS = { 8, 20 }
local FILE_TIMEOUTS = { 20, 300 }

-- Validators: a captive portal or a maintenance page must never end up as a cover, a page or a book.
local VALID = {
    json = function(head) return head:match("^%s*{") ~= nil end,
    jpeg = function(head) return head:sub(1, 2) == "\255\216" end,
    epub = function(head) return head:sub(1, 2) == "PK" end,
}

local function readHead(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local head = f:read(16) or ""
    f:close()
    return head
end

-- Child only: progress for the UI in a small side file: "connect", then "wait" once the connection (TLS included)
-- is up; the UI reads received bytes from the .part file itself.
local function reporter(state_path)
    if not state_path then return function() end end
    return function(phase)
        local f = io.open(state_path, "wb")
        if f then f:write(phase) f:close() end
    end
end

-- A connection whose connect() reports "wait" once it is up (TLS included). LuaSec's https wrapper is a plain table;
-- a plain http socket is userdata, so it gets a small forwarding table.
local function reportingCreate(url, report)
    local make
    if url:match("^https://") then
        make = require("ssl.https").tcp({ url = url })
    else
        make = function()
            local sock = socket.tcp()
            return setmetatable({}, { __index = function(_, key)
                local v = sock[key]
                if type(v) ~= "function" then return v end
                return function(_, ...) return v(sock, ...) end
            end })
        end
    end
    return function()
        local conn = make()
        local connect = conn.connect
        conn.connect = function(c, host, port)
            local ok, err = connect(c, host, port)
            if ok then report("wait") end
            return ok, err
        end
        return conn
    end
end

--- Child process only. GET with manual redirects (LuaSocket does not follow https ones) into `path`, written through a
--- .part file and renamed once the body passes `kind`'s check. Returns true, or nil and a reason.
function Net.fetchToFile(url, path, kind, timeouts, report)
    report = report or function() end
    local part = path .. ".part"
    for _ = 1, MAX_REDIRECTS do
        local file = io.open(part, "wb")
        if not file then return nil, "cannot write " .. part end
        report("connect")
        socketutil:set_timeout(timeouts[1], timeouts[2])
        local ok, code, headers = pcall(function()
            return socket.skip(1, http.request{
                url = url,
                headers = { ["User-Agent"] = USER_AGENT, ["Accept-Encoding"] = "identity" },
                sink = ltn12.sink.file(file),
                redirect = false,
                create = reportingCreate(url, report),
            })
        end)
        socketutil:reset_timeout()
        if not ok then
            pcall(file.close, file)
            os.remove(part)
            return nil, tostring(code)
        end
        if code == 200 then
            if not VALID[kind](readHead(part) or "") then
                os.remove(part)
                return nil, "unexpected content"
            end
            os.remove(path)
            local renamed, err = os.rename(part, path)
            if not renamed then return nil, err end
            return true
        end
        os.remove(part)
        local location = headers and headers.location
        local redirect = code == 301 or code == 302 or code == 303 or code == 307 or code == 308
        if not (redirect and location) then return nil, "http " .. tostring(code) end
        -- Relative redirects are rare here; resolve against the host if one shows up.
        if location:sub(1, 1) == "/" then location = url:match("^(https?://[^/]+)") .. location end
        url = location
    end
    return nil, "too many redirects"
end

--- Child process only. fetchToFile, and for gutenberg.org files the same file from the mirror when the main host
--- fails (503, no connection, a maintenance page). mirror_first skips the main host. Returns ok, err, main_failed.
function Net.fetchGutenberg(url, path, kind, timeouts, report, mirror_first)
    local mirror = Logic.mirrorUrl(url)
    if not mirror then return Net.fetchToFile(url, path, kind, timeouts, report) end
    if not mirror_first then
        local ok, err = Net.fetchToFile(url, path, kind, timeouts, report)
        if ok then return true end
        logger.info("books: gutenberg.org failed (" .. tostring(err) .. "), trying the mirror")
    end
    local ok, err = Net.fetchToFile(mirror, path, kind, timeouts, report)
    if ok and not mirror_first then
        local f = io.open(MIRROR_FLAG, "wb")
        if f then f:close() end
    end
    return ok, err, not mirror_first
end

-- UI: picks up a child's note that the main host is failing.
local function readMirrorFlag()
    if lfs.attributes(MIRROR_FLAG, "mode") == "file" then
        os.remove(MIRROR_FLAG)
        if not Net.mirror_first then logger.info("books: using the Gutenberg mirror for this session") end
        Net.mirror_first = true
    end
end

--- UI process. Runs task in a subprocess and calls on_done() from the UI loop once it ends. on_tick() runs every poll.
--- Returns { cancel = function } (cancel kills the child and silences the callbacks).
function Net.runJob(task, on_done, on_tick)
    local job = { cancelled = false }
    local pid = FFIUtil.runInSubProcess(task)
    if not pid then
        logger.warn("books: cannot start subprocess")
        UIManager:nextTick(function() if not job.cancelled then on_done(false) end end)
        function job.cancel() job.cancelled = true end
        return job
    end
    local function poll()
        if FFIUtil.isSubProcessDone(pid) then
            if not job.cancelled then on_done(true) end
            return
        end
        if not job.cancelled and on_tick then on_tick() end
        UIManager:scheduleIn(POLL_SECONDS, poll)
    end
    function job.cancel()
        if job.cancelled then return end
        job.cancelled = true
        FFIUtil.terminateSubProcess(pid)
    end
    UIManager:scheduleIn(POLL_SECONDS, poll)
    return job
end

function Net.isConnected()
    return NetworkMgr:isConnected()
end

--- Runs callback now when connected, else after the Wi-Fi comes up (KOReader's own prompt decides, as a kit toast).
--- Never when declined. status(text) gets KOReader's steps in words ("Scanning for networks…"), status(nil) at the end.
function Net.whenConnected(callback, status)
    require("paper.online").whenConnected(callback, status)
end

--- One catalogue page into path. on_tick(phase, bytes) while it runs: phase "connect" or "wait", bytes received so
--- far; on_done(ok) where ok means the file now holds a JSON body.
function Net.fetchPage(url, path, on_done, on_tick)
    local state_path = path .. ".state"
    os.remove(state_path)
    return Net.runJob(function()
        local report = reporter(state_path)
        local ok, err = Net.fetchToFile(url, path, "json", PAGE_TIMEOUTS, report)
        -- Open Library sometimes resets a connection; one more try before giving up (never on a 4xx answer).
        if not ok and not tostring(err):match("^http 4") and not tostring(err):match("timeout") then
            logger.info("books: page failed (" .. tostring(err) .. "), trying once more")
            ok, err = Net.fetchToFile(url, path, "json", PAGE_TIMEOUTS, report)
        end
        if not ok then logger.warn("books: page failed (" .. tostring(err) .. "): " .. url) end
    end, function()
        os.remove(state_path)
        on_done(lfs.attributes(path, "mode") == "file")
    end, on_tick and function()
        local f = io.open(state_path, "rb")
        local phase = f and f:read("*a") or "connect"
        if f then f:close() end
        on_tick(phase, lfs.attributes(path .. ".part", "size") or 0)
    end)
end

--- jobs: list of { url, path, fail_path }. Fetched in order in one child, the mirror once the main host failed; a
--- failure on both leaves an empty marker at fail_path. on_tick() fires while it runs (look for finished files),
--- on_done() at the end.
function Net.fetchCovers(jobs, on_tick, on_done)
    local mirror_first = Net.mirror_first
    return Net.runJob(function()
        for _, item in ipairs(jobs) do
            local ok, _, main_failed = Net.fetchGutenberg(item.url, item.path, "jpeg", COVER_TIMEOUTS, nil, mirror_first)
            if main_failed then mirror_first = true end
            if not ok then
                local marker = io.open(item.fail_path, "wb")
                if marker then marker:close() end
            end
        end
    end, function()
        readMirrorFlag()
        on_done()
    end, function()
        readMirrorFlag()
        if on_tick then on_tick() end
    end)
end

--- A book into path. on_tick(bytes) reports the growing .part file, on_done(ok, err).
function Net.download(url, path, on_tick, on_done)
    local err_path = path .. ".err"
    os.remove(err_path)
    local mirror_first = Net.mirror_first
    return Net.runJob(function()
        local ok, err = Net.fetchGutenberg(url, path, "epub", FILE_TIMEOUTS, nil, mirror_first)
        if not ok then
            local f = io.open(err_path, "wb")
            if f then f:write(tostring(err)) f:close() end
        end
    end, function()
        readMirrorFlag()
        local ok = lfs.attributes(path, "mode") == "file"
        local err
        if not ok then
            local f = io.open(err_path, "rb")
            if f then err = f:read("*a") f:close() end
        end
        os.remove(err_path)
        on_done(ok, err)
    end, function()
        if on_tick then on_tick(lfs.attributes(path .. ".part", "size") or 0) end
    end)
end

return Net
