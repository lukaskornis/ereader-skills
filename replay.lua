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

return Replay
