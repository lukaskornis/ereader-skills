-- Mac-side checks for Glow: `luajit glow/logic_test.lua`. Rewrite the tape with GLOW_TAPE=write.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "glow.koplugin/?.lua;" .. package.path
local Logic = require("logic")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

-- Invariants over the whole brightness and ramp range, Redder-when-dim on and off.
for _, redder in ipairs({ false, true }) do
    local cfg = Logic.defaults()
    cfg.redder = redder
    for t = 0, 1, 0.05 do
        local prev = { -1, -1, -1 }
        for b = 0, 100 do
            local r, g, w = Logic.channels(cfg, b, t)
            local tag = string.format("redder=%s b=%d t=%.2f", tostring(redder), b, t)
            for _, v in ipairs({ r, g, w }) do
                check(v >= 0 and v <= 255 and v == math.floor(v), tag .. " out of range " .. v)
            end
            if b == 0 then check(r + g + w == 0, tag .. " light on at 0") end
            if b > 0 then check(r + g + w > 0, tag .. " dark at " .. b) end
            -- Without the colour slide, turning brightness up never turns a string down.
            if not redder then
                check(r >= prev[1] and g >= prev[2] and w >= prev[3], tag .. " not monotone")
            end
            prev = { r, g, w }
        end
    end
end

-- Teaching any scene anywhere keeps dark < lamp < sun with the gap.
for seed = 1, 500 do
    math.randomseed(seed)
    local cfg = Logic.defaults()
    for _ = 1, 6 do
        local scene = Logic.SCENE_ORDER[math.random(3)]
        Logic.teach(cfg, scene, math.random(1, 40000))
        local d, l, s = cfg.scenes.dark.vis, cfg.scenes.lamp.vis, cfg.scenes.sun.vis
        check(l >= d * Logic.SCENE_GAP * 0.999 and s >= l * Logic.SCENE_GAP * 0.999,
            "seed " .. seed .. " order broken " .. d .. " " .. l .. " " .. s)
    end
end

-- A fade starts and ends exactly on its ends.
do
    local b, t = Logic.fade(10, 0.2, 40, 0.9, 0)
    check(b == 10 and t == 0.2, "fade start")
    b, t = Logic.fade(10, 0.2, 40, 0.9, 1)
    check(b == 40 and t == 0.9, "fade end")
end

-- Golden tape: a day of room-light readings and two hand changes → what Glow writes.
local events = {
    { "read", "262 258 0 0 0" }, { "read", "280 259 0 0 0" }, { "read", "290 261 0 0 0" },
    { "read", "900 300 0 0 0" }, { "read", "1900 320 0 0 0" }, { "read", "1950 321 0 0 0" },
    { "hand", 40, 0.5 }, { "read", "1880 318 0 0 0" }, { "read", "2600 340 0 0 0" },
    { "read", "6000 2400 0 0 0" }, { "read", "15000 9000 0 0 0" }, { "read", "3000 800 0 0 0" },
    { "teach", "dark", 400 }, { "read", "420 262 0 0 0" }, { "hand", 2, 1 }, { "read", "380 260 0 0 0" },
    { "read", "bad" },
}
local lines = {}
local cfg = Logic.defaults()
local cur_b, cur_t = 20, 0.5
for i, e in ipairs(events) do
    if e[1] == "read" then
        local vis = Logic.parseSensor(e[2])
        if vis then
            local b, t = Logic.decide(cur_b, cur_t, Logic.target(cfg, vis))
            if b then cur_b, cur_t = b, t end
        end
    elseif e[1] == "hand" then
        cur_b, cur_t = e[2], e[3]
        Logic.learn(cfg, Logic.parseSensor(events[i - 1][2]), cur_b, cur_t)
    else
        Logic.teach(cfg, e[2], e[3])
    end
    local r, g, w = Logic.channels(cfg, cur_b, cur_t)
    lines[#lines + 1] = string.format("%-5s b=%.1f t=%.3f rgw=%d,%d,%d", e[1], cur_b, cur_t, r, g, w)
end
local got = table.concat(lines, "\n") .. "\n"
local tape_path = dir .. "tape.golden"
if os.getenv("GLOW_TAPE") == "write" then
    local f = assert(io.open(tape_path, "w"))
    f:write(got)
    f:close()
    print("tape written")
else
    local f = io.open(tape_path, "r")
    check(f, "no tape: run once with GLOW_TAPE=write and read it")
    if f then
        local want = f:read("*a")
        f:close()
        check(got == want, "tape differs:\n" .. got)
    end
end

if fails > 0 then
    print(fails .. " failed")
    os.exit(1)
end
print("ok")
