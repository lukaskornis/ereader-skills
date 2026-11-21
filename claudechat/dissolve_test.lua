-- luajit claudechat/dissolve_test.lua
package.path = "claudechat/claudechat.koplugin/?.lua;" .. package.path
local ffi = require("ffi")
local Dissolve = require("dissolve")

local W, H = 200, 60
local RATE, SPAN, LAG = 400, 0.1, 1.0

local function page()
    local p = ffi.new("uint8_t[?]", W * H)
    ffi.fill(p, W * H, 255)
    return p
end

-- A "glyph": a dark block with a grey anti-aliased edge.
local function glyph(p, x, y)
    for yy = y, y + 9 do
        for xx = x, x + 5 do p[yy * W + xx] = 20 end
        p[yy * W + x + 6] = 170
    end
end

-- Frames every 50 ms of real time from `from` to `to`; returns the cleaned boxes seen.
local function run(d, from, to)
    local cleans = {}
    local t = from
    while t <= to + 1e-9 do
        local _, cleaned = d:step(t)
        for _, box in ipairs(cleaned or {}) do cleans[#cleans + 1] = box end
        t = t + 0.05
    end
    return cleans
end

-- Latest reveal time per region of the queue.
local function latest(d, key_of)
    local out = {}
    for k = 0, d.queue_n - 1 do
        local key = key_of(d.queue_idx[k])
        out[key] = math.max(out[key] or 0, d.queue_t[k])
    end
    return out
end

local failures = 0
local function check(ok, what)
    if not ok then
        failures = failures + 1
        print("FAIL " .. what)
    end
end

-- Every pixel ends as the target: black and white while animating, full grey once its line is clean.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    d:step(0)
    local p = page()
    for i = 0, 9 do glyph(p, 5 + i * 15, 5) end
    for i = 0, 4 do glyph(p, 5 + i * 15, 25) end
    d:setTarget(p, W, RATE, SPAN, LAG)
    run(d, 0, 1.2)
    check(not d:busy(), "queue drains")
    for i = 0, W * H - 1 do
        if (d.shown[i] < 128) ~= (p[i] < 128) then check(false, "bw matches at " .. i) break end
    end
    run(d, 1.2, 3)
    check(ffi.string(d.shown, W * H) == ffi.string(p, W * H), "clean lines get the greys back")
end

-- Reading order across a batch: left before right, line one before line two.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    d:step(0)
    local p = page()
    glyph(p, 5, 5); glyph(p, 180, 5); glyph(p, 5, 25)
    d:setTarget(p, W, RATE, 0.02, LAG)
    local last = latest(d, function(i)
        return (math.floor(i / W) < 20 and "line1" or "line2") .. (i % W < 100 and "L" or "R")
    end)
    check(last.line1L < last.line1R, "left before right")
    check(last.line1R < last.line2L, "line one before line two")
end

-- Steady pen: a short batch takes its length over the rate; a long one is squeezed into the lag cap.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    d:step(0)
    local clock = d.clock
    local p = page()
    glyph(p, 5, 5)
    d:setTarget(p, W, RATE, SPAN, LAG)
    check(math.abs(d.tail - (clock + 6 / RATE)) < 1e-9, "short batch at pen speed")
    glyph(p, 25, 5)
    d:setTarget(p, W, RATE, SPAN, LAG)
    check(math.abs(d.tail - (clock + 12 / RATE)) < 1e-9, "next batch starts where the last ended")
    for i = 0, 11 do glyph(p, 40 + i * 13, 25) end
    d:setTarget(p, W, 50, SPAN, LAG)
    check(d.tail <= clock + LAG + 1e-9, "lag capped")
    check(d.queue_n == 14 * 10 * 6, "each changed pixel queued once")
end

-- A stalled frame advances the clock by a bounded step, so the pen pauses instead of jumping ahead.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    d:step(0)
    local p = page()
    for i = 0, 9 do glyph(p, 5 + i * 15, 5) end
    d:setTarget(p, W, RATE, SPAN, LAG)
    local before = d.queue_n
    local clock = d.clock
    d:step(0.6)
    check(d.clock - clock <= 0.08 + 1e-9, "clock step clamped")
    check(d.queue_n > before / 2, "stall doesn't dump the queue")
end

-- A finished line cleans in one piece, while the line still being written keeps animating.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    d:step(0)
    local p = page()
    for i = 0, 3 do glyph(p, 5 + i * 15, 5) end
    d:setTarget(p, W, RATE, SPAN, LAG)
    local cleans = run(d, 0, 1.0)
    check(#cleans == 0, "no clean before the line goes quiet")
    for i = 0, 3 do glyph(p, 5 + i * 15, 25) end
    d:setTarget(p, W, RATE, SPAN, LAG)
    cleans = run(d, 1.05, 2.0)
    check(#cleans == 1 and cleans[1].y0 == 5 and cleans[1].y1 == 14, "first line cleans whole: rows 5-14")
    check(d.row_revealed[25] > 0, "second line not yet cleaned")
end

-- Same seed, same frames.
do
    local function tape(seed)
        local d = Dissolve.new(W, H, page(), W, seed)
        d:step(0)
        local p = page()
        for i = 0, 9 do glyph(p, 5 + i * 15, 5) end
        d:setTarget(p, W, RATE, SPAN, LAG)
        local out = {}
        for f = 1, 14 do
            local box = d:step(f * 0.05)
            out[#out + 1] = box and (box.x0 .. "," .. box.x1) or "-"
        end
        return table.concat(out, " ")
    end
    check(tape(3) == tape(3), "deterministic for a seed")
end

if failures > 0 then os.exit(1) end
print("dissolve ok")
