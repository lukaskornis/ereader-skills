--[[
LocalSend helper process, started by main.lua while Wi-Fi is on:
  cd <koreader> && ./luajit plugins/localsend.koplugin/daemon.lua <config.json>
It blocks in select on the multicast socket, the HTTP server and a localhost control socket, so it costs nothing
while idle, and a long upload never stalls KOReader's UI. It tells KOReader about news by appending a JSON line
to the events file and writing one input event to KOReader's kick FIFO.
]]
require("setupkoenv")
local ffi = require("ffi")
local rapidjson = require("rapidjson")
local socket = require("socket")

local DIR = arg[0]:match("^(.*/)") or "./"
local L = dofile(DIR .. "logic.lua")

local function readAll(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local cfg = rapidjson.decode(readAll(arg[1]) or "")
assert(type(cfg) == "table", "localsend daemon: bad config " .. tostring(arg[1]))

ffi.cdef[[
struct ls_timeval { long sec; long usec; };
struct ls_input_event { struct ls_timeval time; uint16_t type; uint16_t code; int32_t value; };
int open(const char *path, int flags, ...);
long write(int fd, const void *buf, unsigned long n);
int close(int fd);
int kill(int pid, int sig);
]]
local O_WRONLY, O_NONBLOCK = 1, 2048
local EV_MSC, MSC_RAW = 4, 3

local function kick()
    local fd = ffi.C.open(cfg.kick, O_WRONLY + O_NONBLOCK)
    if fd < 0 then return end -- KOReader isn't reading: it picks up the events file when it opens it
    local ev = ffi.new("struct ls_input_event")
    ev.type, ev.code, ev.value = EV_MSC, MSC_RAW, cfg.magic
    ffi.C.write(fd, ev, ffi.sizeof(ev))
    ffi.C.close(fd)
end

local function emit(t)
    local f = io.open(cfg.events, "ab")
    if not f then return end
    f:write(rapidjson.encode(t), "\n")
    f:close()
    kick()
end

local function writeAtomic(path, s)
    local f = io.open(path .. ".tmp", "wb")
    f:write(s)
    f:close()
    os.rename(path .. ".tmp", path)
end

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() end
    return f ~= nil
end

local rand = math.random
do
    local u = assert(io.open("/dev/urandom", "rb"))
    local b = u:read(4)
    u:close()
    math.randomseed(b:byte(1) * 16777216 + b:byte(2) * 65536 + b:byte(3) * 256 + b:byte(4))
end

local peers = {}
local function savePeers()
    local list = {}
    for _, p in pairs(peers) do list[#list + 1] = p end
    writeAtomic(cfg.peers, rapidjson.encode(list))
    emit({ kind = "peers" })
end

local function addPeer(info, ip)
    local p = L.peer(info, ip, cfg.fingerprint, os.time())
    if not p then return nil end
    local old = peers[p.fingerprint]
    -- In plain-HTTP mode a restarted app comes back with a new fingerprint from the same address.
    for fp, q in pairs(peers) do
        if fp ~= p.fingerprint and q.ip == p.ip and q.port == p.port then peers[fp], old = nil, nil end
    end
    peers[p.fingerprint] = p
    if not old or old.ip ~= p.ip or old.alias ~= p.alias or old.port ~= p.port then savePeers() end
    return p
end

-- HTTP client, plain or TLS. Body is a string or a file handle with `size` bytes; returns status and body.
local ssl
local function request(peer, method, path, body, size, timeout, progress)
    local tcp = socket.tcp()
    tcp:settimeout(timeout)
    local ok, err = tcp:connect(peer.ip, peer.port)
    if not ok then tcp:close() return nil, err end
    local conn = tcp
    if peer.protocol == "https" then
        ssl = ssl or require("ssl")
        conn = ssl.wrap(tcp, { mode = "client", protocol = "any", verify = "none", options = "all" })
        conn:settimeout(timeout)
        ok, err = conn:dohandshake()
        if not ok then conn:close() return nil, err end
    end
    local length = type(body) == "string" and #body or size or 0
    local head = string.format("%s %s HTTP/1.1\r\nHost: %s:%d\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n",
        method, path, peer.ip, peer.port, type(body) == "string" and "application/json" or "application/octet-stream", length)
    ok, err = conn:send(head)
    if ok and type(body) == "string" then
        ok, err = conn:send(body)
    elseif ok and body then
        local sent = 0
        while sent < length do
            local chunk = body:read(65536)
            if not chunk then break end
            ok, err = conn:send(chunk)
            if not ok then break end
            sent = sent + #chunk
            if progress then progress(sent / length) end
        end
    end
    if not ok then conn:close() return nil, err end
    local status_line = conn:receive("*l")
    local status = status_line and tonumber(status_line:match("^HTTP/%d%.%d (%d%d%d)"))
    local len
    while true do
        local line = conn:receive("*l")
        if not line or line == "" then break end
        local n = line:lower():match("^content%-length:%s*(%d+)")
        if n then len = tonumber(n) end
    end
    local resp = len and len > 0 and conn:receive(len) or (not len and conn:receive("*a")) or ""
    conn:close()
    return status, resp
end

local udp = assert(socket.udp())
udp:setoption("reuseaddr", true)
pcall(udp.setoption, udp, "reuseport", true)
assert(udp:setsockname("*", L.PORT))
assert(udp:setoption("ip-add-membership", { multiaddr = L.GROUP, interface = "0.0.0.0" }))
pcall(udp.setoption, udp, "ip-multicast-loop", false)
udp:settimeout(0)

local ctl = assert(socket.udp())
assert(ctl:setsockname("127.0.0.1", cfg.control_port))
ctl:settimeout(0)

local server = assert(socket.bind("*", L.PORT))
server:settimeout(0)

local function announce()
    udp:sendto(rapidjson.encode(L.announcement(cfg, true)), L.GROUP, L.PORT)
end

local function answer(info, ip)
    local p = addPeer(info, ip)
    if not p or info.announce ~= true then return end
    local status = request(p, "POST", "/api/localsend/v2/register", rapidjson.encode(L.info(cfg)), nil, 3)
    if status ~= 200 then udp:sendto(rapidjson.encode(L.announcement(cfg, false)), L.GROUP, L.PORT) end
end

local function respond(client, status, t)
    local body = t and rapidjson.encode(t) or ""
    client:send(string.format("HTTP/1.1 %d X\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
        status, #body, body))
end

local state = L.newState()

-- Yields the request body in pieces, by Content-Length or chunked (the LocalSend app streams files chunked).
local function bodyPieces(client, length, chunked)
    local function take(n)
        while n > 0 do
            local piece, err, partial = client:receive(math.min(65536, n))
            piece = piece or partial
            if piece and #piece > 0 then
                n = n - #piece
                coroutine.yield(piece)
            end
            if err then return false end
        end
        return true
    end
    return coroutine.wrap(function()
        if not chunked then
            take(length)
            return
        end
        while true do
            local size = tonumber(((client:receive("*l")) or ""):match("^%x+") or "", 16)
            if not size then return end
            if size == 0 then
                repeat local trailer = client:receive("*l") until not trailer or trailer == ""
                return
            end
            if not take(size) then return end
            client:receive("*l")
        end
    end)
end

local function receiveFile(client, f, length, chunked)
    local part = cfg.inbox .. "/.localsend.part"
    local out = io.open(part, "wb")
    if not out then return 500 end
    local got = 0
    for piece in bodyPieces(client, length, chunked) do
        out:write(piece)
        got = got + #piece
    end
    out:close()
    -- The size the sender declared in prepare-upload is the truth; anything else is a cut transfer.
    if got ~= f.size then
        io.stderr:write(string.format("localsend: %s got %d of %d bytes\n", f.name, got, f.size))
        os.remove(part)
        return 400
    end
    local name = L.uniqueName(f.name, function(n) return exists(cfg.inbox .. "/" .. n) end)
    if not name or not os.rename(part, cfg.inbox .. "/" .. name) then
        os.remove(part)
        return 500
    end
    local path = cfg.inbox .. "/" .. name
    local last = L.fileDone(state, f, os.time())
    emit({ kind = "received", path = path, sender = f.sender, last = last })
    return 200
end

local function serve(client)
    client:settimeout(10)
    local ip = client:getpeername()
    local method, path, query = L.requestLine(client:receive("*l"))
    if not method then return end
    local length, chunked = 0, false
    while true do
        local line = client:receive("*l")
        if not line or line == "" then break end
        line = line:lower()
        local n = line:match("^content%-length:%s*(%d+)")
        if n then length = tonumber(n) end
        if line:match("^transfer%-encoding:.*chunked") then chunked = true end
    end
    if path == "/api/localsend/v2/upload" and method == "POST" then
        local status, f = L.upload(state, query, ip, os.time())
        if status ~= 200 then return respond(client, status) end
        f.sender = state.session.sender
        local result = receiveFile(client, f, length, chunked)
        if result then respond(client, result) end
        return
    end
    local body = length > 0 and length < 1048576 and client:receive(length) or nil
    local decoded = body and rapidjson.decode(body)
    if path == "/api/localsend/v2/register" and method == "POST" then
        addPeer(decoded, ip)
        return respond(client, 200, L.info(cfg))
    end
    if path == "/api/localsend/v2/info" then return respond(client, 200, L.info(cfg)) end
    if path == "/api/localsend/v2/prepare-upload" and method == "POST" then
        if not cfg.receive then return respond(client, 403) end
        local status, t = L.prepare(state, decoded, ip, os.time(), rand)
        if status == 200 then
            local names = {}
            for _, f in pairs(state.session.files) do names[#names + 1] = f.name end
            emit({ kind = "incoming", sender = state.session.sender, names = names })
        end
        return respond(client, status, t)
    end
    if path == "/api/localsend/v2/cancel" and method == "POST" then
        L.cancel(state, query)
        return respond(client, 200)
    end
    respond(client, 404)
end

local function send(fingerprint, path)
    local p = peers[fingerprint]
    if not p then return emit({ kind = "send", ok = false, reason = "gone" }) end
    local f = io.open(path, "rb")
    if not f then return emit({ kind = "send", ok = false, reason = "file" }) end
    local size = f:seek("end")
    f:seek("set", 0)
    local name = path:match("([^/]*)$")
    emit({ kind = "send", step = "asking", to = p.alias })
    -- A receiver that asks its user holds this request open until they answer.
    local status, body = request(p, "POST", "/api/localsend/v2/prepare-upload",
        rapidjson.encode(L.offer(cfg, name, size)), nil, 120)
    local reply = status == 200 and rapidjson.decode(body or "")
    if type(reply) ~= "table" or type(reply.files) ~= "table" or not reply.files.book then
        f:close()
        local reason = (status == 403 and "declined") or (status == 409 and "busy") or (status == 204 and "skipped") or "failed"
        return emit({ kind = "send", ok = status == 204, reason = reason, to = p.alias })
    end
    local last = 0
    local up = string.format("/api/localsend/v2/upload?sessionId=%s&fileId=book&token=%s", reply.sessionId, reply.files.book)
    status = request(p, "POST", up, f, size, 30, function(frac)
        local step = math.floor(frac * 10)
        if step > last then
            last = step
            emit({ kind = "send", step = "progress", to = p.alias, frac = frac })
        end
    end)
    f:close()
    emit({ kind = "send", ok = status == 200, reason = status == 200 and "sent" or "failed", to = p.alias })
end

local function command(line)
    local verb, rest = line:match("^(%S+)%s?(.*)$")
    if verb == "scan" then
        peers = {}
        savePeers()
        announce()
    elseif verb == "send" then
        local fingerprint, path = rest:match("^(%S+) (.+)$")
        if fingerprint then send(fingerprint, path) end
    elseif verb == "receive" then
        cfg.receive = rest == "on"
    elseif verb == "quit" then
        os.exit(0)
    end
end

savePeers()
announce()
emit({ kind = "ready" })

local watch = { udp, ctl, server }
while true do
    -- Wakes once a minute only to notice KOReader is gone.
    local ready = socket.select(watch, nil, 60)
    if ffi.C.kill(cfg.parent, 0) ~= 0 then os.exit(0) end
    for _, s in ipairs(ready) do
        if s == udp then
            local data, ip = udp:receivefrom()
            local info = data and rapidjson.decode(data)
            if type(info) == "table" then answer(info, ip) end
        elseif s == ctl then
            local line = ctl:receive()
            if line then command(line) end
        elseif s == server then
            local client = server:accept()
            if client then
                local ok, err = pcall(serve, client)
                if not ok then io.stderr:write("localsend: ", tostring(err), "\n") end
                client:close()
            end
        end
    end
end
