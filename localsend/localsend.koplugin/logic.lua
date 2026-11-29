--[[
LocalSend v2 rules with no KOReader or socket requires: device info, request parsing, receive sessions,
safe file names. The daemon and the Mac test share it.
]]
local L = {}

L.PORT = 53317
L.GROUP = "224.0.0.167"
L.VERSION = "2.1"
L.SESSION_IDLE_S = 60

function L.info(cfg)
    return {
        alias = cfg.alias,
        version = L.VERSION,
        deviceModel = cfg.model,
        deviceType = "mobile",
        fingerprint = cfg.fingerprint,
        port = L.PORT,
        protocol = "http",
        download = false,
    }
end

function L.announcement(cfg, announce)
    local t = L.info(cfg)
    t.announce = announce
    return t
end

-- Nil for our own messages and for anything that isn't a LocalSend device.
function L.peer(info, ip, own_fingerprint, now)
    if type(info) ~= "table" or type(info.fingerprint) ~= "string" then return nil end
    if info.fingerprint == own_fingerprint then return nil end
    local port = tonumber(info.port) or L.PORT
    return {
        fingerprint = info.fingerprint,
        alias = type(info.alias) == "string" and info.alias or ip,
        deviceType = type(info.deviceType) == "string" and info.deviceType or "desktop",
        ip = ip,
        port = port,
        protocol = info.protocol == "http" and "http" or "https",
        seen = now,
    }
end

local function unescape(s)
    s = s:gsub("+", " ")
    return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- "POST /a/b?x=1&y=2 HTTP/1.1" -> "POST", "/a/b", {x="1", y="2"}
function L.requestLine(line)
    local method, target = (line or ""):match("^(%u+) (%S+) HTTP/1%.%d$")
    if not method then return nil end
    local path, qs = target:match("^([^?]*)%??(.*)$")
    local query = {}
    for k, v in qs:gmatch("([^&=]+)=?([^&]*)") do query[unescape(k)] = unescape(v) end
    return method, path, query
end

-- A bare file name that can't leave the receive folder or hide itself.
function L.safeName(name)
    name = type(name) == "string" and name or ""
    name = name:match("([^/\\]*)$")
    name = name:gsub("[%c\"*:<>?|]", ""):gsub("^[%s%.]+", ""):gsub("%s+$", "")
    if #name > 200 then
        local ext = name:match("(%.[^.]+)$") or ""
        name = name:sub(1, 200 - #ext):gsub("[\192-\255][\128-\191]*$", "") .. ext
    end
    return name ~= "" and name or "file"
end

-- "book.epub" -> "book (1).epub" while `exists` says the name is taken.
function L.uniqueName(name, exists)
    if not exists(name) then return name end
    local stem, ext = name:match("^(.-)(%.[^.]*)$")
    if not stem or stem == "" then stem, ext = name, "" end
    for i = 1, 999 do
        local candidate = stem .. " (" .. i .. ")" .. ext
        if not exists(candidate) then return candidate end
    end
    return nil
end

local function token(rand)
    local t = {}
    for i = 1, 16 do t[i] = string.format("%02x", rand(0, 255)) end
    return table.concat(t)
end

-- Receive state is one session at a time, as LocalSend does: a second sender gets 409 until the first ends.
function L.newState()
    return { session = nil }
end

local function expired(s, now)
    return now - s.touched > L.SESSION_IDLE_S
end

-- Returns status and the response table (nil for statuses without a body).
function L.prepare(state, body, ip, now, rand)
    if type(body) ~= "table" or type(body.files) ~= "table" or type(body.info) ~= "table" then return 400 end
    local s = state.session
    if s and not expired(s, now) then return 409 end
    local files, tokens, count = {}, {}, 0
    for id, f in pairs(body.files) do
        if type(f) ~= "table" or type(id) ~= "string" then return 400 end
        local size = tonumber(f.size)
        if not size or size < 0 then return 400 end
        local t = token(rand)
        files[id] = { id = id, name = L.safeName(f.fileName), size = size, token = t, done = false }
        tokens[id] = t
        count = count + 1
    end
    if count == 0 then return 204 end
    s = { id = token(rand), ip = ip, files = files, left = count, touched = now,
          sender = type(body.info.alias) == "string" and body.info.alias or ip }
    state.session = s
    return 200, { sessionId = s.id, files = tokens }
end

-- The file an upload request may write, or the status that refuses it.
function L.upload(state, query, ip, now)
    local s = state.session
    if not (query.sessionId and query.fileId and query.token) then return 400 end
    if not s or s.id ~= query.sessionId then return 403 end
    if expired(s, now) then
        state.session = nil
        return 403
    end
    local f = s.files[query.fileId]
    if not f or f.token ~= query.token or s.ip ~= ip or f.done then return 403 end
    s.touched = now
    return 200, f
end

-- True when the last file of the session is in.
function L.fileDone(state, f, now)
    local s = state.session
    if not s or s.files[f.id] ~= f or f.done then return false end
    f.done = true
    s.left = s.left - 1
    s.touched = now
    if s.left > 0 then return false end
    state.session = nil
    return true
end

function L.cancel(state, query)
    local s = state.session
    if s and s.id == query.sessionId then state.session = nil end
end

local MIME = {
    epub = "application/epub+zip", pdf = "application/pdf", mobi = "application/x-mobipocket-ebook",
    azw3 = "application/vnd.amazon.ebook", fb2 = "application/x-fictionbook+xml", djvu = "image/vnd.djvu",
    cbz = "application/vnd.comicbook+zip", txt = "text/plain", html = "text/html", md = "text/markdown",
}

function L.mime(name)
    local ext = (name:match("%.([^.]+)$") or ""):lower()
    return MIME[ext] or "application/octet-stream"
end

-- The prepare-upload body for sending one file.
function L.offer(cfg, name, size)
    return { info = L.info(cfg), files = { book = { id = "book", fileName = name, size = size, fileType = L.mime(name) } } }
end

return L
