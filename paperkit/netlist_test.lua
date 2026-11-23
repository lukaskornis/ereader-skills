-- Mac-side checks for the Wi-Fi Networks page's list logic: `luajit paperkit/netlist_test.lua`.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "paperkit.koplugin/?.lua;" .. package.path
local NetList = require("paper.netlist")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end
local function net(ssid, q, extra)
    local n = { ssid = ssid, signal_quality = q, flags = "[WPA2-PSK-CCMP][ESS]" }
    for k, v in pairs(extra or {}) do n[k] = v end
    return n
end
local function names(list)
    local t = {}
    for i, n in ipairs(list) do t[i] = n.ssid end
    return table.concat(t, ",")
end

-- Connected first even when weakest; the rest strongest first, ties by name so a rescan never swaps them.
local rows = NetList.rows{ net("b", 50), net("home", 10, { connected = true }), net("a", 50), net("c", 90) }
check(names(rows) == "home,c,a,b", "order: " .. names(rows))

-- A name seen on several access points is one row: the strongest, still connected and known if any one was.
rows = NetList.rows{ net("mesh", 40, { connected = true, password = "x" }), net("mesh", 80), net("", 99) }
check(#rows == 1 and rows[1].signal_quality == 80, "one row per name, strongest kept, hidden dropped")
check(rows[1].connected and rows[1].password == "x", "merged row keeps connected and saved password")
rows = NetList.rows{ net("mesh", 80), net("mesh", 40, { connected = true }) }
check(rows[1].connected and rows[1].signal_quality == 80, "a weaker connected AP marks the kept row")

-- Bars are monotonic and span 0-3.
local last = 0
for q = 0, 100 do
    local b = NetList.bars(q)
    check(b >= last and b <= 3, "bars monotonic at " .. q)
    last = b
end
check(NetList.bars(0) == 0 and NetList.bars(100) == 3, "bars span 0-3")

-- Tap actions: open or saved connect at once, an unknown secured one asks, WEP can't be joined.
check(NetList.action(net("a", 1, { flags = "[ESS]" })) == "connect", "open connects")
check(NetList.action(net("a", 1, { password = "pw" })) == "connect", "saved connects")
check(NetList.action(net("a", 1)) == "password", "secured unknown asks")
check(NetList.action(net("a", 1, { flags = "[WPA3-SAE-CCMP][ESS]" })) == "password", "WPA3 asks")
check(NetList.action(net("a", 1, { flags = "[WEP][ESS]" })) == "unsupported", "WEP unsupported")
check(NetList.action(net("a", 1, { connected = true })) == "connected", "connected")

rows = { net("a", 1, { connected = true }), net("b", 1) }
NetList.markConnected(rows, "b")
check(not rows[1].connected and rows[2].connected, "markConnected moves the mark")

if fails == 0 then print("netlist: all PASS") else print(fails .. " FAIL") os.exit(1) end
