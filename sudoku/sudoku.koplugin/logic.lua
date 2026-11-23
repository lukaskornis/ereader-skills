--[[
Sudoku rules with no KOReader dependency, so the Mac can test them with luajit.

A game is a plain table:
  diff, seed, elapsed, done, checks, reveals
  given     81 numbers, 0 = empty; the puzzle
  solution  81 numbers
  entry     81 numbers, 0 = empty; the player's digits (always 0 on a given)
  notes     81 bitmasks, bit d-1 = pencil note d
  undo      list of records; a record is flat { i, entry, notes, i, entry, notes, ... } of the cells before a move
Cells are indexed (r - 1) * 9 + c. Store it with serialize (one string), read it back with deserialize.
]]
local bit = require("bit")
local band, bor, bnot, lshift = bit.band, bit.bor, bit.bnot, bit.lshift

local Logic = {}

-- Clue targets and techniques: a clue goes only while the puzzle stays unique and solvable with `tier`
-- (1 singles, 2 adds locked candidates and naked pairs, 3 anything); `needs` asks that the tier below
-- can't solve it. Up to `attempts` fresh grids are carved; the first that meets both the clue target
-- and `needs` wins, else the fewest-clue one that meets `needs`.
Logic.DIFFS = {
    { key = "easy", name = "Easy", clues = 38, tier = 1, needs = 1, attempts = 30 },
    { key = "medium", name = "Medium", clues = 28, tier = 2, needs = 2, attempts = 100 },
    { key = "hard", name = "Hard", clues = 24, tier = 3, needs = 3, attempts = 60 },
}

function Logic.diff(key)
    for _, d in ipairs(Logic.DIFFS) do
        if d.key == key then return d end
    end
    return Logic.DIFFS[1]
end

function Logic.rng(seed)
    local s = seed % 2147483646 + 1
    return function(n)
        s = s * 16807 % 2147483647
        return s % n + 1
    end
end

-- Geometry ---------------------------------------------------------------------------------------------

local ROW, COL, BOX = {}, {}, {}
local UNITS, PEERS = {}, {}
for i = 1, 81 do
    local r, c = math.floor((i - 1) / 9) + 1, (i - 1) % 9 + 1
    ROW[i], COL[i] = r, c
    BOX[i] = math.floor((r - 1) / 3) * 3 + math.floor((c - 1) / 3) + 1
end
for u = 1, 27 do UNITS[u] = {} end
for i = 1, 81 do
    table.insert(UNITS[ROW[i]], i)
    table.insert(UNITS[9 + COL[i]], i)
    table.insert(UNITS[18 + BOX[i]], i)
