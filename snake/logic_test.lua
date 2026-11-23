-- Mac-side checks for the snake rules: `luajit snake/logic_test.lua`.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "snake.koplugin/?.lua;" .. package.path
local Logic = require("logic")
local U, R, D, L = Logic.UP, Logic.RIGHT, Logic.DOWN, Logic.LEFT

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

-- Board sizes: the Aura One (17 x 22 cells), the Kindle (13 x 16), and a cramped one.
local SIZES = { { 17, 22 }, { 13, 16 }, { 11, 14 } }

-- Every cell of the body, food and walls agrees with the ring and occupancy map; length = start + eaten.
local function invariants(g, tag)
    local n = 0
    for k = g.tail, g.head do
        local i = g.body[k]
        n = n + 1
        if g.occ[i] ~= k then check(false, tag .. ": occ out of step at " .. i) return end
        if g.walls[i] then check(false, tag .. ": snake in a wall") return end
    end
    local occ = 0
    for _ in pairs(g.occ) do occ = occ + 1 end
    check(occ == n, tag .. ": stray occupancy")
    check(n == Logic.START_LENGTH + g.eaten, tag .. ": length " .. n .. " ~= 3 + " .. g.eaten)
    if g.food then
        check(not g.occ[g.food], tag .. ": food on the snake")
        check(not g.walls[g.food], tag .. ": food in a wall")
    else
        check(g.won, tag .. ": no food but not won")
    end
end

