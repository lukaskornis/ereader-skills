-- luajit auto_light_test.lua: the pure mapping logic of patch-auto-light.lua.
_G.AUTO_LIGHT_LOGIC_ONLY = true
local L = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "patch-auto-light.lua")
local fails = 0
local function eq(got, want, what)
    if got ~= want then fails = fails + 1 print("FAIL " .. what .. ": got " .. tostring(got) .. ", want " .. tostring(want)) end
end

local P = L.DEFAULT_POINTS
eq(L.target(P, 0), P[1][2], "below the darkest point keeps its level")
eq(L.target(P, 65535), 0, "full daylight is off")
eq(L.target(P, 1900), 21, "an anchor gives its own level")

-- Interpolation is in log light, so the level never leaves the range of its two neighbours.
for vis = 1, 20000, 7 do
    local t = L.target(P, vis)
    if t < 0 or t > 21 then eq(t, "0..21", "level at " .. vis) break end
end

-- Learning: the new point wins at its own light, near points go, far points stay.
local learned = L.learn(P, 2000, 40)
eq(L.target(learned, 2000), 40, "learned level is used at that light")
eq(#learned, #P, "the near 1900 point was replaced")
eq(L.target(learned, 15000), 0, "far point kept")
for i = 2, #learned do
    if learned[i][1] <= learned[i - 1][1] then eq(i, "sorted", "points stay sorted") end
end
eq(#L.learn(P, 0, 5), #P + 1, "zero light is clamped and added, not a crash")

-- Hysteresis: small steps are skipped, off always goes through, same level is nil.
eq(L.decide(21, 22), nil, "1-step change skipped")
eq(L.decide(21, 24), 24, "3-step change applied")
eq(L.decide(2, 0), 0, "off applies even from a small level")
eq(L.decide(0, 2), nil, "doesn't turn on for a tiny level")
eq(L.decide(10, 10), nil, "same level nil")

local perms = { { 1, 2, 3 }, { 1, 3, 2 }, { 2, 1, 3 }, { 2, 3, 1 }, { 3, 1, 2 }, { 3, 2, 1 } }
for _, p in ipairs(perms) do eq(L.median3(p[1], p[2], p[3]), 2, "median " .. table.concat(p, ",")) end
eq(L.median3(5, 5, 1), 5, "median with a tie")

print(fails == 0 and "auto light: all pass" or (fails .. " failed"))
os.exit(fails == 0 and 0 or 1)
