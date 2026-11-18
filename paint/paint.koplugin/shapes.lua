--[[
Shape recognizer for Paint. Turns one finished stroke into a clean line, arrow, box, triangle, polygon,
polyline or ellipse, or returns nil so the stroke stays freehand. Pure Lua with no KOReader dependencies, so
the golden tape in paint/tests replays it on the Mac with luajit.

The stroke is resampled to evenly spaced points; a corner is a point where the path turns sharply within a
short window. Corners split the stroke into sides; when every side is straight the stroke is a polygon, and
its corners are where the fitted sides meet. A closed stroke without corners is fitted with an ellipse.
]]
local Shapes = {}

local M = 96              -- resampled points per stroke
local WIN = 4             -- corner window in resampled points, about 4% of the path
local CORNER_TURN = 50    -- degrees turned within the window that make a corner (a circle turns ~30)
local CORNER_SHARP = 0.7  -- share of that turn already made within half the window
local STRAIGHT = 0.08    -- how far a side may wander from its chord, as a share of its length
local LINE_WANDER = 0.07  -- the same for a whole stroke to count as one line
local MIN_PX = 12         -- wander always allowed, for short sides
local MIN_PATH = 40       -- shorter strokes stay freehand
local CLOSE_GAP = 0.2     -- end-to-start gap, as a share of the box diagonal, that still closes a shape
local LINE_SNAP = 5       -- degrees from an axis that snap a line or arrow to it
local SHAPE_SNAP = 8      -- the same for boxes and ellipses
local RECT_ANGLE = 22     -- how far a box corner may be from 90 degrees
local SQUARE = 0.06       -- sides this close in length become a square (circle for ellipses)
local ELLIPSE_MEAN, ELLIPSE_MAX = 0.08, 0.25

local sqrt, atan2, cos, sin, abs, floor, pi = math.sqrt, math.atan2, math.cos, math.sin, math.abs, math.floor, math.pi

local function dist(a, b) return sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) end
local function pt(x, y) return { x = floor(x + 0.5), y = floor(y + 0.5) } end

local function turnAngle(a, b, c)
    local v1x, v1y, v2x, v2y = b.x - a.x, b.y - a.y, c.x - b.x, c.y - b.y
    return abs(atan2(v1x * v2y - v1y * v2x, v1x * v2x + v1y * v2y)) * 180 / pi
end

-- Snaps an angle (degrees) to the nearest multiple of 90 when within tol.
local function snapAngle(a, tol)
    local q = floor(a / 90 + 0.5) * 90
    if abs(a - q) < tol then return q end
    return a
end

local function pathLength(p)
    local len = 0
    for i = 2, #p do len = len + dist(p[i - 1], p[i]) end
    return len
end