end
for i = 1, 81 do
    local p = {}
    for j = 1, 81 do
        if j ~= i and (ROW[j] == ROW[i] or COL[j] == COL[i] or BOX[j] == BOX[i]) then p[#p + 1] = j end
    end
    PEERS[i] = p
end
Logic.ROW, Logic.COL, Logic.BOX, Logic.UNITS, Logic.PEERS = ROW, COL, BOX, UNITS, PEERS

local ALL = 511
local POP, LOWEST = {}, {}
for m = 0, 511 do
    local n, low = 0, 0
    for d = 9, 1, -1 do
        if band(m, lshift(1, d - 1)) ~= 0 then n = n + 1 low = d end
    end
    POP[m], LOWEST[m] = n, low
end
local function digitBit(d) return lshift(1, d - 1) end
Logic.bit = digitBit

-- Solving ----------------------------------------------------------------------------------------------

-- The solver keeps a stack of candidate masks (one 81-cell frame per depth) at module level, so the hot
-- loop makes no tables or closures. Each node propagates naked and hidden singles before branching on
-- the cell with the fewest candidates.
local S_MASK, S_DONE = {}, {}
local s_count, s_limit, s_out = 0, 0, nil
local used_row, used_col, used_box = {}, {}, {}

local function propagate(base)
    while true do
        local changed = false
        for i = 1, 81 do
            local m = S_MASK[base + i]
            if S_DONE[base + i] == 0 and POP[m] == 1 then
                S_DONE[base + i] = 1
                changed = true
                local keep = bnot(m)
                local peers = PEERS[i]
                for k = 1, 20 do
                    local at = base + peers[k]
                    local x = S_MASK[at]
                    if band(x, m) ~= 0 then
                        x = band(x, keep)
                        if x == 0 then return false end
                        S_MASK[at] = x
                    end
                end
            end
        end
        if not changed then
            for u = 1, 27 do
                local unit = UNITS[u]
                local once, twice = 0, 0
                for k = 1, 9 do
                    local m = S_MASK[base + unit[k]]
                    twice = bor(twice, band(once, m))
                    once = bor(once, m)
                end
                if once ~= ALL then return false end
                local single = band(once, bnot(twice))
                if single ~= 0 then
                    for k = 1, 9 do
                        local at = base + unit[k]
                        local m = S_MASK[at]
                        if S_DONE[at] == 0 and POP[m] > 1 and band(m, single) ~= 0 then
                            local h = band(m, single)
                            if POP[h] > 1 then return false end
                            S_MASK[at] = h
                            changed = true
                        end
                    end
                end
            end
            if not changed then return true end
        end
    end
end

local function search(depth)
    local base = depth * 81
    if not propagate(base) then return false end
    local best, best_n = 0, 10
    for i = 1, 81 do
        if S_DONE[base + i] == 0 then
            local n = POP[S_MASK[base + i]]
            if n < best_n then
                best, best_n = i, n
                if n == 2 then break end
            end
        end
    end
    if best == 0 then
        s_count = s_count + 1
        if s_count == 1 and s_out then
            for i = 1, 81 do s_out[i] = LOWEST[S_MASK[base + i]] end
        end
        return s_count >= s_limit
    end
    local next_base = base + 81
    local free = S_MASK[base + best]
    while free ~= 0 do
        local m = digitBit(LOWEST[free])
        free = band(free, bnot(m))
        for i = 1, 81 do
            S_MASK[next_base + i], S_DONE[next_base + i] = S_MASK[base + i], S_DONE[base + i]
        end
        S_MASK[next_base + best] = m
        if search(depth + 1) then return true end
    end
    return false
end

-- Counts solutions of grid (81 numbers, 0 empty) up to limit; fills `out` with the first one found.
-- With ban_cell, solutions that put ban_digit there don't count.
function Logic.countSolutions(grid, limit, out, ban_cell, ban_digit)
    for k = 1, 9 do used_row[k], used_col[k], used_box[k] = 0, 0, 0 end
    for i = 1, 81 do
        local d = grid[i]
        if d ~= 0 then
            local m = digitBit(d)
            if band(bor(used_row[ROW[i]], used_col[COL[i]], used_box[BOX[i]]), m) ~= 0 then return 0 end
            used_row[ROW[i]], used_col[COL[i]], used_box[BOX[i]] = bor(used_row[ROW[i]], m), bor(used_col[COL[i]], m), bor(used_box[BOX[i]], m)
        end
    end
    -- Givens start done, with their peers' candidates already narrowed, so propagation starts at the empties.
    for i = 1, 81 do
        local d = grid[i]
        if d ~= 0 then
            S_MASK[i], S_DONE[i] = digitBit(d), 1
        else
            S_MASK[i], S_DONE[i] = band(ALL, bnot(bor(used_row[ROW[i]], used_col[COL[i]], used_box[BOX[i]]))), 0
        end
    end
    if ban_cell then S_MASK[ban_cell] = band(S_MASK[ban_cell], bnot(digitBit(ban_digit))) end
    s_count, s_limit, s_out = 0, limit, out
    search(0)
    s_out = nil
    return s_count
end

-- Whether grid, a puzzle whose only solution was `solution` before cells i and j were cleared, still has
-- just that one. Hunting for a different solution is cheaper than counting to two: dead ends die fast.
local function stillUnique(grid, solution, i, j)
    if Logic.countSolutions(grid, 1, nil, i, solution[i]) > 0 then return false end
    if i == j then return true end
    grid[i] = solution[i]
    local other = Logic.countSolutions(grid, 1, nil, j, solution[j])
    grid[i] = 0
    return other == 0
end

-- Candidate masks for a grid: what each empty cell can still take from its peers.
local function candidates(grid)
    for k = 1, 9 do used_row[k], used_col[k], used_box[k] = 0, 0, 0 end
    for i = 1, 81 do
        local d = grid[i]
        if d ~= 0 then
            local m = digitBit(d)
            used_row[ROW[i]], used_col[COL[i]], used_box[BOX[i]] = bor(used_row[ROW[i]], m), bor(used_col[COL[i]], m), bor(used_box[BOX[i]], m)
        end
    end
    local cand = {}
    for i = 1, 81 do
        if grid[i] ~= 0 then
            cand[i] = 0
        else
            cand[i] = band(ALL, bnot(bor(used_row[ROW[i]], used_col[COL[i]], used_box[BOX[i]])))
        end
    end
    return cand
end

local function placeLogical(grid, cand, i, d)
    grid[i], cand[i] = d, 0
    local m = bnot(digitBit(d))
    for _, j in ipairs(PEERS[i]) do cand[j] = band(cand[j], m) end
end

-- Whether cell j belongs to unit u.
local function inUnit(j, u)
    if u <= 9 then return ROW[j] == u end
    if u <= 18 then return COL[j] == u - 9 end
    return BOX[j] == u - 18
end

local function eliminate(cand, unit, keep_out, m)
    local changed = false
    for _, j in ipairs(UNITS[unit]) do
        if not inUnit(j, keep_out) and band(cand[j], m) ~= 0 then
            cand[j] = band(cand[j], bnot(m))
            changed = true
        end
    end
    return changed
end

-- Locked candidates: a digit confined to one line inside a box (or to one box inside a line) leaves
-- the rest of that line (or box).
local function lockedCandidates(cand)
    local changed = false
    for u = 1, 27 do
        for d = 1, 9 do
            local m = digitBit(d)
            local n, row, col, box, same_row, same_col, same_box = 0, 0, 0, 0, true, true, true
            for _, i in ipairs(UNITS[u]) do
                if band(cand[i], m) ~= 0 then
                    n = n + 1
                    if n == 1 then
                        row, col, box = ROW[i], COL[i], BOX[i]
                    else
                        same_row, same_col, same_box = same_row and ROW[i] == row, same_col and COL[i] == col, same_box and BOX[i] == box
                    end
                end
            end
            if n >= 2 then
                if u > 18 then
                    if same_row and eliminate(cand, row, u, m) then changed = true end
                    if same_col and eliminate(cand, 9 + col, u, m) then changed = true end
                elseif same_box and eliminate(cand, 18 + box, u, m) then
                    changed = true
                end
            end
        end
    end
    return changed
end

-- Naked pairs: two cells of a unit sharing the same two candidates remove them from the rest of it.
local function nakedPairs(grid, cand)
    local changed = false
    for u = 1, 27 do
        local unit = UNITS[u]
        for a = 1, 9 do
            local i = unit[a]
            if grid[i] == 0 and POP[cand[i]] == 2 then
                for b = a + 1, 9 do
                    local j = unit[b]
                    if grid[j] == 0 and cand[j] == cand[i] then
                        local m = bnot(cand[i])
                        for _, k in ipairs(unit) do
                            if k ~= i and k ~= j and grid[k] == 0 and band(cand[k], cand[i]) ~= 0 then
                                cand[k] = band(cand[k], m)
                                changed = true
                            end
                        end
                    end
                end
            end
        end
    end
    return changed
end

-- Solves by human techniques up to `tier` (1 singles, 2 adds locked candidates and naked pairs).
-- Returns whether the grid was solved; never guesses.
function Logic.solvesWith(given, tier)
    local grid = {}
    for i = 1, 81 do grid[i] = given[i] end
    local cand = candidates(grid)
    while true do
        local progress = false
        for i = 1, 81 do
            if grid[i] == 0 then
                if cand[i] == 0 then return false end
                if POP[cand[i]] == 1 then
                    placeLogical(grid, cand, i, LOWEST[cand[i]])
                    progress = true
                end
            end
        end
        -- Hidden singles: a digit with one place left in a unit.
        for u = 1, 27 do
            local unit = UNITS[u]
            local once, twice = 0, 0
            for k = 1, 9 do
                local m = cand[unit[k]]
                twice = bor(twice, band(once, m))
                once = bor(once, m)
            end
            local single = band(once, bnot(twice))
            if single ~= 0 then
                for k = 1, 9 do
                    local i = unit[k]
                    local m = band(cand[i], single)
                    if m ~= 0 then
                        if POP[m] > 1 then return false end
                        placeLogical(grid, cand, i, LOWEST[m])
                        progress = true
                    end
                end
            end
        end
        if not progress and tier >= 2 then
            progress = lockedCandidates(cand) or nakedPairs(grid, cand)
        end
        if not progress then break end
    end
    for i = 1, 81 do
        if grid[i] == 0 then return false end
    end
    return true
end

-- Generation -------------------------------------------------------------------------------------------

local function shuffled(n, rnd)
    local t = {}
    for i = 1, n do t[i] = i end
    for i = n, 2, -1 do
        local j = rnd(i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end

-- A full random solution: the three diagonal boxes are independent, the solver fills the rest.
local function fullGrid(rnd)
    local grid = {}
    for i = 1, 81 do grid[i] = 0 end
    for b = 0, 2 do
        local digits = shuffled(9, rnd)
        local k = 0
        for _, i in ipairs(UNITS[18 + b * 4 + 1]) do
            k = k + 1
            grid[i] = digits[k]
        end
    end
    -- The solver fills the rest in a fixed order; relabelling the digits spreads that fill too.
    local out = {}
    Logic.countSolutions(grid, 1, out)
    local relabel = shuffled(9, rnd)
    for i = 1, 81 do out[i] = relabel[out[i]] end
    return out
end

-- Whether the techniques below the difficulty's `needs` fail on grid, so it isn't too easy.
local function hardEnough(grid, diff)
    return diff.needs < 2 or not Logic.solvesWith(grid, diff.needs - 1)
end

-- Removes clue pairs (180° symmetric) in random order while the puzzle stays unique and, below tier 3,
-- solvable by that tier's techniques; stops at the target clue count once the puzzle is hard enough
-- (past the target, so a Medium that singles still crack loses a few more). Returns grid, clues, hard.
local function carve(solution, diff, rnd)
    local grid = {}
    for i = 1, 81 do grid[i] = solution[i] end
    local clues = 81
    for _, i in ipairs(shuffled(81, rnd)) do
        local j = 82 - i
        if grid[i] ~= 0 then
            local a, b = grid[i], grid[j]
            grid[i], grid[j] = 0, 0
            -- Solving by technique never guesses, so it also proves the solution unique.
            local ok
            if diff.tier >= 3 then ok = stillUnique(grid, solution, i, j) else ok = Logic.solvesWith(grid, diff.tier) end
            if ok then
                clues = clues - (i == j and 1 or 2)
                if clues <= diff.clues and hardEnough(grid, diff) then return grid, clues, true end
            else
                grid[i], grid[j] = a, b
            end
        end
    end
    return grid, clues, hardEnough(grid, diff)
end

-- Returns given, solution (81 numbers each) for a difficulty key and seed. One greedy carve stops at a
-- minimal puzzle whose size depends on the removal order (Hard lands near 27), so fresh grids are carved
-- within the attempt budget and the best kept.
function Logic.generate(diff_key, seed)
    local diff = Logic.diff(diff_key)
    local rnd = Logic.rng(seed)
    local best_given, best_solution, best_clues, best_hard
    for _ = 1, diff.attempts do
        local solution = fullGrid(rnd)
        local given, clues, hard = carve(solution, diff, rnd)
        local better = not best_given or (hard and not best_hard) or (hard == best_hard and clues < best_clues)
        if better then
            best_given, best_solution, best_clues, best_hard = given, solution, clues, hard
        end
        if hard and clues <= diff.clues then break end
    end
    return best_given, best_solution
end

function Logic.new(diff_key, seed)
    local diff = Logic.diff(diff_key)
    local given, solution = Logic.generate(diff.key, seed)
    local entry, notes = {}, {}
    for i = 1, 81 do entry[i], notes[i] = 0, 0 end
    return {
        diff = diff.key, seed = seed, given = given, solution = solution, entry = entry, notes = notes,
        undo = {}, elapsed = 0, done = false, checks = 0, reveals = 0,
    }
end

function Logic.puzzleString(g)
    local t = {}
    for i = 1, 81 do t[i] = g.given[i] == 0 and "." or tostring(g.given[i]) end
    return table.concat(t)
end

-- Board ------------------------------------------------------------------------------------------------

function Logic.value(g, i)
    local v = g.given[i]
    if v ~= 0 then return v end
    return g.entry[i]
end

function Logic.isGiven(g, i) return g.given[i] ~= 0 end

function Logic.hasNote(g, i, d) return band(g.notes[i], digitBit(d)) ~= 0 end

-- A move records each cell it touches once, before the first change.
local function begin() return { seen = {} } end
local function remember(g, rec, i)
    if rec.seen[i] then return end
    rec.seen[i] = true
    rec[#rec + 1] = i
    rec[#rec + 1] = g.entry[i]
    rec[#rec + 1] = g.notes[i]
end
local function commit(g, rec)
    if #rec == 0 then return {} end
    rec.seen = nil
    g.undo[#g.undo + 1] = rec
    local changed = {}
    for k = 1, #rec, 3 do changed[#changed + 1] = rec[k] end
    return changed
end

function Logic.conflict(g, i)
    local v = Logic.value(g, i)
    if v == 0 then return false end
    for _, j in ipairs(PEERS[i]) do
        if Logic.value(g, j) == v then return true end
    end
    return false
end

function Logic.conflicts(g)
    local set = {}
    for i = 1, 81 do
        if Logic.conflict(g, i) then set[i] = true end
    end
    return set
end

function Logic.complete(g)
    for i = 1, 81 do
        if Logic.value(g, i) == 0 or Logic.conflict(g, i) then return false end
    end
    return true
end

local function settle(g)
    if not g.done and Logic.complete(g) then g.done = true end
end

-- Puts d in cell i and takes d off its peers' notes. Returns the changed cells.
function Logic.place(g, i, d)
    if g.done or Logic.isGiven(g, i) or g.entry[i] == d then return {} end
    local rec = begin()
    remember(g, rec, i)
    g.entry[i], g.notes[i] = d, 0
    local m = digitBit(d)
    for _, j in ipairs(PEERS[i]) do
        if band(g.notes[j], m) ~= 0 then
            remember(g, rec, j)
            g.notes[j] = band(g.notes[j], bnot(m))
        end
    end
    local changed = commit(g, rec)
    settle(g)
    return changed
end

function Logic.toggleNote(g, i, d)
    if g.done or Logic.isGiven(g, i) or g.entry[i] ~= 0 then return {} end
    local rec = begin()
    remember(g, rec, i)
    g.notes[i] = bit.bxor(g.notes[i], digitBit(d))
    return commit(g, rec)
end

function Logic.erase(g, i)
    if g.done or Logic.isGiven(g, i) or (g.entry[i] == 0 and g.notes[i] == 0) then return {} end
    local rec = begin()
    remember(g, rec, i)
    g.entry[i], g.notes[i] = 0, 0
    return commit(g, rec)
end

-- Every digit the peers still allow, as notes in empty cell i, or in every empty cell when i is nil
-- (one undo step).
function Logic.autoNotes(g, i)
    if g.done then return {} end
    local rec = begin()
    for c = i or 1, i or 81 do
        if Logic.value(g, c) == 0 then
            local m = ALL
            for _, j in ipairs(PEERS[c]) do
                local v = Logic.value(g, j)
                if v ~= 0 then m = band(m, bnot(digitBit(v))) end
            end
            if m ~= g.notes[c] then
                remember(g, rec, c)
                g.notes[c] = m
            end
        end
    end
    return commit(g, rec)
end

-- Fills cell i with its solution digit, counted as a reveal.
function Logic.reveal(g, i)
    if g.done or Logic.isGiven(g, i) or g.entry[i] == g.solution[i] then return {} end
    g.reveals = g.reveals + 1
    return Logic.place(g, i, g.solution[i])
end

-- Entries that differ from the solution.
function Logic.wrong(g)
    local set, any = {}, false
    for i = 1, 81 do
        if g.entry[i] ~= 0 and g.entry[i] ~= g.solution[i] then set[i], any = true, true end
    end
    return set, any
end

function Logic.undo(g)
    local rec = table.remove(g.undo)
    if not rec then return {} end
    local changed = {}
    for k = #rec - 2, 1, -3 do
        local i = rec[k]
        g.entry[i], g.notes[i] = rec[k + 1], rec[k + 2]
        changed[#changed + 1] = i
    end
    g.done = false
    settle(g)
    return changed
end

-- How many of digit d are on the board.
function Logic.placed(g, d)
    local n = 0
    for i = 1, 81 do
        if Logic.value(g, i) == d then n = n + 1 end
    end
    return n
end

-- Persistence ------------------------------------------------------------------------------------------

local UNDO_KEEP = 300

local function digits(t)
    local s = {}
    for i = 1, 81 do s[i] = tostring(t[i]) end
    return table.concat(s)
end

local function readDigits(s)
    if type(s) ~= "string" or not s:match("^%d+$") or #s ~= 81 then return nil end
    local t = {}
    for i = 1, 81 do t[i] = s:byte(i) - 48 end
    return t
end

-- One string: header fields, then grids as digit strings, notes as three hex digits a cell, undo records.
function Logic.serialize(g)
    local notes = {}
    for i = 1, 81 do notes[i] = string.format("%03x", g.notes[i]) end
    local undo = {}
    for k = math.max(1, #g.undo - UNDO_KEEP + 1), #g.undo do
        undo[#undo + 1] = table.concat(g.undo[k], ".")
    end
    return table.concat({
        "s1", g.diff, tostring(g.seed), tostring(math.floor(g.elapsed or 0)), g.done and "1" or "0",
        tostring(g.checks or 0), tostring(g.reveals or 0),
        digits(g.given), digits(g.solution), digits(g.entry), table.concat(notes), table.concat(undo, ";"),
    }, "|")
end

-- Returns the game or nil when the string isn't a valid save.
function Logic.deserialize(s)
    if type(s) ~= "string" then return nil end
    local f = {}
    for part in (s .. "|"):gmatch("([^|]*)|") do f[#f + 1] = part end
    if f[1] ~= "s1" or #f ~= 12 then return nil end
    local given, solution, entry = readDigits(f[8]), readDigits(f[9]), readDigits(f[10])
    if not (given and solution and entry) or #f[11] ~= 243 then return nil end
    local notes = {}
    for i = 1, 81 do
        notes[i] = tonumber(f[11]:sub(3 * i - 2, 3 * i), 16)
        if not notes[i] then return nil end
    end
    local undo = {}
    for rec in f[12]:gmatch("[^;]+") do
        local r = {}
        for n in rec:gmatch("[^.]+") do r[#r + 1] = tonumber(n) end
        if #r % 3 ~= 0 then return nil end
        undo[#undo + 1] = r
    end
    return {
        diff = Logic.diff(f[2]).key, seed = tonumber(f[3]) or 0, elapsed = tonumber(f[4]) or 0, done = f[5] == "1",
        checks = tonumber(f[6]) or 0, reveals = tonumber(f[7]) or 0,
        given = given, solution = solution, entry = entry, notes = notes, undo = undo,
    }
end

return Logic
