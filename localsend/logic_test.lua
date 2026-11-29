-- luajit localsend/logic_test.lua
local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local L = dofile(DIR .. "localsend.koplugin/logic.lua")

local fails = 0
local function check(cond, msg)
    if not cond then
        fails = fails + 1
        print("FAIL " .. msg)
    end
end

-- Names from a sender must never leave the receive folder or hide as dotfiles.
local hostile = { "../../etc/passwd", "..\\..\\boot.ini", "/abs/path.epub", ".hidden.epub", "...", "", "a\0b.epub",
    "con:tro\"l?.pdf", "  .. spaced ", string.rep("é", 300) .. ".epub", 42 }
for _, n in ipairs(hostile) do
    local s = L.safeName(n)
    check(s ~= "" and not s:find("[/\\%c]") and s:sub(1, 1) ~= "." and #s <= 200,
        "safeName " .. tostring(n) .. " -> " .. s)
end
check(L.safeName("Dune.epub") == "Dune.epub", "plain name kept")
check(not L.safeName(string.rep("é", 300) .. ".epub"):find("[\192-\255]%.epub$"), "long name cut on a UTF-8 boundary")

local taken = { ["Dune.epub"] = true, ["Dune (1).epub"] = true, ["README"] = true }
check(L.uniqueName("Dune.epub", function(n) return taken[n] end) == "Dune (2).epub", "unique with ext")
check(L.uniqueName("README", function(n) return taken[n] end) == "README (1)", "unique without ext")

local m, p, q = L.requestLine("POST /api/localsend/v2/upload?sessionId=a%20b&fileId=x&token=t HTTP/1.1")
check(m == "POST" and p == "/api/localsend/v2/upload" and q.sessionId == "a b" and q.token == "t", "request line")
check(L.requestLine("garbage") == nil and L.requestLine(nil) == nil, "bad request line")

-- Golden tape of one receive session with a seeded random.
local seed = 1
local function rand(a, b)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return a + seed % (b - a + 1)
end
local st = L.newState()
local body = { info = { alias = "Phone" }, files = {
    a = { id = "a", fileName = "../Dune.epub", size = 10 },
    b = { id = "b", fileName = "Emma.pdf", size = 5 } } }
local tape = {}
local status, resp = L.prepare(st, body, "10.0.0.2", 100, rand)
tape[#tape + 1] = status
tape[#tape + 1] = L.prepare(st, body, "10.0.0.3", 101, rand) -- second sender while busy
local sid, ta, tb = resp.sessionId, resp.files.a, resp.files.b
tape[#tape + 1] = L.upload(st, { sessionId = sid, fileId = "a", token = tb }, "10.0.0.2", 102) -- wrong token
tape[#tape + 1] = L.upload(st, { sessionId = sid, fileId = "a", token = ta }, "10.0.0.9", 102) -- wrong ip
local s1, fa = L.upload(st, { sessionId = sid, fileId = "a", token = ta }, "10.0.0.2", 103)
tape[#tape + 1] = s1
tape[#tape + 1] = fa.name
tape[#tape + 1] = tostring(L.fileDone(st, fa, 104))
tape[#tape + 1] = L.upload(st, { sessionId = sid, fileId = "a", token = ta }, "10.0.0.2", 105) -- replay
local s2, fb = L.upload(st, { sessionId = sid, fileId = "b", token = tb }, "10.0.0.2", 106)
tape[#tape + 1] = s2
tape[#tape + 1] = tostring(L.fileDone(st, fb, 107))
tape[#tape + 1] = L.prepare(st, body, "10.0.0.3", 108, rand) -- free again
tape[#tape + 1] = L.prepare(st, { info = {}, files = {} }, "10.0.0.3", 300, rand)
tape[#tape + 1] = L.prepare(st, { files = {} }, "10.0.0.3", 300, rand)
local got = table.concat(tape, " ")
local want = "200 409 403 403 200 Dune.epub false 403 200 true 200 204 400"
check(got == want, "session tape\n  got  " .. got .. "\n  want " .. want)

-- A stalled session frees itself after the idle limit.
local st2 = L.newState()
L.prepare(st2, body, "10.0.0.2", 0, rand)
check(L.prepare(st2, body, "10.0.0.3", L.SESSION_IDLE_S + 1, rand) == 200, "stale session released")

check(L.peer({ fingerprint = "me" }, "1.1.1.1", "me", 0) == nil, "own announcement ignored")
local peer = L.peer({ fingerprint = "x", alias = "Mac", port = 53317 }, "10.0.0.5", "me", 0)
check(peer.protocol == "https" and peer.alias == "Mac", "peer defaults to https")

print(fails == 0 and "localsend logic: ok" or ("localsend logic: " .. fails .. " failed"))
os.exit(fails == 0 and 0 or 1)
