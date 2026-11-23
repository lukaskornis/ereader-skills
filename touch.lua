-- Raw touch injection behind `emu swipe|hold|stroke`: fingers as evdev frames (ABS_MT_SLOT, TRACKING_ID, POSITION,
-- SYN_REPORT) handed to Input:waitEvent by the input backend itself, so GestureDetector makes touch, pan, swipe, hold
-- and their releases exactly as on the reader. Real time: each frame is due at its offset and the backend's poll
-- wakes for it, as a touch fd would; hold timers fire in between. Nothing sleeps.
local Device = require("device")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")

local input = Device.input
local backend = input.input

-- Installed once per KOReader run; a reload of this file keeps the same queue and wrappers.
local S = EMU_TOUCH
if not S then
    S = { queue = {}, real = backend.waitForEvent, tracking = 0 }
    EMU_TOUCH = S
    backend.waitForEvent = function(sec, usec)
        local f = S.queue[1]
        if not f then return S.real(sec, usec) end
        local wait = f.t - time.now()
        if wait > 0 then
            local limit = sec and time.s(sec) + time.us(usec)
            if limit and limit <= wait then return S.real(sec, usec) end
            local ok, ev, fd = S.real(time.split_s_us(wait))
            -- Anything but our own timeout (a real event, an error) goes through first; ours stays queued.
            if ok or ev ~= C.ETIME then return ok, ev, fd end
        end
        table.remove(S.queue, 1)
        if f.after then UIManager:nextTick(f.after) end
        return true, f.evs
    end
    -- Every gesture the detector makes while a play is running, for the answer.
    local gd = input.gesture_detector
    local adjust = gd.adjustGesCoordinate
    gd.adjustGesCoordinate = function(this, ges)
        if S.seen then table.insert(S.seen, ges.ges) end
        return adjust(this, ges)
    end
end

local Touch = {}

local function ev(at, type, code, value)
    local sec, usec = time.split_s_us(at)
    return { type = type, code = code, value = value, time = { sec = sec, usec = usec } }
end

local function frame(at, x, y, id)
    local evs = { ev(at, C.EV_ABS, C.ABS_MT_SLOT, 0) }
    if id then table.insert(evs, ev(at, C.EV_ABS, C.ABS_MT_TRACKING_ID, id)) end
    if id ~= -1 then
        table.insert(evs, ev(at, C.EV_ABS, C.ABS_MT_POSITION_X, x))
        table.insert(evs, ev(at, C.EV_ABS, C.ABS_MT_POSITION_Y, y))
    end
    table.insert(evs, ev(at, C.EV_SYN, C.SYN_REPORT, 0))
    return { t = at, evs = evs }
end

-- "touch, pan x12, swipe": runs of the same gesture counted.
local function summary(seen)
    local out, i = {}, 1
    while seen[i] do
        local j = i
        while seen[j + 1] == seen[i] do j = j + 1 end
        table.insert(out, j > i and (seen[i] .. " x" .. (j - i + 1)) or seen[i])
        i = j + 1
    end
    return #out > 0 and table.concat(out, ", ") or "no gesture"
end

-- strokes: { { {x, y, ms}, ... }, ... }, ms from the start of the first stroke. Each stroke is one finger down, moves
-- through its points and lifts at its last. done(summary) runs once the last lift's gestures are handled and painted;
-- without one the eval answers with the summary.
function Touch.play(strokes, done)
    assert(#strokes > 0, "no strokes")
    assert(not S.seen, "a gesture is still playing")
    local t0 = time.now()
    local frames = {}
    for _, pts in ipairs(strokes) do
        assert(#pts > 0, "empty stroke")
        S.tracking = S.tracking + 1
        for k, p in ipairs(pts) do
            assert(tonumber(p[1]) and tonumber(p[2]) and tonumber(p[3]), "a point needs x y ms")
            local at = t0 + time.ms(p[3])
            assert(#frames == 0 or at >= frames[#frames].t, "points must go forward in time")
            table.insert(frames, frame(at, math.floor(p[1]), math.floor(p[2]), k == 1 and S.tracking or nil))
        end
        local last = pts[#pts]
        table.insert(frames, frame(t0 + time.ms(last[3]), nil, nil, -1))
    end
    S.seen = {}
    frames[#frames].after = function()
        UIManager:forceRePaint()
        local seen = S.seen
        S.seen = nil
        if done then
            local ok, err = pcall(done, summary(seen))
            if not ok then EMU.answer("error: " .. tostring(err)) end
        else
            EMU.answer(summary(seen))
        end
    end
    for _, f in ipairs(frames) do table.insert(S.queue, f) end
    return EMU.wait()
end

-- A straight drag, a point every 15 ms like the panel's report rate.
function Touch.swipePoints(x1, y1, x2, y2, ms)
    ms = ms or 300
    local pts, n = {}, math.max(1, math.floor(ms / 15))
    for i = 0, n do
        table.insert(pts, { x1 + (x2 - x1) * i / n, y1 + (y2 - y1) * i / n, ms * i / n })
    end
    return pts
end

function Touch.swipe(x1, y1, x2, y2, ms, done) return Touch.play({ Touch.swipePoints(x1, y1, x2, y2, ms) }, done) end

function Touch.hold(x, y, ms, done) return Touch.play({ { { x, y, 0 }, { x, y, ms or 800 } } }, done) end

-- Text: one point per line, "x y ms" (commas work too); a blank line, "/" or "up" lifts the finger.
function Touch.parse(text)
    local strokes, cur = {}, {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local nums = {}
        for n in line:gmatch("-?[%d.]+") do table.insert(nums, tonumber(n)) end
        if #nums >= 3 then
            table.insert(cur, { nums[1], nums[2], nums[3] })
        elseif #cur > 0 then
            table.insert(strokes, cur)
            cur = {}
        end
    end
    if #cur > 0 then table.insert(strokes, cur) end
    return strokes
end

function Touch.stroke(text, done) return Touch.play(Touch.parse(text), done) end

return Touch