-- n points evenly spaced along the path. Closed: around the loop, the first point not repeated at the end.
local function resample(p, n, closed)
    local src = p
    if closed then
        src = {}
        for i = 1, #p do src[i] = p[i] end
        src[#src + 1] = p[1]
    end
    local len = pathLength(src)
    local step = len / (closed and n or n - 1)
    local out = { { x = src[1].x, y = src[1].y } }
    local i, into, want = 2, 0, step
    while #out < n and i <= #src do
        local a, b = src[i - 1], src[i]
        local seg = dist(a, b)
        if into + seg >= want and seg > 0 then
            local t = (want - into) / seg
            out[#out + 1] = { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t }
            want = want + step
        else
            into = into + seg
            i = i + 1
        end
    end
    while #out < n do out[#out + 1] = { x = src[#src].x, y = src[#src].y } end
    return out, len
end

-- Indices of sharp turns, strongest first kept, none closer than the window to another.
local function findCorners(r, closed)
    local m = #r
    local turns = {}
    local function at(i)
        if closed then return r[(i - 1) % m + 1] end
        return r[i]
    end
    local half = WIN / 2
    for i = 1, m do
        if closed or (i > WIN and i <= m - WIN) then
            local t = turnAngle(at(i - WIN), r[i], at(i + WIN))
            -- A corner turns almost fully within half the window too; a smooth bend only about half as much.
            if t >= CORNER_TURN and turnAngle(at(i - half), r[i], at(i + half)) >= CORNER_SHARP * t then
                turns[#turns + 1] = { i = i, t = t }
            end
        end
    end
    table.sort(turns, function(u, v) return u.t > v.t end)
    local kept = {}
    for _, c in ipairs(turns) do
        local free = true
        for _, k in ipairs(kept) do
            local d = abs(c.i - k)
            if closed then d = math.min(d, m - d) end
            if d <= WIN then free = false break end
        end
        if free then kept[#kept + 1] = c.i end
    end
    table.sort(kept)
    return kept
end

-- Points r[i..j] walking forward, wrapping on a closed path.
local function span(r, i, j)
    local m, out = #r, {}
    local k = i
    while true do
        out[#out + 1] = r[k]
        if k == j then break end
        k = k % m + 1
    end
    return out
end

local function straight(points, share)
    local a, b = points[1], points[#points]
    local len = dist(a, b)
    if len == 0 then return false end
    local limit = math.max(MIN_PX, share * len)
    for _, p in ipairs(points) do
        if abs((b.x - a.x) * (a.y - p.y) - (a.x - p.x) * (b.y - a.y)) / len > limit then return false end
    end
    return true
end

-- Least-squares line through the inner part of a side (its ends bend into the neighbouring corners).
local function fitLine(points)
    local n = #points
    local trim = n > 6 and floor(n / 5) or 0
    local sx, sy, k = 0, 0, 0
    for i = 1 + trim, n - trim do sx, sy, k = sx + points[i].x, sy + points[i].y, k + 1 end
    local cx, cy = sx / k, sy / k
    local xx, xy, yy = 0, 0, 0
    for i = 1 + trim, n - trim do
        local dx, dy = points[i].x - cx, points[i].y - cy
        xx, xy, yy = xx + dx * dx, xy + dx * dy, yy + dy * dy
    end
    local a = snapAngle(0.5 * atan2(2 * xy, xx - yy) * 180 / pi, LINE_SNAP) * pi / 180
    return { x = cx, y = cy, dx = cos(a), dy = sin(a) }
end

local function onLine(l, p)
    local t = (p.x - l.x) * l.dx + (p.y - l.y) * l.dy
    return pt(l.x + l.dx * t, l.y + l.dy * t)
end

local function meet(l1, l2, fallback)
    local den = l1.dx * l2.dy - l1.dy * l2.dx
    if abs(den) < 0.2 then return fallback end
    local t = ((l2.x - l1.x) * l2.dy - (l2.y - l1.y) * l2.dx) / den
    return { x = l1.x + l1.dx * t, y = l1.y + l1.dy * t }
end

local function line(a, b)
    local ang = atan2(b.y - a.y, b.x - a.x) * 180 / pi
    local snapped = snapAngle(ang, LINE_SNAP)
    if snapped == ang then return { pt(a.x, a.y), pt(b.x, b.y) } end
    local mx, my, h = (a.x + b.x) / 2, (a.y + b.y) / 2, dist(a, b) / 2
    local r = snapped * pi / 180
    return { pt(mx - cos(r) * h, my - sin(r) * h), pt(mx + cos(r) * h, my + sin(r) * h) }
end

-- Arrow: a straight shaft from the start to its first corner (the tip), then a head that stays near the tip,
-- behind it, with a wing on each side. The head is redrawn symmetric.
local function arrow(r, corners, len)
    local tipi = corners[1]
    if not tipi then return nil end
    local tail, tip = r[1], r[tipi]
    local shaft = dist(tail, tip)
    if shaft < 0.4 * len or not straight(span(r, 1, tipi), STRAIGHT) then return nil end
    local dx, dy = (tip.x - tail.x) / shaft, (tip.y - tail.y) / shaft
    local wings = {}
    for i = tipi + 1, #r do
        local p = r[i]
        local ux, uy = p.x - tip.x, p.y - tip.y
        local along, side = ux * dx + uy * dy, dx * uy - dy * ux
        if ux * ux + uy * uy > (0.6 * shaft) ^ 2 or along > 0.15 * shaft then return nil end
        local s = side < 0 and 1 or 2
        local d = sqrt(ux * ux + uy * uy)
        if abs(side) >= math.max(MIN_PX / 2, 0.06 * shaft) and (not wings[s] or d > wings[s].d) then
            wings[s] = { d = d, ang = atan2(abs(side), -along) }
        end
    end
    if not (wings[1] and wings[2]) then return nil end
    local wlen = (wings[1].d + wings[2].d) / 2
    local wang = (wings[1].ang + wings[2].ang) / 2
    if wlen < math.max(MIN_PX, 0.1 * shaft) or wang < 10 * pi / 180 or wang > 80 * pi / 180 then return nil end
    local s = line(tail, tip)
    local a, b = s[1], s[2]
    local back = atan2(a.y - b.y, a.x - b.x)
    return { a, b, pt(b.x + cos(back - wang) * wlen, b.y + sin(back - wang) * wlen), b,
        pt(b.x + cos(back + wang) * wlen, b.y + sin(back + wang) * wlen) }
end

-- Ellipse through a closed stroke: orientation from the point spread (snapped to the axes), size from the
-- extents in that frame. Returns nil when the stroke strays too far from it.
local function ellipse(r)
    local m = #r
    local cx, cy = 0, 0
    for _, p in ipairs(r) do cx, cy = cx + p.x, cy + p.y end
    cx, cy = cx / m, cy / m
    local xx, xy, yy = 0, 0, 0
    for _, p in ipairs(r) do
        local dx, dy = p.x - cx, p.y - cy
        xx, xy, yy = xx + dx * dx, xy + dx * dy, yy + dy * dy
    end
    local ang = snapAngle(0.5 * atan2(2 * xy, xx - yy) * 180 / pi, SHAPE_SNAP) * pi / 180
    local ca, sa = cos(ang), sin(ang)
    local u0, u1, v0, v1 = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(r) do
        local u, v = (p.x - cx) * ca + (p.y - cy) * sa, -(p.x - cx) * sa + (p.y - cy) * ca
        u0, u1, v0, v1 = math.min(u0, u), math.max(u1, u), math.min(v0, v), math.max(v1, v)
    end
    local a, b = (u1 - u0) / 2, (v1 - v0) / 2
    if a < MIN_PX or b < MIN_PX then return nil end
    local mu, mv = (u0 + u1) / 2, (v0 + v1) / 2
    cx, cy = cx + mu * ca - mv * sa, cy + mu * sa + mv * ca
    local sum, worst = 0, 0
    for _, p in ipairs(r) do
        local u, v = (p.x - cx) * ca + (p.y - cy) * sa, -(p.x - cx) * sa + (p.y - cy) * ca
        local e = abs(sqrt((u / a) ^ 2 + (v / b) ^ 2) - 1)
        sum, worst = sum + e, math.max(worst, e)
    end
    if sum / m > ELLIPSE_MEAN or worst > ELLIPSE_MAX then return nil end
    if abs(a - b) <= SQUARE * math.max(a, b) then a, b = (a + b) / 2, (a + b) / 2 end
    local n = math.max(24, floor(2 * pi * math.max(a, b) / 6))
    local out = {}
    for k = 0, n do
        local t = 2 * pi * k / n
        local u, v = a * cos(t), b * sin(t)
        out[#out + 1] = pt(cx + u * ca - v * sa, cy + u * sa + v * ca)
    end
    return out
end

-- A box from four corners whose angles are all near 90 degrees: orientation from the sides (snapped to the
-- axes), each edge at the average of the two corners on it.
local function rectangle(c)
    for i = 1, 4 do
        if abs(turnAngle(c[(i + 2) % 4 + 1], c[i], c[i % 4 + 1]) - 90) > RECT_ANGLE then return nil end
    end
    local sx, sy = 0, 0
    for i = 1, 4 do
        local a = 4 * atan2(c[i % 4 + 1].y - c[i].y, c[i % 4 + 1].x - c[i].x)
        sx, sy = sx + cos(a), sy + sin(a)
    end
    local ang = snapAngle(atan2(sy, sx) / 4 * 180 / pi, SHAPE_SNAP) * pi / 180
    local ca, sa = cos(ang), sin(ang)
    local us, vs = {}, {}
    for i = 1, 4 do
        us[i] = c[i].x * ca + c[i].y * sa
        vs[i] = -c[i].x * sa + c[i].y * ca
    end
    table.sort(us)
    table.sort(vs)
    local u0, u1, v0, v1 = (us[1] + us[2]) / 2, (us[3] + us[4]) / 2, (vs[1] + vs[2]) / 2, (vs[3] + vs[4]) / 2
    if abs((u1 - u0) - (v1 - v0)) <= SQUARE * math.max(u1 - u0, v1 - v0) then
        local h, mu, mv = (u1 - u0 + v1 - v0) / 4, (u0 + u1) / 2, (v0 + v1) / 2
        u0, u1, v0, v1 = mu - h, mu + h, mv - h, mv + h
    end
    local function P(u, v) return pt(u * ca - v * sa, u * sa + v * ca) end
    local p1 = P(u0, v0)
    return { p1, P(u1, v0), P(u1, v1), P(u0, v1), p1 }
end

-- Drops an overshoot past the start and reports whether the stroke closes on itself.
local function closeLoop(p, len)
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    for _, q in ipairs(p) do
        x0, y0, x1, y1 = math.min(x0, q.x), math.min(y0, q.y), math.max(x1, q.x), math.max(y1, q.y)
    end
    local diag = sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
    if len < 2.2 * diag then return p, false end
    local n = #p
    local best, best_d, walked = n, dist(p[n], p[1]), 0
    for i = n - 1, 2, -1 do
        walked = walked + dist(p[i], p[i + 1])
        if walked > 0.35 * len then break end
        local d = dist(p[i], p[1])
        if d < best_d then best, best_d = i, d end
    end
    if best_d > CLOSE_GAP * diag then return p, false end
    local out = {}
    for i = 1, best do out[i] = p[i] end
    return out, true
end

local function closedShape(p)
    local r = resample(p, M, true)
    local corners = findCorners(r, true)
    local k = #corners
    if k >= 3 and k <= 12 then
        local sides, ok = {}, true
        for i = 1, k do
            local s = span(r, corners[i], corners[i % k + 1])
            if not straight(s, STRAIGHT) then ok = false break end
            sides[i] = fitLine(s)
        end
        if ok then
            local c = {}
            for i = 1, k do c[i] = meet(sides[(i + k - 2) % k + 1], sides[i], r[corners[i]]) end
            if k == 4 then
                local box = rectangle(c)
                if box then return "box", box end
            end
            local out = {}
            for i = 1, k do out[i] = pt(c[i].x, c[i].y) end
            out[k + 1] = out[1]
            return k == 3 and "triangle" or "polygon", out
        end
    end
    local e = ellipse(r)
    if e then return "ellipse", e end
    return nil
end

local function openShape(p)
    local r, len = resample(p, M, false)
    local corners = findCorners(r, false)
    if #corners == 0 then
        if straight(p, LINE_WANDER) then return "line", line(p[1], p[#p]) end
        return nil
    end
    local a = arrow(r, corners, len)
    if a then return "arrow", a end
    local rev = {}
    for i = 1, #r do rev[i] = r[#r + 1 - i] end
    local rc = {}
    for i = #corners, 1, -1 do rc[#rc + 1] = #r + 1 - corners[i] end
    a = arrow(rev, rc, len)
    if a then return "arrow", a end
    local k = #corners
    if k > 10 then return nil end
    local idx = { 1 }
    for _, c in ipairs(corners) do idx[#idx + 1] = c end
    idx[#idx + 1] = #r
    local sides = {}
    for i = 1, #idx - 1 do
        local s = span(r, idx[i], idx[i + 1])
        if not straight(s, STRAIGHT) then return nil end
        sides[i] = fitLine(s)
    end
    local out = { onLine(sides[1], p[1]) }
    for i = 2, #idx - 1 do
        local q = meet(sides[i - 1], sides[i], r[idx[i]])
        out[#out + 1] = pt(q.x, q.y)
    end
    out[#out + 1] = onLine(sides[#sides], p[#p])
    return "polyline", out
end

-- Returns kind ("line", "arrow", "polyline", "triangle", "box", "polygon", "ellipse") and the clean points
-- to draw as straight segments, or nil when the stroke is no shape.
function Shapes.recognize(pts)
    if #pts < 2 then return nil end
    local len = pathLength(pts)
    if len < MIN_PATH then return nil end
    local p, closed = closeLoop(pts, len)
    if closed then return closedShape(p) end
    return openShape(p)
end

return Shapes
