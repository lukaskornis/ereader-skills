--[[--
Books: network. Every transfer runs in a forked subprocess (FFIUtil.runInSubProcess) that writes its result to a file;
the UI process only polls for the end, so a slow server never freezes the screen and a transfer can be cancelled.
fetchToFile and the tasks below run in the child; runJob, fetchPage, fetchCovers and download are called from the UI.
--]]--

local FFIUtil = require("ffi/util")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")

local Net = {}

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

--- Child process only. GET with manual redirects (LuaSocket does not follow https ones) into `path`, written through a
--- .part file and renamed once the body passes `kind`'s check. Returns true, or nil and a reason.
function Net.fetchToFile(url, path, kind, timeouts)
    local part = path .. ".part"
    for _ = 1, MAX_REDIRECTS do
        local file = io.open(part, "wb")
        if not file then return nil, "cannot write " .. part end
        socketutil:set_timeout(timeouts[1], timeouts[2])
        local ok, code, headers = pcall(function()
            return socket.skip(1, http.request{
                url = url,
                headers = { ["User-Agent"] = USER_AGENT, ["Accept-Encoding"] = "identity" },
                sink = ltn12.sink.file(file),
                redirect = false,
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

--- Runs callback now when connected, else after the Wi-Fi comes up (KOReader's own prompt decides). Never when declined.
function Net.whenConnected(callback)
    NetworkMgr:runWhenConnected(callback)
end

--- One Gutendex page into path. on_done(ok) where ok means the file now holds a JSON body.
function Net.fetchPage(url, path, on_done)
    return Net.runJob(function()
        Net.fetchToFile(url, path, "json", PAGE_TIMEOUTS)
    end, function()
        on_done(lfs.attributes(path, "mode") == "file")
    end)
end

--- jobs: list of { url, path, fail_path }. Fetched in order in one child; a failure leaves an empty marker at fail_path.
--- on_tick() fires while it runs (look for finished files), on_done() at the end.
function Net.fetchCovers(jobs, on_tick, on_done)
    return Net.runJob(function()
        for _, item in ipairs(jobs) do
            local ok = Net.fetchToFile(item.url, item.path, "jpeg", COVER_TIMEOUTS)
            if not ok then
                local marker = io.open(item.fail_path, "wb")
                if marker then marker:close() end
            end
        end
    end, on_done, on_tick)
end

--- A book into path. on_tick(bytes) reports the growing .part file, on_done(ok, err).
function Net.download(url, path, on_tick, on_done)
    local err_path = path .. ".err"
    os.remove(err_path)
    return Net.runJob(function()
        local ok, err = Net.fetchToFile(url, path, "epub", FILE_TIMEOUTS)
        if not ok then
            local f = io.open(err_path, "wb")
            if f then f:write(tostring(err)) f:close() end
        end
    end, function()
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
