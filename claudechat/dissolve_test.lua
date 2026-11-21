-- luajit claudechat/dissolve_test.lua
package.path = "claudechat/claudechat.koplugin/?.lua;" .. package.path
local ffi = require("ffi")
local Dissolve = require("dissolve")

local W, H = 200, 60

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

local function run(d, from, to)
    local t = from
    while t <= to do
        d:step(t)
        t = t + 0.05
    end
end

local failures = 0
local function check(ok, what)
    if not ok then
        failures = failures + 1
        print("FAIL " .. what)
    end
end

-- Every pixel ends as the target: black and white while animating, full grey once its row is clean.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    local p = page()
    for i = 0, 9 do glyph(p, 5 + i * 15, 5) end
    for i = 0, 4 do glyph(p, 5 + i * 15, 25) end
    d:setTarget(p, W, 0, 0.4, 0.25, 0.6)
    run(d, 0, 0.7)
    check(not d:busy(), "queue drains")
    for i = 0, W * H - 1 do
        if (d.shown[i] < 128) ~= (p[i] < 128) then check(false, "bw matches at " .. i) break end
    end
    run(d, 0.7, 2)
    check(ffi.string(d.shown, W * H) == ffi.string(p, W * H), "clean rows get the greys back")
end

-- Reading order: the first line's ink lands before the second line's, left letters before right ones.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    local p = page()
    glyph(p, 5, 5); glyph(p, 180, 5); glyph(p, 5, 25)
    d:setTarget(p, W, 0, 1.0, 0.1, 0.6)
    local first = {}
    for k = 0, d.queue_n - 1 do
        local i, t = d.queue_idx[k], d.queue_t[k]
        local key = (math.floor(i / W) < 20 and "line1" or "line2") .. (i % W < 100 and "L" or "R")
        first[key] = math.max(first[key] or 0, t)
    end
    check(first.line1L < first.line1R, "left before right")
    check(first.line1R < first.line2L + 0.11, "line one before line two")
end

-- Text that arrives mid-sweep waits for the sweep before it, but never more than the lag cap.
do
    local d = Dissolve.new(W, H, page(), W, 7)
    local p = page()
    glyph(p, 5, 5)
    d:setTarget(p, W, 0, 0.4, 0.2, 0.6)
    glyph(p, 25, 5)
    d:setTarget(p, W, 0.1, 0.4, 0.2, 0.6)
    check(d.tail > 0.79 and d.tail < 0.81, "second sweep starts after the first")
    glyph(p, 45, 5)
    d:setTarget(p, W, 0.1, 5, 0.2, 0.6)
    check(d.tail <= 0.1 + 0.6 + 5 + 1e-9, "lag capped")
    check(d.queue_n == 3 * 10 * 6, "each changed pixel queued once")
end

-- Same seed, same frames.
do
    local function tape(seed)
        local d = Dissolve.new(W, H, page(), W, seed)
        local p = page()
        for i = 0, 9 do glyph(p, 5 + i * 15, 5) end
        d:setTarget(p, W, 0, 0.4, 0.25, 0.6)
        local out = {}
        for f = 0, 14 do
            local box = d:step(f * 0.05)
            out[#out + 1] = box and (box.x0 .. "," .. box.x1) or "-"
        end
        return table.concat(out, " ")
    end
    check(tape(3) == tape(3), "deterministic for a seed")
end

if failures > 0 then os.exit(1) end
print("dissolve ok")
