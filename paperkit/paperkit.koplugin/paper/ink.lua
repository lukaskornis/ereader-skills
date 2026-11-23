--[[
Ink: handwriting recognition for single characters drawn with one or more strokes, no KOReader requires.
A $P point-cloud recognizer (Vatavu, Anthony, Wobbrock 2012): the strokes are resampled to N points along their
length, scaled by their larger side and centred, then compared with each template by a greedy cloud match. Stroke
order, direction and count don't matter, only where the ink is. Templates are data (`paper/ink_digits.lua`,
`paper/ink_letters.lua`) plus personal samples the user taught by correcting a misread.

    local Ink = require("paper.ink")
    local rec = Ink.new{ templates = Ink.digits(), samples = saved }
    local r = rec:recognize(strokes, { ["1"] = true, ... })  -- r.label (nil when rejected), r.score, r.second, r.ranked
    rec:add("7", strokes)  -- a personal sample; rec:samples() returns them all for saving

A stroke is a flat array { x1, y1, x2, y2, ... } in any units, y down.
]]
local Ink = {}
Ink.__index = Ink

-- Points per cloud. $P's paper found 32 enough; more only costs time (the match is about N^2.5).
Ink.N = 32
-- A match's mean point distance (in units of the drawing's larger side) maps to a score: 1 = identical,
-- 0 = this far apart or worse.
Ink.FAR = 0.15
-- Reads under this score are rejected: calibrated on the synthetic set in ink_test.lua, where every digit
-- scores above it and random scrawls mostly fall below.
Ink.THRESHOLD = 0.28
-- Personal samples kept per label; the oldest goes first.
Ink.MAX_SAMPLES = 4
-- Weight of a point's line direction against its place (see orient).
Ink.ANGLE = 0.08

local sqrt, floor, huge = math.sqrt, math.floor, math.huge

-- Total ink length.
local function inkLength(strokes)
    local len = 0
    for _, s in ipairs(strokes) do
        for j = 3, #s - 1, 2 do
            local dx, dy = s[j] - s[j - 2], s[j + 1] - s[j - 1]
            len = len + sqrt(dx * dx + dy * dy)
        end
    end
    return len
end

-- Bounding box: x0, y0, x1, y1.
function Ink.bounds(strokes)
    local x0, y0, x1, y1 = huge, huge, -huge, -huge
    for _, s in ipairs(strokes) do
        for j = 1, #s - 1, 2 do
            local x, y = s[j], s[j + 1]
            if x < x0 then x0 = x end
            if x > x1 then x1 = x end
            if y < y0 then y0 = y end
            if y > y1 then y1 = y end
        end
    end
    return x0, y0, x1, y1
end

