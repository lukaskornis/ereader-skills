-- Replays inputs recorded on the reader (`ink inputs --out FILE`) into a running KOReader, as the same Gesture
-- and key events it got. play() takes an advance(seconds) so tests can run it in virtual time.
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local json = require("json")

local Replay = {}

-- Virtual time: scheduleIn tasks queue up and run when advance() passes them, and time.now follows.
-- after() runs after each task; by default it repaints, as KOReader's loop would. restore() puts the real clock back.
function Replay.clock(after)
    local time = require("ui/time")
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
            if after then after() else UIManager:forceRePaint() end
        end
        now = stop
    end
    local function restore()
        UIManager.scheduleIn, UIManager.unschedule, time.now = real.scheduleIn, real.unschedule, real.now
    end
    return advance, restore
end

function Replay.load(path)
    local events = {}
    for line in io.lines(path) do
        if line ~= "" then table.insert(events, json.decode(line)) end
    end
    return events
end

local function geom(p) return p and Geom:new{ x = p.x, y = p.y, w = 0, h = 0 } or nil end

-- Keys replay by name only where the device keymap has them; gestures carry everything the widgets read.
function Replay.play(events, advance)
    for i, e in ipairs(events) do
        if advance and i > 1 and e.ms and events[i - 1].ms then advance((e.ms - events[i - 1].ms) / 1000) end
        if e.kind == "gesture" then
            UIManager:handleInputEvent(Event:new("Gesture", {
                ges = e.ges, pos = geom(e.pos), start_pos = geom(e.start_pos), end_pos = geom(e.end_pos),
                relative = e.relative, direction = e.direction, distance = e.distance,
                multiswipe_directions = e.multiswipe_directions,
            }))
            UIManager:forceRePaint()
        end
    end
    return #events
end

-- Real time: each input fires at its recorded offset through the event loop; done() runs a second after the last.
function Replay.schedule(events, done)
    local t0 = events[1] and events[1].ms or 0
    for _, e in ipairs(events) do
        UIManager:scheduleIn(((e.ms or t0) - t0) / 1000, function() Replay.play({ e }) end)
    end
    local last = events[#events]
    UIManager:scheduleIn(((last and last.ms or t0) - t0) / 1000 + 1, done)
end

-- Counts screen refreshes while inputs play: frames (inputRefresh calls of the top widget), A2 and UI refreshes,
-- refreshes over a still-live one and blocking waits. Live times are the panel's real ones from `ink probe waveform`
-- (else the Aura One's: A2 190, UI 261, flash 600, A2 waking from 1 s idle 326 ms); a refresh sent over a live one
-- leaves trails, and a guessed time hid them once. stop() unhooks and returns the line.
function Replay.count()
    local time = require("ui/time")
    local S = require("device").screen
    local real = { a2 = S.refreshA2, ui = S.refreshUI, flash = S.refreshFlashUI, wait = S.refreshWaitForLast }
    local top = UIManager._window_stack[#UIManager._window_stack].widget
    local own_refresh = rawget(top, "inputRefresh")
    local n = { frames = 0, a2 = 0, ui = 0, flash = 0, overA2 = 0, overUI = 0, waits = 0, waitms = 0 }
    local ms = _G.INK_WAVEFORM_MS or { a2 = 190, ui = 261, flash = 600, wake = 326 }
    local live, last_end = {}, 0
    local function note(kind, x, y, w, h, wave)
        local now = time.to_ms(time.now())
        for i = #live, 1, -1 do
            local r = live[i]
            if r.till <= now then
                table.remove(live, i)
            elseif x < r.x + r.w and r.x < x + w and y < r.y + r.h and r.y < y + h then
                if r.kind == "ui" then n.overUI = n.overUI + 1 else n.overA2 = n.overA2 + 1 end
            end
        end
        local dur = (kind == "a2" and now - last_end > 1000) and ms.wake or ms[wave]
        last_end = math.max(last_end, now + dur)
        table.insert(live, { kind = kind, till = now + dur, x = x, y = y, w = w, h = h })
        n[kind] = n[kind] + 1
    end
    S.refreshA2 = function(s, x, y, w, h) note("a2", x, y, w, h, "a2"); return real.a2(s, x, y, w, h) end
    S.refreshUI = function(s, x, y, w, h) note("ui", x, y, w, h, "ui"); return real.ui(s, x, y, w, h) end
    S.refreshFlashUI = function(s, x, y, w, h) note("ui", x, y, w, h, "flash"); n.flash = n.flash + 1; return real.flash(s, x, y, w, h) end
    S.refreshWaitForLast = function(s)
        local t = time.now()
        real.wait(s)
        n.waits, n.waitms = n.waits + 1, n.waitms + time.to_ms(time.now() - t)
    end
    if top.inputRefresh then
        local f = top.inputRefresh
        top.inputRefresh = function(...) n.frames = n.frames + 1; return f(...) end
    end
    return function()
        S.refreshA2, S.refreshUI, S.refreshFlashUI, S.refreshWaitForLast = real.a2, real.ui, real.flash, real.wait
        top.inputRefresh = own_refresh
        return string.format("frames %d, a2 %d, ui %d (flash %d), over live a2 %d, over live ui %d, waits %d avg %.0f ms",
            n.frames, n.a2, n.ui, n.flash, n.overA2, n.overUI, n.waits, n.waitms / math.max(1, n.waits))
    end
end

return Replay
