--[[
Maze rules with no KOReader dependency: seeded perfect-maze generation, the pen (per-axis wall clamping)
and the trail (rewinds when the pen retraces it). Positions are in cell units: x in [0, cols], y in [0, rows],
the start cell is (0, 0) and the goal cell is (cols - 1, rows - 1).
]]
local Logic = {}

-- newest: percent of steps that extend the newest branch (high = long winding corridors, low = bushy);
-- rooms: open 2x2 plazas per 1000 cells (landmarks); tries: candidate mazes generated, the best-scoring is kept.
Logic.SIZES = {
    { key = "tiny", name = "Tiny", cols = 6, newest = 95, rooms = 0, tries = 1 },
    { key = "small", name = "Small", cols = 10, newest = 90, rooms = 0, tries = 3 },
    { key = "medium", name = "Medium", cols = 16, newest = 80, rooms = 8, tries = 5 },
    { key = "large", name = "Large", cols = 24, newest = 80, rooms = 12, tries = 7 },
    { key = "huge", name = "Huge", cols = 36, newest = 78, rooms = 14, tries = 9 },
}

local MARGIN = 0.2 -- how close the pen centre may get to a wall
local STEP = 0.1 -- longest pen step; shorter than the blocked zone across a wall (2 * MARGIN), so no tunnelling
local SPACING = 0.12 -- distance between stored trail points
local REACH = 0.3 -- the pen within this of an older stretch of its trail rewinds onto it
local TIGHT_R, TIGHT_T = 0.1, 0.12 -- retrace right on the line once the pen is this far back along the trail
local WIDE_T = 0.35 -- retrace within REACH once the pen is this far back (REACH + a margin)
Logic.MARGIN, Logic.REACH = MARGIN, REACH

function Logic.size(key)
    for _, size in ipairs(Logic.SIZES) do
        if size.key == key then return size end
    end
    return Logic.SIZES[2]
end

-- Park-Miller: exact in doubles, deterministic. Returns 1..n.
function Logic.rng(seed)
    local s = (seed % 2147483646) + 1
    return function(n)
        s = (s * 16807) % 2147483647
        return s % n + 1
    end
end

-- Walls ---------------------------------------------------------------------------------------------
-- openH[cy * (cols + 1) + cx + 1]: passage between cells (cx - 1, cy) and (cx, cy).
-- openV[cy * cols + cx + 1]: passage between cells (cx, cy - 1) and (cx, cy). Border passages never open.

local function hOpen(g, cx, cy) return g.openH[cy * (g.cols + 1) + cx + 1] == true end
local function vOpen(g, cx, cy) return g.openV[cy * g.cols + cx + 1] == true end
Logic.hOpen, Logic.vOpen = hOpen, vOpen