-- n points spaced evenly along the ink; the gaps between strokes are not ink, so no point lands there.
local function resample(strokes, n)
    local xs, ys, sid = {}, {}, {}
    local len = inkLength(strokes)
    local first = strokes[1]
    if len == 0 then
        for i = 1, n do xs[i], ys[i], sid[i] = first[1], first[2], i end
        return xs, ys, sid
    end
    local step = len / (n - 1)
    local acc = 0
    xs[1], ys[1], sid[1] = first[1], first[2], 1
    local k = 1
    for si, s in ipairs(strokes) do
        -- The distance carried over from the last stroke still counts, so spacing stays even over all the ink.
        local px, py = s[1], s[2]
        for j = 3, #s - 1, 2 do
            local qx, qy = s[j], s[j + 1]
            local d = sqrt((qx - px) ^ 2 + (qy - py) ^ 2)
            while d > 0 and acc + d >= step and k < n do
                local t = (step - acc) / d
                px, py = px + t * (qx - px), py + t * (qy - py)
                k = k + 1
                xs[k], ys[k], sid[k] = px, py, si
                d = sqrt((qx - px) ^ 2 + (qy - py) ^ 2)
                acc = 0
            end
            acc = acc + d
            px, py = qx, qy
        end
    end
    local last = strokes[#strokes]
    while k < n do
        k = k + 1
        xs[k], ys[k], sid[k] = last[#last - 1], last[#last], #strokes
    end
    return xs, ys, sid
end

-- Each point's line direction, undirected (doubled angle, so up and down are the same), times Ink.ANGLE:
-- a D's straight back and an O's round side sit in the same place but run differently.
local function orient(xs, ys, sid, n)
    local cs, sn = {}, {}
    local w = Ink.ANGLE
    for i = 1, n do
        local a = (i > 1 and sid[i - 1] == sid[i]) and i - 1 or i
        local b = (i < n and sid[i + 1] == sid[i]) and i + 1 or i
        local dx, dy = xs[b] - xs[a], ys[b] - ys[a]
        local d2 = dx * dx + dy * dy
        if d2 > 0 then
            cs[i], sn[i] = w * (dx * dx - dy * dy) / d2, w * 2 * dx * dy / d2
        else
            cs[i], sn[i] = 0, 0
        end
    end
    return cs, sn
end

-- The cloud: resampled, scaled so the larger side is 1 (aspect kept: a 1 stays thin), centred on its centroid.
function Ink.cloud(strokes, n)
    n = n or Ink.N
    local xs, ys, sid = resample(strokes, n)
    local x0, y0, x1, y1 = huge, huge, -huge, -huge
    for i = 1, n do
        if xs[i] < x0 then x0 = xs[i] end
        if xs[i] > x1 then x1 = xs[i] end
        if ys[i] < y0 then y0 = ys[i] end
        if ys[i] > y1 then y1 = ys[i] end
    end
    local size = math.max(x1 - x0, y1 - y0)
    if size == 0 then size = 1 end
    local cx, cy = 0, 0
    for i = 1, n do
        xs[i], ys[i] = (xs[i] - x0) / size, (ys[i] - y0) / size
        cx, cy = cx + xs[i], cy + ys[i]
    end
    cx, cy = cx / n, cy / n
    for i = 1, n do xs[i], ys[i] = xs[i] - cx, ys[i] - cy end
    local cs, sn = orient(xs, ys, sid, n)
    return { xs = xs, ys = ys, cs = cs, sn = sn, n = n }
end

-- Greedy match from point `start` of a: each a point takes its nearest free b point; earlier pairs weigh more.
-- Stops once the sum passes `cutoff` (it can only grow), which skips most of a hopeless template.
local function cloudDistance(a, b, start, matched, cutoff)
    local n = a.n
    local ax, ay, bx, by = a.xs, a.ys, b.xs, b.ys
    local ac, as, bc, bs = a.cs, a.sn, b.cs, b.sn
    for j = 1, n do matched[j] = false end
    local sum, i = 0, start
    for step = 0, n - 1 do
        local px, py, pc, ps = ax[i], ay[i], ac[i], as[i]
        local best, bj = huge, 1
        for j = 1, n do
            if not matched[j] then
                local dx, dy, dc, ds = px - bx[j], py - by[j], pc - bc[j], ps - bs[j]
                local d = dx * dx + dy * dy + dc * dc + ds * ds
                if d < best then best, bj = d, j end
            end
        end
        matched[bj] = true
        sum = sum + (1 - step / n) * sqrt(best)
        if sum >= cutoff then return sum end
        i = i % n + 1
    end
    return sum
end

local function greedyMatch(a, b, matched, cutoff)
    local n = a.n
    local stride = floor(sqrt(n))
    local best = cutoff
    for start = 1, n, stride do
        local d1 = cloudDistance(a, b, start, matched, best)
        if d1 < best then best = d1 end
        local d2 = cloudDistance(b, a, start, matched, best)
        if d2 < best then best = d2 end
    end
    return best
end

-- Sum of the match weights: turns a weighted sum into a mean distance.
local function weightSum(n)
    local w = 0
    for step = 0, n - 1 do w = w + (1 - step / n) end
    return w
end

-- templates: { { label, strokes } } (Ink.digits(), Ink.letters()); samples: what samples() returned earlier
-- (every app's, kept whole so saving them back loses none); labels: the label set this reader answers with
-- (Ink.set("123456789")), the default `allow` of recognize, so a digit sample never reads in a letter grid.
function Ink.new(opts)
    opts = opts or {}
    local self = setmetatable({ n = opts.n or Ink.N, list = {}, user = {}, labels = opts.labels }, Ink)
    self.matched = {}
    self.wsum = weightSum(self.n)
    for _, t in ipairs(opts.templates or {}) do
        table.insert(self.list, { label = t[1], cloud = Ink.cloud(t[2], self.n) })
    end
    for _, s in ipairs(opts.samples or {}) do self:addCloud(s.label, Ink.unpackCloud(s.points, self.n)) end
    return self
end

function Ink:addCloud(label, cloud)
    if not label or not cloud then return end
    local mine = {}
    for _, u in ipairs(self.user) do
        if u.label == label then table.insert(mine, u) end
    end
    if #mine >= Ink.MAX_SAMPLES then self:removeEntry(mine[1]) end
    local entry = { label = label, cloud = cloud, user = true }
    table.insert(self.user, entry)
    table.insert(self.list, entry)
end

function Ink:removeEntry(entry)
    for _, t in ipairs({ self.user, self.list }) do
        for i = #t, 1, -1 do
            if t[i] == entry then table.remove(t, i) end
        end
    end
end

-- Teaches a personal sample: these strokes mean `label`.
function Ink:add(label, strokes)
    assert(type(label) == "string" and label ~= "", "Ink:add needs a label")
    assert(strokes and #strokes > 0, "Ink:add needs strokes")
    self:addCloud(label, Ink.cloud(strokes, self.n))
end

-- Personal samples as plain tables for settings: { { label, points = "x,y,x,y,..." } }.
function Ink:samples()
    local out = {}
    for _, u in ipairs(self.user) do
        local p = {}
        for i = 1, u.cloud.n do
            p[#p + 1] = string.format("%.3f", u.cloud.xs[i])
            p[#p + 1] = string.format("%.3f", u.cloud.ys[i])
        end
        table.insert(out, { label = u.label, points = table.concat(p, ",") })
    end
    return out
end

function Ink.unpackCloud(points, n)
    if type(points) ~= "string" then return nil end
    local xs, ys, k = {}, {}, 0
    for v in points:gmatch("[^,]+") do
        k = k + 1
        local i = floor((k + 1) / 2)
        if k % 2 == 1 then xs[i] = tonumber(v) else ys[i] = tonumber(v) end
    end
    if k ~= 2 * n then return nil end
    -- Stroke breaks aren't saved: the direction is taken along the whole cloud, which only blurs a corner.
    local sid = {}
    for i = 1, n do sid[i] = 1 end
    local cs, sn = orient(xs, ys, sid, n)
    return { xs = xs, ys = ys, cs = cs, sn = sn, n = n }
end

-- Best label, its score and the runner-up label; label is nil when the best score is under the threshold.
-- allow: optional set of labels to consider (Sudoku leaves out 0). ranked: labels best first, up to `keep`.
-- Every other point of a cloud: the coarse pass's cloud (the points are evenly spaced, so this is a resample).
local function coarse(c)
    if c.coarse then return c.coarse end
    local h = { xs = {}, ys = {}, cs = {}, sn = {}, n = math.floor(c.n / 2) }
    for i = 1, h.n do
        local j = 2 * i - 1
        h.xs[i], h.ys[i], h.cs[i], h.sn[i] = c.xs[j], c.ys[j], c.cs[j], c.sn[j]
    end
    c.coarse = h
    return h
end

-- Best distance per label for the `keep` best labels, matching `probe` with each allowed entry's cloud (or
-- its coarse cloud); any template worse than the last of them can't change the ranking, so its match stops early.
local function rank(list, probe, allow, keep, matched, use_coarse)
    local best, ranked = {}, {}
    for _, t in ipairs(list) do
        if not allow or allow[t.label] then
            local cutoff = #ranked >= keep and best[ranked[keep]] or huge
            if best[t.label] and best[t.label] < cutoff then cutoff = best[t.label] end
            local d = greedyMatch(probe, use_coarse and coarse(t.cloud) or t.cloud, matched, cutoff)
            if d < cutoff or (not best[t.label] and #ranked < keep) then
                if not best[t.label] then table.insert(ranked, t.label) end
                if not best[t.label] or d < best[t.label] then best[t.label] = d end
                table.sort(ranked, function(a, b) return best[a] < best[b] end)
                if #ranked > keep then
                    best[ranked[#ranked]] = nil
                    ranked[#ranked] = nil
                end
            end
        end
    end
    return best, ranked
end

-- Many templates (26 letters, several ways each) first go through a coarse pass at half the points (about a
-- fifth of the cost); only the COARSE_KEEP labels it ranks best get the full match.
Ink.COARSE_FROM = 30
Ink.COARSE_KEEP = 8

function Ink:recognize(strokes, allow, keep)
    assert(strokes and #strokes > 0, "Ink:recognize needs strokes")
    keep = keep or 4
    allow = allow or self.labels
    local cloud = Ink.cloud(strokes, self.n)
    local count = 0
    for _, t in ipairs(self.list) do
        if not allow or allow[t.label] then count = count + 1 end
    end
    if count >= Ink.COARSE_FROM then
        local _, short = rank(self.list, coarse(cloud), allow, math.max(keep, Ink.COARSE_KEEP), self.matched, true)
        allow = {}
        for _, label in ipairs(short) do allow[label] = true end
    end
    local best, ranked = rank(self.list, cloud, allow, keep, self.matched)
    local function score(label)
        if not label then return 0 end
        return math.max(0, 1 - best[label] / self.wsum / Ink.FAR)
    end
    local top = ranked[1]
    local s = score(top)
    return {
        label = s >= Ink.THRESHOLD and top or nil,
        best = top,
        score = s,
        second = ranked[2],
        second_score = score(ranked[2]),
        ranked = ranked,
    }
end

-- A zigzag or scribble (an erase gesture): the ink turns back on itself again and again and is much longer
-- than the drawing is big. Digits turn back at most twice (a closed 4); smooth loops (0, 8) never do.
Ink.SCRIBBLE_TURNS = 3
Ink.SCRIBBLE_LENGTH = 2.0

-- turns: how many sharp reversals make a zigzag (default SCRIBBLE_TURNS); letters pass SCRIBBLE_TURNS_LETTERS,
-- since M and W turn back three times.
Ink.SCRIBBLE_TURNS_LETTERS = 5

function Ink.isScribble(strokes, need)
    local x0, y0, x1, y1 = Ink.bounds(strokes)
    local size = math.max(x1 - x0, y1 - y0)
    if size <= 0 then return false end
    local len = inkLength(strokes)
    if len < Ink.SCRIBBLE_LENGTH * size then return false end
    -- Directions over steps of a twentieth of the size, so jitter doesn't count as turns.
    local turns = 0
    for _, s in ipairs(strokes) do
        local n = math.max(2, floor(inkLength({ s }) / (size / 20)) + 1)
        local xs, ys = resample({ s }, n)
        -- Each step is compared with the one two back: a sharp corner splits over the step that straddles it.
        local ax, ay, bx, by, since = nil, nil, nil, nil, 99
        for i = 2, n do
            local dx, dy = xs[i] - xs[i - 1], ys[i] - ys[i - 1]
            local d = sqrt(dx * dx + dy * dy)
            if d > 0 then
                dx, dy = dx / d, dy / d
                since = since + 1
                if ax and dx * ax + dy * ay < -0.5 and since > 2 then
                    turns, since = turns + 1, 0
                end
                ax, ay, bx, by = bx, by, dx, dy
            end
        end
    end
    return turns >= (need or Ink.SCRIBBLE_TURNS)
end

local HERE = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"

-- The built-in digit templates (0-9, several ways each).
function Ink.digits() return dofile(HERE .. "ink_digits.lua") end

-- The built-in capital letters (A-Z, several ways each).
function Ink.letters() return dofile(HERE .. "ink_letters.lua") end

-- A label set from a string of one-character labels: Ink.set("ABC") = { A = true, B = true, C = true }.
function Ink.set(chars)
    local t = {}
    for ch in chars:gmatch(".") do t[ch] = true end
    return t
end

return Ink
