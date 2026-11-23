-- Snake rules with no KOReader dependency: a seeded, deterministic board that steps one cell per tick.
-- Cells are indices (y - 1) * cols + x. The snake is a ring of cells from tail to head kept as a sparse array
-- (body[tail..head]); occ maps a cell to its index in that ring, so a step touches only its own cells.
-- Mac check: `luajit snake/logic_test.lua`.
local Logic = {}

Logic.UP, Logic.RIGHT, Logic.DOWN, Logic.LEFT = 1, 2, 3, 4
Logic.DX = { 0, 1, 0, -1 }
Logic.DY = { -1, 0, 1, 0 }
Logic.START_LENGTH = 3
-- Turns typed ahead of the snake; more would steer moves the player can't see coming.
Logic.QUEUE = 2
-- Free cells the start needs straight ahead of the head, so the first ticks can't crash.
Logic.START_AHEAD = 3

-- Levels: inner walls as straight lines between points given as fractions of the board (0 = first cell,
-- 1 = last), so every screen size gets the same layout. A line with equal ends is one pillar cell.
Logic.LEVELS = {
    { name = "Open", lines = {} },
    { name = "Box", lines = {
        { 0.2, 0.2, 0.4, 0.2 }, { 0.6, 0.2, 0.8, 0.2 }, { 0.2, 0.8, 0.4, 0.8 }, { 0.6, 0.8, 0.8, 0.8 },
        { 0.2, 0.2, 0.2, 0.4 }, { 0.2, 0.6, 0.2, 0.8 }, { 0.8, 0.2, 0.8, 0.4 }, { 0.8, 0.6, 0.8, 0.8 } } },
    { name = "Cross", lines = {
        { 0.5, 0.15, 0.5, 0.4 }, { 0.5, 0.6, 0.5, 0.85 }, { 0.15, 0.5, 0.4, 0.5 }, { 0.6, 0.5, 0.85, 0.5 } } },
    { name = "Pillars", lines = (function()
        local t = {}
        for _, fy in ipairs{ 0.2, 0.4, 0.6, 0.8 } do
            for _, fx in ipairs{ 0.2, 0.4, 0.6, 0.8 } do t[#t + 1] = { fx, fy, fx, fy } end
        end
        return t
    end)() },
    { name = "Rooms", lines = {
        { 0.5, 0, 0.5, 0.2 }, { 0.5, 0.35, 0.5, 0.65 }, { 0.5, 0.8, 0.5, 1 },
        { 0, 0.5, 0.2, 0.5 }, { 0.35, 0.5, 0.65, 0.5 }, { 0.8, 0.5, 1, 0.5 } } },
    { name = "Corridors", lines = {
        { 0, 0.25, 0.7, 0.25 }, { 0.3, 0.5, 1, 0.5 }, { 0, 0.75, 0.7, 0.75 } } },
    { name = "Spiral", lines = {
        { 0.1, 0.1, 0.9, 0.1 }, { 0.9, 0.1, 0.9, 0.9 }, { 0.9, 0.9, 0.1, 0.9 }, { 0.1, 0.9, 0.1, 0.3 },
        { 0.1, 0.3, 0.7, 0.3 }, { 0.7, 0.3, 0.7, 0.7 }, { 0.7, 0.7, 0.3, 0.7 }, { 0.3, 0.7, 0.3, 0.5 } } },
}

local function opposite(d) return (d + 1) % 4 + 1 end
Logic.opposite = opposite

-- Park-Miller minimal standard generator: exact in doubles, so a saved state resumes the same sequence.
local function nextRandom(g)
    g.rng = g.rng * 48271 % 2147483647
    return g.rng
end

function Logic.cell(g, x, y) return (y - 1) * g.cols + x end
function Logic.xy(g, i) return (i - 1) % g.cols + 1, math.floor((i - 1) / g.cols) + 1 end

function Logic.length(g) return g.head - g.tail + 1 end
function Logic.headCell(g) return g.body[g.head] end
function Logic.tailCell(g) return g.body[g.tail] end

-- The cell one step from i in direction d; nil past a wall.
function Logic.neighbour(g, i, d)
    local x, y = Logic.xy(g, i)
    x, y = x + Logic.DX[d], y + Logic.DY[d]
    if x < 1 or y < 1 or x > g.cols or y > g.rows then
        if not g.wrap then return nil end
        x, y = (x - 1) % g.cols + 1, (y - 1) % g.rows + 1
    end
    return Logic.cell(g, x, y)
end

-- Direction from cell a to its neighbour b, across the board's edge when wrapping.
function Logic.dirTo(g, a, b)
    for d = 1, 4 do
        if Logic.neighbour(g, a, d) == b then return d end
    end
end

-- The direction the snake will take on its next step.
function Logic.nextDir(g) return g.queue[1] or g.dir end

-- The level's wall cells as a set.
function Logic.walls(level, cols, rows)
    local set = {}
    local def = Logic.LEVELS[level] or Logic.LEVELS[1]
    local function at(f, n) return 1 + math.floor(f * (n - 1) + 0.5) end
    for _, l in ipairs(def.lines) do
        local x1, y1, x2, y2 = at(l[1], cols), at(l[2], rows), at(l[3], cols), at(l[4], rows)
        for y = math.min(y1, y2), math.max(y1, y2) do
            for x = math.min(x1, x2), math.max(x1, x2) do set[(y - 1) * cols + x] = true end
        end
    end
    return set
end

local function countKeys(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- The start nearest the board's centre whose row has room for the body and START_AHEAD free cells ahead.
local function findStart(g)
    local run = Logic.START_LENGTH + Logic.START_AHEAD
    local cy, cx = math.floor((g.rows + 1) / 2), math.floor((g.cols - run) / 2) + 1
    local best, best_d
    for y = 1, g.rows do
        for x = 1, g.cols - run + 1 do
            local ok = true
            for k = 0, run - 1 do
                if g.walls[Logic.cell(g, x + k, y)] then ok = false break end
            end
            local d = math.abs(y - cy) * g.cols + math.abs(x - cx)
            if ok and (not best_d or d < best_d) then best, best_d = { x, y }, d end
        end
    end
    assert(best, "level has no room for the snake")
    return best[1], best[2]
end

local function placeFood(g)
    local free = g.cols * g.rows - g.wall_count - Logic.length(g)
    if free <= 0 then
        g.food = nil
        return nil
    end
    local pick = nextRandom(g) % free
    for i = 1, g.cols * g.rows do
        if not g.occ[i] and not g.walls[i] then
            if pick == 0 then
                g.food = i
                return i
            end
            pick = pick - 1
        end
    end
end

-- opts: cols, rows, seed, wrap, level. The snake starts near the centre, START_LENGTH long, heading right.
function Logic.new(opts)
    assert(opts.cols >= 8 and opts.rows >= 5, "board too small")
    local g = {
        cols = opts.cols, rows = opts.rows, wrap = opts.wrap and true or false,
        level = Logic.LEVELS[opts.level] and opts.level or 1,
        seed = opts.seed or 1,
        rng = (opts.seed or 1) % 2147483646 + 1,
        body = {}, occ = {}, queue = {},
        dir = Logic.RIGHT, eaten = 0, steps = 0, over = false, won = false,
    }
    g.walls = Logic.walls(g.level, g.cols, g.rows)
    g.wall_count = countKeys(g.walls)
    local x0, y = findStart(g)
    x0 = x0 - 1
    g.tail, g.head = 1, Logic.START_LENGTH
    for n = 1, Logic.START_LENGTH do
        local i = Logic.cell(g, x0 + n, y)
        g.body[n], g.occ[i] = i, n
    end
    placeFood(g)
    return g
end

-- Queues a turn; a repeat of the direction it already takes, a reversal into itself or a full queue is ignored.
-- Returns true when the turn was queued.
function Logic.turn(g, d)
    if g.over or #g.queue >= Logic.QUEUE then return false end
    local last = g.queue[#g.queue] or g.dir
    if d == last or d == opposite(last) then return false end
    g.queue[#g.queue + 1] = d
    return true
end

-- One tick. Returns the cells that changed: head (new), neck (the old head, now body), vacated (the old tail cell,
-- unless the snake grew), tail (the new tail cell, whose link changed), food (a new food cell after eating).
-- On a crash nothing moves: over is set and head is the cell it hit (nil at a wall).
function Logic.step(g)
    if g.over then return nil end
    if g.queue[1] then
        g.dir = table.remove(g.queue, 1)
    end
    local neck = g.body[g.head]
    local next = Logic.neighbour(g, neck, g.dir)
    local eats = next ~= nil and next == g.food
    local tail = g.body[g.tail]
    -- The tail moves out of its cell this tick unless the snake grows, so chasing it is safe.
    local blocked = next == nil or g.walls[next] or (g.occ[next] and not (next == tail and not eats))
    if blocked then
        g.over = true
        return { over = true, hit = next, neck = neck }
    end
    local change = { neck = neck, head = next }
    if not eats then
        g.occ[tail] = nil
        g.body[g.tail] = nil
        g.tail = g.tail + 1
        if tail ~= next then change.vacated = tail end
    else
        g.eaten = g.eaten + 1
        change.ate = true
    end
    g.head = g.head + 1
    g.body[g.head], g.occ[next] = next, g.head
    change.tail = g.body[g.tail]
    g.steps = g.steps + 1
    if eats then
        change.food = placeFood(g)
        if not change.food then
            g.over, g.won = true, true
            change.over = true
        end
    end
    return change
end

-- The cells before and after i along the snake (towards the tail, towards the head); nil at the ends.
function Logic.links(g, i)
    local n = g.occ[i]
    if not n then return nil, nil end
    return g.body[n - 1], g.body[n + 1]
end

-- Seconds per tick at each speed level (1 to 5) before any food.
Logic.SPEEDS = { 0.5, 0.4, 0.32, 0.25, 0.2 }

-- Seconds per tick: the speed's base, a little faster per food eaten, never under 60 % of it.
function Logic.interval(speed, eaten)
    local base = Logic.SPEEDS[speed] or Logic.SPEEDS[3]
    return base * math.max(0.6, 0.985 ^ eaten)
end

-- A plain table for settings; the ring is saved dense, tail first.
function Logic.serialize(g)
    local body = {}
    for n = g.tail, g.head do body[#body + 1] = g.body[n] end
    return {
        cols = g.cols, rows = g.rows, wrap = g.wrap, level = g.level, seed = g.seed, rng = g.rng, body = body,
        queue = { unpack(g.queue) }, dir = g.dir, food = g.food, eaten = g.eaten, steps = g.steps,
        over = g.over, won = g.won,
    }
end

function Logic.deserialize(t)
    if type(t) ~= "table" or type(t.body) ~= "table" or #t.body < 1 or not t.cols then return nil end
    local g = {
        cols = t.cols, rows = t.rows, wrap = t.wrap and true or false, seed = t.seed, rng = t.rng,
        level = Logic.LEVELS[t.level] and t.level or 1,
        body = {}, occ = {}, queue = { unpack(t.queue or {}) }, dir = t.dir, food = t.food,
        eaten = t.eaten or 0, steps = t.steps or 0, over = t.over or false, won = t.won or false,
        tail = 1, head = #t.body,
    }
    g.walls = Logic.walls(g.level, g.cols, g.rows)
    g.wall_count = countKeys(g.walls)
    for n, i in ipairs(t.body) do g.body[n], g.occ[i] = i, n end
    return g
end

return Logic