local function snapshot(g)
    local cells = {}
    for k = g.tail, g.head do cells[#cells + 1] = g.body[k] end
    return string.format("len=%d eaten=%d steps=%d over=%s food=%s dir=%d body=%s",
        Logic.length(g), g.eaten, g.steps, tostring(g.over), tostring(g.food), g.dir, table.concat(cells, ","))
end

-- Golden tape: seed + inputs (tick -> direction) give this exact game. A change here means saved games no longer
-- replay the same; update only on purpose.
local TAPE = { [2] = U, [5] = R, [6] = D, [9] = L, [10] = U, [14] = R, [20] = D, [21] = L, [26] = U, [30] = R }
local GOLDEN = "len=3 eaten=0 steps=40 over=false food=332 dir=2 body=53,54,55"
local function playTape(seed, wrap)
    local g = Logic.new{ cols = 17, rows = 22, seed = seed, wrap = wrap }
    for t = 1, 40 do
        if TAPE[t] then Logic.turn(g, TAPE[t]) end
        Logic.step(g)
        invariants(g, "tape")
    end
    return g
end
local got = snapshot(playTape(7, true))
check(got == GOLDEN, "golden tape changed: " .. got)
check(snapshot(playTape(7, true)) == got, "same seed and tape, different game")

-- A greedy driver: heads for the food along the axis with more distance, avoiding a step into a wall or itself.
local function safe(g, d)
    local n = Logic.neighbour(g, Logic.headCell(g), d)
    return n and not g.walls[n] and (not g.occ[n] or n == Logic.tailCell(g))
end
local function drive(g)
    local hx, hy = Logic.xy(g, Logic.headCell(g))
    local fx, fy = Logic.xy(g, g.food)
    local want = {}
    if fx > hx then want[#want + 1] = R elseif fx < hx then want[#want + 1] = L end
    if fy > hy then want[#want + 1] = D elseif fy < hy then want[#want + 1] = U end
    for d = 1, 4 do want[#want + 1] = d end
    for _, d in ipairs(want) do
        if d ~= Logic.opposite(g.dir) and safe(g, d) then
            Logic.turn(g, d)
            return
        end
    end
end

-- Reachability: every open cell connects to the start, with and without wrapping.
local function reachable(g)
    local seen, todo, n = { [Logic.headCell(g)] = true }, { Logic.headCell(g) }, 1
    while #todo > 0 do
        local i = table.remove(todo)
        for d = 1, 4 do
            local j = Logic.neighbour(g, i, d)
            if j and not g.walls[j] and not seen[j] then
                seen[j], n = true, n + 1
                todo[#todo + 1] = j
            end
        end
    end
    return n == g.cols * g.rows - g.wall_count
end

-- Driven golden: the driver's turns are a tape too; this one eats, so it pins food placement per seed and level.
local DRIVEN = "len=13 eaten=10 steps=118 over=true food=22 dir=1 body=112,95,78,61,62,63,80,97,114,131,130,113,96"
local dg = Logic.new{ cols = 17, rows = 22, seed = 5, wrap = true, level = 4 }
for _ = 1, 400 do
    drive(dg)
    Logic.step(dg)
    if dg.over then break end
end
check(snapshot(dg) == DRIVEN, "driven golden changed: " .. snapshot(dg))

local games, eaten_total = 0, 0
for level, def in ipairs(Logic.LEVELS) do
    for _, size in ipairs(SIZES) do
        for _, wrap in ipairs{ false, true } do
            local tag = string.format("%s %dx%d %s", def.name, size[1], size[2], wrap and "wrap" or "walls")
            local g = Logic.new{ cols = size[1], rows = size[2], seed = level, wrap = wrap, level = level }
            check(reachable(g), tag .. ": open cells not all reachable")
            -- A start is safe: the body and START_AHEAD cells ahead are free of walls.
            local probe = Logic.headCell(g)
            for _ = 1, Logic.START_AHEAD do
                probe = Logic.neighbour(g, probe, g.dir)
                check(probe and not g.walls[probe], tag .. ": start runs into a wall")
            end
            for k = 1, Logic.START_AHEAD do check(Logic.step(g) and not g.over, tag .. ": crashed on step " .. k) end
            for seed = 1, 20 do
                g = Logic.new{ cols = size[1], rows = size[2], seed = seed, wrap = wrap, level = level }
                invariants(g, tag)
                for _ = 1, 3000 do
                    drive(g)
                    Logic.step(g)
                    invariants(g, tag)
                    if g.over then break end
                end
                games, eaten_total = games + 1, eaten_total + g.eaten
            end
        end
    end
end
check(eaten_total > games * 5, "driver barely ate: food placement suspicious (" .. eaten_total .. " in " .. games .. ")")

-- Turns: a reversal into itself and a repeat are ignored, the queue holds two, then refuses.
local g = Logic.new{ cols = 17, rows = 22, seed = 1 }
check(not Logic.turn(g, L), "reversal was queued")
check(not Logic.turn(g, R), "repeat was queued")
check(Logic.turn(g, U) and Logic.turn(g, L), "two turns not queued")
check(not Logic.turn(g, D), "third turn was queued")
check(Logic.nextDir(g) == U, "next direction is not the first queued")
Logic.step(g)
check(g.dir == U and #g.queue == 1, "queue did not advance one turn per step")
-- U then a quick D (reversal relative to the queued U) must not be accepted.
g = Logic.new{ cols = 17, rows = 22, seed = 1 }
Logic.turn(g, U)
check(not Logic.turn(g, D), "reversal of a queued turn was accepted")

-- Walls kill, wrap passes through.
g = Logic.new{ cols = 9, rows = 9, seed = 1 }
for _ = 1, 20 do if not g.over then Logic.step(g) end end
check(g.over and not g.won, "walls mode survived the right edge")
g = Logic.new{ cols = 9, rows = 9, seed = 1, wrap = true }
local before = Logic.headCell(g)
for _ = 1, 9 do Logic.step(g) end
check(not g.over and Logic.headCell(g) == before or g.eaten > 0, "wrap did not come round to the same cell")

-- Chasing the tail is safe: a 2x2 loop of a length-4 snake keeps going.
g = Logic.deserialize{ cols = 9, rows = 9, seed = 1, rng = 5, body = { 11, 12, 21, 20 }, dir = L, food = 81 }
for _, d in ipairs{ U, R, D, L, U, R, D, L } do
    Logic.turn(g, d)
    Logic.step(g)
end
check(not g.over, "chasing the tail crashed")

-- Save round-trip: a resumed game plays on exactly like the original.
local a = Logic.new{ cols = 12, rows = 15, seed = 3, wrap = true, level = 4 }
for _ = 1, 30 do drive(a) Logic.step(a) end
local b = Logic.deserialize(Logic.serialize(a))
for _ = 1, 200 do
    drive(a) Logic.step(a)
    drive(b) Logic.step(b)
end
check(snapshot(a) == snapshot(b), "save round-trip diverged")

-- Speed rises with food but never past 60 % of the level's base.
check(Logic.interval(3, 10) < Logic.interval(3, 0), "speed did not rise with food")
check(math.abs(Logic.interval(3, 1000) - 0.6 * Logic.interval(3, 0)) < 1e-9, "speed floor missing")

print(string.format("%s (%d driven games, %d food eaten)", fails == 0 and "PASS" or "FAIL", games, eaten_total))
os.exit(fails == 0 and 0 or 1)