-- Growing-tree carve: extends the newest branch most of the time (long corridors) and a random older one
-- otherwise (junctions). Patches of the map prefer horizontal or vertical runs (a visible grain that works as
-- landmarks), and open 2x2 plazas are pre-joined so the tree enters them whole.
local function carve(g)
    local cols, rows = g.cols, g.rows
    local profile = Logic.size(g.size)
    local rnd = Logic.rng(g.seed)
    local openH, openV, seen, group = {}, {}, {}, {}
    for i = 1, (cols + 1) * rows do openH[i] = false end
    for i = 1, cols * (rows + 1) do openV[i] = false end

    local rooms = {}
    local want = math.floor(cols * rows * profile.rooms / 1000)
    for _ = 1, want * 4 do
        if #rooms >= want then break end
        local rx, ry = rnd(cols - 1) - 1, rnd(rows - 1) - 1
        local a0, b0, c0, d0 = ry * cols + rx, ry * cols + rx + 1, (ry + 1) * cols + rx, (ry + 1) * cols + rx + 1
        local free4 = a0 ~= 0 and b0 ~= 0 and d0 ~= cols * rows - 1 and b0 ~= cols * rows - 1
            and not (group[a0] or group[b0] or group[c0] or group[d0])
        if free4 then
            local room = { a0, b0, c0, d0 }
            for _, c in ipairs(room) do group[c] = room end
            rooms[#rooms + 1] = room
            openH[ry * (cols + 1) + rx + 2] = true
            openH[(ry + 1) * (cols + 1) + rx + 2] = true
            openV[(ry + 1) * cols + rx + 1] = true
            openV[(ry + 1) * cols + rx + 2] = true
        end
    end

    local act, na = { 0 }, 1
    local cand = {}
    seen[0] = true
    while na > 0 do
        local idx = na
        if rnd(100) > profile.newest then idx = rnd(na) end
        local cur = act[idx]
        local cx = cur % cols
        local cy = (cur - cx) / cols
        local horizontal = (math.floor(cx * 3 / cols) + math.floor(cy * 3 / rows)) % 2 == 0
        local k = 0
        local function add(d, weight)
            for _ = 1, weight do k = k + 1; cand[k] = d end
        end
        if cx > 0 and not seen[cur - 1] then add(1, horizontal and 3 or 1) end
        if cx < cols - 1 and not seen[cur + 1] then add(2, horizontal and 3 or 1) end
        if cy > 0 and not seen[cur - cols] then add(3, horizontal and 1 or 3) end
        if cy < rows - 1 and not seen[cur + cols] then add(4, horizontal and 1 or 3) end
        if k == 0 then
            act[idx] = act[na]
            na = na - 1
        else
            local d = cand[rnd(k)]
            local nxt
            if d == 1 then
                nxt = cur - 1
                openH[cy * (cols + 1) + cx + 1] = true
            elseif d == 2 then
                nxt = cur + 1
                openH[cy * (cols + 1) + cx + 2] = true
            elseif d == 3 then
                nxt = cur - cols
                openV[cy * cols + cx + 1] = true
            else
                nxt = cur + cols
                openV[(cy + 1) * cols + cx + 1] = true
            end
            local room = group[nxt]
            if room then
                for _, c in ipairs(room) do
                    seen[c] = true
                    na = na + 1
                    act[na] = c
                end
            else
                seen[nxt] = true
                na = na + 1
                act[na] = nxt
            end
        end
    end
    g.openH, g.openV, g.plazas = openH, openV, #rooms
end

local function newResult() return { erased = false, from = 1, ex1 = 0, ey1 = 0, ex2 = 0, ey2 = 0 } end

-- Clears the trail: the pen goes back to the middle of the start cell.
function Logic.clear(g)
    g.p = { 0.5, 0.5 }
    g.c = { 0 } -- g.c[i]: trail length up to point i
    g.n = 1
    g.hx, g.hy = 0.5, 0.5
    g.ox, g.oy = 0, 0
    g.done = false
    g.r = newResult()
end

-- Maze quality ---------------------------------------------------------------------------------------
-- Scores how interesting the route is to find: a long winding solution with many junctions, junctions where
-- going straight or toward the goal is wrong (people favour momentum and the goal's direction), and long
-- decoy branches, most of all near the goal where hope runs highest.
function Logic.analyse(g)
    local cols, rows = g.cols, g.rows
    local total = cols * rows
    local prev, order = { [0] = -1 }, { 0 }
    local head, tail = 1, 1
    while head <= tail do
        local cur = order[head]
        head = head + 1
        local cx = cur % cols
        local cy = (cur - cx) / cols
        local function visit(nxt)
            if prev[nxt] == nil then
                prev[nxt] = cur
                tail = tail + 1
                order[tail] = nxt
            end
        end
        if cx > 0 and hOpen(g, cx, cy) then visit(cur - 1) end
        if cx < cols - 1 and hOpen(g, cx + 1, cy) then visit(cur + 1) end
        if cy > 0 and vOpen(g, cx, cy) then visit(cur - cols) end
        if cy < rows - 1 and vOpen(g, cx, cy + 1) then visit(cur + cols) end
    end
    local goal = total - 1
    if prev[goal] == nil then return nil end
    local height, kids, deadEnds = {}, {}, 0
    for i = tail, 1, -1 do
        local c = order[i]
        local h = height[c] or 0
        if h == 0 then deadEnds = deadEnds + 1 end
        local p = prev[c]
        if p >= 0 then
            if (height[p] or 0) < h + 1 then height[p] = h + 1 end
            local list = kids[p]
            if not list then list = {}; kids[p] = list end
            list[#list + 1] = c
        end
    end
    local path, onPath = {}, {}
    local c = goal
    while c ~= -1 do
        table.insert(path, 1, c)
        onPath[c] = true
        c = prev[c]
    end
    local len = #path
    local gx, gy = (cols - 1), (rows - 1)
    local function toGoal(cell) return (gx - cell % cols) + (gy - (cell - cell % cols) / cols) end
    local junctions, misleading, decoys, lateDecoys, quadrants = 0, 0, 0, 0, {}
    for i = 1, len - 1 do
        local cell = path[i]
        local nextCell = path[i + 1]
        quadrants[(cell % cols < cols / 2 and 0 or 1) + ((cell - cell % cols) / cols < rows / 2 and 0 or 2)] = true
        local list = kids[cell]
        if list and #list > 1 then
            junctions = junctions + 1
            local bait = false
            for _, k in ipairs(list) do
                if k ~= nextCell then
                    local depth = (height[k] or 0) + 1
                    if depth >= 4 then
                        decoys = decoys + 1
                        if i > len * 0.6 then lateDecoys = lateDecoys + 1 end
                    end
                    if depth >= 2 and toGoal(k) <= toGoal(nextCell) then bait = true end
                end
            end
            if bait then misleading = misleading + 1 end
        end
    end
    local nq = 0
    for _ in pairs(quadrants) do nq = nq + 1 end
    return {
        path = path, length = len, ratio = len / total, junctions = junctions, misleading = misleading,
        decoys = decoys, lateDecoys = lateDecoys, quadrants = nq, deadEndRatio = deadEnds / total,
        score = 60 * len / total + junctions + 2 * misleading + 0.5 * decoys + lateDecoys + 6 * nq,
    }
end

-- aspect = height / width of the area the maze fills, so the rows fit the screen. tries overrides how many
-- candidate mazes are compared (the best-scoring one is kept; its seed is stored so it can be rebuilt).
function Logic.generate(size_key, aspect, seed, tries)
    local size = Logic.size(size_key)
    local g = {
        size = size.key, cols = size.cols, rows = math.max(3, math.floor(size.cols * aspect + 0.5)),
        seed = seed, aspect = aspect, elapsed = 0,
    }
    local bestSeed, bestScore = seed, -1
    for i = 0, (tries or size.tries) - 1 do
        g.seed = seed + i * 7919
        carve(g)
        local info = Logic.analyse(g)
        if info and info.score > bestScore then bestSeed, bestScore = g.seed, info.score end
    end
    g.seed = bestSeed
    carve(g)
    Logic.clear(g)
    return g
end

-- Pen -----------------------------------------------------------------------------------------------

-- True where the pen centre may be: inside a cell, away from its walls, or in the strip of an open
-- passage. The corners next to a wall end are blocked, so the pen cannot cut across a wall's tip.
local function free(g, x, y)
    local cols, rows = g.cols, g.rows
    if x < 0 or y < 0 or x > cols or y > rows then return false end
    local cx, cy = math.floor(x), math.floor(y)
    if cx >= cols then cx = cols - 1 end
    if cy >= rows then cy = rows - 1 end
    local fx, fy = x - cx, y - cy
    local left, right = fx < MARGIN, fx > 1 - MARGIN
    local top, bottom = fy < MARGIN, fy > 1 - MARGIN
    if (left or right) and (top or bottom) then return false end
    if left and not hOpen(g, cx, cy) then return false end
    if right and not hOpen(g, cx + 1, cy) then return false end
    if top and not vOpen(g, cx, cy) then return false end
    if bottom and not vOpen(g, cx, cy + 1) then return false end
    return true
end
Logic.free = free

-- Moves along one axis (dx or dy is 0) as far as the walls allow.
local function slide(g, x, y, dx, dy)
    if free(g, x + dx, y + dy) then return x + dx, y + dy end
    local lo, hi = 0, 1
    for _ = 1, 8 do
        local mid = (lo + hi) / 2
        if free(g, x + dx * mid, y + dy * mid) then lo = mid else hi = mid end
    end
    return x + dx * lo, y + dy * lo
end

-- Trail ---------------------------------------------------------------------------------------------
-- g.p: flat x, y of g.n stored points; the pen (g.hx, g.hy) is the end of the line after them.

local function project(ax, ay, bx, by, x, y)
    local vx, vy = bx - ax, by - ay
    local len2 = vx * vx + vy * vy
    local t = 0
    if len2 > 1e-12 then
        t = ((x - ax) * vx + (y - ay) * vy) / len2
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local qx, qy = ax + vx * t, ay + vy * t
    return qx, qy, (x - qx) * (x - qx) + (y - qy) * (y - qy)
end

-- Drops the trail after point s (and its stretch up to qx, qy) and puts the pen on qx, qy. Records the
-- erased area for the screen in g.r.
local function cut(g, s, qx, qy)
    local r, p = g.r, g.p
    -- A chord between two stored points can clip a wall corner; the stored point itself is always free.
    if not free(g, qx, qy) then qx, qy = p[2 * s - 1], p[2 * s] end
    local x1, y1, x2, y2 = qx, qy, qx, qy
    if g.hx < x1 then x1 = g.hx elseif g.hx > x2 then x2 = g.hx end
    if g.hy < y1 then y1 = g.hy elseif g.hy > y2 then y2 = g.hy end
    for i = s + 1, g.n do
        local x, y = p[2 * i - 1], p[2 * i]
        if x < x1 then x1 = x elseif x > x2 then x2 = x end
        if y < y1 then y1 = y elseif y > y2 then y2 = y end
    end
    if r.erased then
        if r.ex1 < x1 then x1 = r.ex1 end
        if r.ey1 < y1 then y1 = r.ey1 end
        if r.ex2 > x2 then x2 = r.ex2 end
        if r.ey2 > y2 then y2 = r.ey2 end
    end
    r.erased = true
    r.ex1, r.ey1, r.ex2, r.ey2 = x1, y1, x2, y2
    if s < r.from then r.from = s end
    g.n = s
    g.hx, g.hy = qx, qy
end

-- The pen back on an older stretch of its own trail means the player is retracing: the trail is cut back
-- to that spot. "Older" is measured along the trail from its end: close to the line (TIGHT_R) once the pen
-- is TIGHT_T back, anywhere within REACH once it is WIDE_T back. Corners of the pen's own line stay clear of
-- both; walls keep different corridors at least 0.4 apart.
local function retract(g)
    local p, c, n, x, y = g.p, g.c, g.n, g.hx, g.hy
    local cn = c[n]
    local reach2, tight2 = REACH * REACH, TIGHT_R * TIGHT_R
    for i = n - 1, 1, -1 do
        if cn - c[i] >= TIGHT_T then
            local ax, ay, bx, by = p[2 * i - 1], p[2 * i], p[2 * i + 1], p[2 * i + 2]
            local near = x > (ax < bx and ax or bx) - REACH and x < (ax > bx and ax or bx) + REACH
                and y > (ay < by and ay or by) - REACH and y < (ay > by and ay or by) + REACH
            if near then
                local qx, qy, d2 = project(ax, ay, bx, by, x, y)
                if d2 <= reach2 then
                    local ex, ey = qx - ax, qy - ay
                    local t = cn - c[i] - math.sqrt(ex * ex + ey * ey)
                    if (t >= WIDE_T) or (t >= TIGHT_T and d2 <= tight2) then
                        cut(g, i, qx, qy)
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- A finger lands at (fx, fy). Near an older stretch of the trail it rewinds the trail to there ("rewind");
-- anywhere else it drives the pen like a joystick ("head"): the pen moves as the finger moves. grab and reach are in cells.
function Logic.begin(g, fx, fy, grab, reach)
    local r = g.r
    r.erased, r.from = false, g.n
    local dx, dy = fx - g.hx, fy - g.hy
    if dx * dx + dy * dy <= grab * grab then
        g.ox, g.oy = g.hx - fx, g.hy - fy
        return "head"
    end
    local p = g.p
    local best, bi, bqx, bqy = reach * reach, nil, 0, 0
    for i = 1, g.n - 1 do
        local qx, qy, d2 = project(p[2 * i - 1], p[2 * i], p[2 * i + 1], p[2 * i + 2], fx, fy)
        if d2 <= best then best, bi, bqx, bqy = d2, i, qx, qy end
    end
    if not bi then
        g.ox, g.oy = g.hx - fx, g.hy - fy -- joystick: the finger anywhere pushes the pen by how far it moves
        return "head"
    end
    cut(g, bi, bqx, bqy)
    g.ox, g.oy = g.hx - fx, g.hy - fy
    return "rewind"
end

-- The finger is at (fx, fy): the pen walks toward it, each axis stopped on its own by walls (so it
-- slides along them), and the trail grows or rewinds. Sets g.done in the goal cell.
function Logic.follow(g, fx, fy)
    local r = g.r
    r.erased, r.from = false, g.n
    local p = g.p
    for _ = 1, 600 do
        local x, y = g.hx, g.hy
        local dx, dy = fx + g.ox - x, fy + g.oy - y
        local d = math.max(math.abs(dx), math.abs(dy))
        if d < 1e-3 then break end
        local k = d > STEP and STEP / d or 1
        local nx, ny = slide(g, x, y, dx * k, 0)
        nx, ny = slide(g, nx, ny, 0, dy * k)
        if math.abs(nx - x) + math.abs(ny - y) < 1e-4 then break end
        g.hx, g.hy = nx, ny
        local n = g.n
        local ex, ey = nx - p[2 * n - 1], ny - p[2 * n]
        if ex * ex + ey * ey >= SPACING * SPACING then
            n = n + 1
            g.n = n
            p[2 * n - 1], p[2 * n] = nx, ny
            g.c[n] = g.c[n - 1] + math.sqrt(ex * ex + ey * ey)
        end
        retract(g)
    end
    if math.floor(g.hx) == g.cols - 1 and math.floor(g.hy) == g.rows - 1 then g.done = true end
    return g.done
end

-- Saving --------------------------------------------------------------------------------------------

function Logic.pack(g)
    local p = {}
    for i = 1, 2 * g.n do p[i] = math.floor(g.p[i] * 1000 + 0.5) / 1000 end
    return {
        size = g.size, cols = g.cols, rows = g.rows, seed = g.seed, aspect = g.aspect,
        v = 2, p = p, n = g.n, hx = g.hx, hy = g.hy, elapsed = g.elapsed, done = g.done,
    }
end

local function isNumber(v) return type(v) == "number" and v == v and v > -1e9 and v < 1e9 end

-- A game from a saved table, or nil when the table is not a usable save.
function Logic.restore(s)
    if type(s) ~= "table" or type(s.p) ~= "table" or s.v ~= 2 then return nil end
    for _, key in ipairs({ "cols", "rows", "seed", "aspect", "n", "hx", "hy", "elapsed" }) do
        if not isNumber(s[key]) then return nil end
    end
    if s.cols < 2 or s.rows < 2 or s.cols > 200 or s.rows > 400 or s.n < 1 or #s.p < 2 * s.n then return nil end
    local g = {
        size = s.size, cols = s.cols, rows = s.rows, seed = s.seed, aspect = s.aspect,
        p = {}, n = s.n, hx = s.hx, hy = s.hy, elapsed = s.elapsed, done = s.done == true,
        ox = 0, oy = 0, r = newResult(),
    }
    for i = 1, 2 * s.n do
        if not isNumber(s.p[i]) then return nil end
        g.p[i] = s.p[i]
    end
    g.c = { 0 }
    for i = 2, s.n do
        local ex, ey = g.p[2 * i - 1] - g.p[2 * i - 3], g.p[2 * i] - g.p[2 * i - 2]
        g.c[i] = g.c[i - 1] + math.sqrt(ex * ex + ey * ey)
    end
    carve(g)
    if not free(g, g.hx, g.hy) then
        g.hx, g.hy = math.floor(g.hx) + 0.5, math.floor(g.hy) + 0.5
    end
    return g
end

-- Cells reachable from the start, as the number of passages walked; used by tests and the solver.
function Logic.solve(g)
    local cols, rows = g.cols, g.rows
    local prev = { [0] = -1 }
    local queue, head, tail = { 0 }, 1, 1
    while head <= tail do
        local cur = queue[head]
        head = head + 1
        local cx = cur % cols
        local cy = (cur - cx) / cols
        local function visit(nxt)
            if prev[nxt] == nil then
                prev[nxt] = cur
                tail = tail + 1
                queue[tail] = nxt
            end
        end
        if cx > 0 and hOpen(g, cx, cy) then visit(cur - 1) end
        if cx < cols - 1 and hOpen(g, cx + 1, cy) then visit(cur + 1) end
        if cy > 0 and vOpen(g, cx, cy) then visit(cur - cols) end
        if cy < rows - 1 and vOpen(g, cx, cy + 1) then visit(cur + cols) end
    end
    local goal = cols * rows - 1
    if prev[goal] == nil then return nil, tail end
    local path = {}
    local c = goal
    while c ~= -1 do
        table.insert(path, 1, c)
        c = prev[c]
    end
    return path, tail
end

return Logic
