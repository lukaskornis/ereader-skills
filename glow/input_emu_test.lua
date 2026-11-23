-- Glow panel input on the emulator, in virtual time: `./emu eval - < glow/input_emu_test.lua`.
-- Drives the panel's gesture handlers directly and runs scheduled ticks by hand, so it takes milliseconds.
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local FM = require("apps/filemanager/filemanager").instance
FM.glow.open()
local panel = UIManager._window_stack[#UIManager._window_stack].widget
assert(panel.name == "glow_panel", "panel not on top")
local powerd = require("device"):getPowerDevice()

local bb
local queue, now = {}, time.now()
local real = { scheduleIn = UIManager.scheduleIn, unschedule = UIManager.unschedule, now = time.now }
UIManager.scheduleIn = function(_, s, f) table.insert(queue, { t = now + time.s(s), f = f }) end
UIManager.unschedule = function(_, f)
    for i = #queue, 1, -1 do if queue[i].f == f then table.remove(queue, i) end end
end
time.now = function() return now end
local function advance(s)
    local stop = now + time.s(s)
    while true do
        table.sort(queue, function(a, b) return a.t < b.t end)
        local q = queue[1]
        if not q or q.t > stop then break end
        table.remove(queue, 1)
        now = q.t
        q.f()
        panel:paintTo(bb, 0, 0)
    end
    now = stop
end

bb = require("ffi/blitbuffer").new(panel.dimen.w, panel.dimen.h)
local function paint() panel:paintTo(bb, 0, 0) end
local function hit(id) paint(); for _, h in ipairs(panel.hits) do if h.id == id then return h end end end
local function centre(r) return { x = r.x + math.floor(r.w / 2), y = r.y + math.floor(r.h / 2) } end
local function B() return powerd:isFrontlightOn() and math.floor(powerd.fl.current_brightness + 0.5) or 0 end
local function ges(pos, extra) local g = { pos = pos }; for k, v in pairs(extra or {}) do g[k] = v end; return g end
-- Each handler call repaints first, as KOReader does between events.
local function act(fn, g) paint(); panel[fn](panel, nil, g) end

local out, ok = {}, true
local function check(name, cond, got) table.insert(out, (cond and "ok   " or "FAIL ") .. name .. " (" .. tostring(got) .. ")"); ok = ok and cond end

local pcall_ok, err = pcall(function()
    local minus, plus, bar = centre(hit("b-").r), centre(hit("b+").r), hit("b").r
    -- Tap steps once.
    act("onTap", ges(minus)); advance(1)
    local b0 = B()
    act("onTap", ges(plus)); advance(1)
    check("tap steps 1", B() == b0 + 1, B() - b0)
    -- Six rapid taps: 1, 1, 5, 5, 5, 10.
    act("onTap", ges(minus)); advance(1)
    b0 = B()
    for _ = 1, 6 do act("onTap", ges(minus)); advance(0.2) end
    check("rapid taps step bigger", b0 - B() == 27 or B() == 0, b0 - B())
    -- Hold repeats and speeds up: more steps in the second second than the first.
    act("onTap", ges({ x = bar.x + math.floor(bar.w / 2), y = bar.y }))
    b0 = B()
    act("onTouch", ges({ x = bar.x + math.floor(bar.w / 2), y = bar.y + 5 }))
    act("onPanRelease", ges({ x = bar.x + math.floor(bar.w / 2), y = bar.y + 5 }))
    b0 = B()
    act("onHold", ges(plus)); advance(1)
    local first = B() - b0
    advance(1)
    local second = B() - b0 - first
    act("onHoldRelease", ges(plus)); advance(1)
    local after = B()
    advance(1)
    check("hold speeds up", second > first and first > 0, first .. "→" .. second)
    check("release stops repeat", B() == after, B() - after)
    -- Drag tracks off the bar and keeps the last position at lift.
    local start = { x = bar.x + 10, y = bar.y + 5 }
    act("onTouch", ges(start)); advance(0.1)
    check("touch sets value", B() <= 2, B())
    act("onPan", ges({ x = bar.x + math.floor(bar.w * 0.7), y = bar.y + 400 }, { start_pos = start })); advance(0.1)
    check("drag tracks off the bar", B() == 70, B())
    act("onPan", ges({ x = bar.x + math.floor(bar.w * 0.3), y = bar.y - 300 }, { start_pos = start }))
    act("onPanRelease", ges({ x = bar.x + math.floor(bar.w * 0.3), y = bar.y - 300 }))
    check("lift applies last position", B() == 30, B())
    -- A drag that starts on a stepper sets the value from the bar too.
    local p = centre(hit("b+").r)
    act("onPan", ges({ x = bar.x + math.floor(bar.w * 0.5), y = p.y }, { start_pos = p }))
    act("onPanRelease", ges({ x = bar.x + math.floor(bar.w * 0.5), y = p.y }))
    check("drag from a button", B() == 50, B())
end)
UIManager.scheduleIn, UIManager.unschedule, time.now = real.scheduleIn, real.unschedule, real.now
bb:free()
UIManager:close(panel)
if not pcall_ok then return "error: " .. tostring(err) end
return (ok and "PASS" or "FAIL") .. "\n" .. table.concat(out, "\n")
