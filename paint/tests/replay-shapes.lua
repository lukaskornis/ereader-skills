-- Replays the golden tape through the shape recognizer and fails on any wrong kind.
-- Run from the repo root: luajit paint/tests/replay-shapes.lua [out.pgm]
-- With out.pgm it also draws every stroke (grey) and its recognized shape (black) into a grid to look at.
local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local Shapes = dofile(here .. "../paint.koplugin/shapes.lua")
local tape = dofile(here .. "shapes-tape.lua")

local function parse(s)
    local pts = {}
    for x, y in s:gmatch("(%-?%d+),(%-?%d+)") do pts[#pts + 1] = { x = tonumber(x), y = tonumber(y) } end
    return pts
end

local function passes(expect, kind)
    if expect == "open" then return kind ~= "box" and kind ~= "triangle" and kind ~= "polygon" and kind ~= "ellipse"
        and kind ~= "arrow" end
    return expect == (kind or "none")
end

local COLS, CELL = 6, 220
local img, iw, ih
if arg[1] then
    iw, ih = COLS * CELL, math.ceil(#tape / COLS) * CELL
    img = {}
    for i = 1, iw * ih do img[i] = 255 end
end
local function plot(cell, pts, box, v)
    local ox, oy = (cell - 1) % COLS * CELL + 10, math.floor((cell - 1) / COLS) * CELL + 10
    local sc = (CELL - 20) / math.max(box.x2 - box.x1, box.y2 - box.y1, 1)
    for k = 2, #pts do
        local a, b = pts[k - 1], pts[k]
        for t = 0, 30 do
            local x = math.floor(ox + (a.x + (b.x - a.x) * t / 30 - box.x1) * sc)
            local y = math.floor(oy + (a.y + (b.y - a.y) * t / 30 - box.y1) * sc)
            if x >= 0 and y >= 0 and x < iw and y < ih then img[y * iw + x + 1] = math.min(img[y * iw + x + 1], v) end
        end
    end
end

local failed = 0
for i, row in ipairs(tape) do
    local pts = parse(row.pts)
    local kind, out = Shapes.recognize(pts)
    local ok = passes(row.expect, kind)
    if not ok then failed = failed + 1 end
    print(string.format("%-4s %-16s expect %-9s got %s", ok and "ok" or "FAIL", row.name, row.expect, kind or "none"))
    if img then
        local box = { x1 = math.huge, y1 = math.huge, x2 = -math.huge, y2 = -math.huge }
        for _, p in ipairs(pts) do
            box.x1, box.y1 = math.min(box.x1, p.x), math.min(box.y1, p.y)
            box.x2, box.y2 = math.max(box.x2, p.x), math.max(box.y2, p.y)
        end
        plot(i, pts, box, ok and 170 or 90)
        if out then plot(i, out, box, 0) end
    end
end
if img then
    local f = assert(io.open(arg[1], "wb"))
    f:write("P5\n", iw, " ", ih, "\n255\n")
    for i = 1, #img do f:write(string.char(img[i])) end
    f:close()
end
print(failed == 0 and "PASS" or ("FAILED " .. failed))
os.exit(failed == 0 and 0 or 1)
