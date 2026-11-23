-- Mac-side checks for the sudoku rules: `luajit sudoku/logic_test.lua`.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "sudoku.koplugin/?.lua;" .. package.path
local Logic = require("logic")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

-- Golden tape: a fixed seed per difficulty yields this exact puzzle. A change here means saved seeds
-- and shared puzzles no longer match; update only on purpose.
local GOLDEN = {
    easy = "45.9.........8....9.8.17.45.46..879..9512483..817..45.53.26.1.7....7.........1.23",
    medium = "14.....9..893..........71..8..15...6..4.7.5..3...62..7..85..........167..3.....59",
    hard = ".6.....4.4.9..67..7...1.28..2...4......163......5...6..76.2...4..26..9.5.5.....3.",
}
for key, want in pairs(GOLDEN) do
    check(Logic.puzzleString(Logic.new(key, 1)) == want, key .. " seed 1 puzzle changed: " .. Logic.puzzleString(Logic.new(key, 1)))
end

local function isFullValid(t)
    for _, unit in ipairs(Logic.UNITS) do
        local seen = 0
        for _, i in ipairs(unit) do
            if t[i] < 1 or t[i] > 9 then return false end
            seen = bit.bor(seen, Logic.bit(t[i]))
        end
        if seen ~= 511 then return false end
    end
    return true
end

-- Invariants over many seeds: a valid solution, givens agree with it, exactly one solution, and the
-- difficulty's technique set solves it while the one below doesn't.
for _, diff in ipairs(Logic.DIFFS) do
    local t0, worst, clues, seeds = os.clock(), 0, 0, 25
    for seed = 1, seeds do
        local s0 = os.clock()
        local g = Logic.new(diff.key, seed)
        worst = math.max(worst, os.clock() - s0)
        local tag = diff.key .. " seed " .. seed
        check(isFullValid(g.solution), tag .. " solution is not a valid grid")
        for i = 1, 81 do
            if g.given[i] ~= 0 then
                clues = clues + 1
                check(g.given[i] == g.solution[i], tag .. " given differs from solution at " .. i)
            end
        end
        local out = {}
        check(Logic.countSolutions(g.given, 2, out) == 1, tag .. " not unique")
        for i = 1, 81 do check(out[i] == g.solution[i], tag .. " solver disagrees at " .. i) end
        if diff.tier < 3 then check(Logic.solvesWith(g.given, diff.tier), tag .. " needs more than its tier") end
        if diff.needs > 1 then check(not Logic.solvesWith(g.given, diff.needs - 1), tag .. " solved by the tier below") end
    end
    print(string.format("%-6s %4.1f clues  %5.1f ms/puzzle  worst %5.1f ms", diff.key, clues / seeds,
        (os.clock() - t0) * 1000 / seeds, worst * 1000))
end

-- Determinism.
local a, b = Logic.new("hard", 77), Logic.new("hard", 77)
check(Logic.serialize(a) == Logic.serialize(b), "seed 77 differs between runs")

-- Play: placing a digit clears that note from its peers; undo restores the exact state.
local g = Logic.new("medium", 5)
local empty = {}
for i = 1, 81 do if g.given[i] == 0 then empty[#empty + 1] = i end end
local i1 = empty[1]
local before = Logic.serialize(g)
local peer
for _, j in ipairs(Logic.PEERS[i1]) do
    if g.given[j] == 0 then peer = j break end
end
local d = g.solution[i1]
Logic.toggleNote(g, peer, d)
Logic.toggleNote(g, peer, d == 9 and 1 or d + 1)
check(Logic.hasNote(g, peer, d), "note not set")
local mid = Logic.serialize(g)
Logic.place(g, i1, d)
check(not Logic.hasNote(g, peer, d) and Logic.hasNote(g, peer, d == 9 and 1 or d + 1), "peer note not cleaned exactly")
Logic.autoNotes(g, empty[#empty])
Logic.erase(g, empty[#empty])
Logic.undo(g) Logic.undo(g)
Logic.undo(g)
check(Logic.serialize(g) == mid, "undo of place did not restore notes and entry")
Logic.undo(g) Logic.undo(g)
check(Logic.serialize(g) == before, "undo to start differs")
check(#Logic.undo(g) == 0, "undo past the start changed something")
check(#Logic.place(g, (function() for i = 1, 81 do if g.given[i] ~= 0 then return i end end end)(), 1) == 0, "a given was overwritten")

-- Conflicts: a duplicate in a row, column or box marks both cells; removing it clears them.
local wrongDigit
for _, j in ipairs(Logic.PEERS[i1]) do
    if g.given[j] ~= 0 then wrongDigit = g.given[j] peer = j break end
end
Logic.place(g, i1, wrongDigit)
check(Logic.conflict(g, i1) and Logic.conflict(g, peer), "conflict with a peer given not detected")
local set = Logic.conflicts(g)
local n = 0
for _ in pairs(set) do n = n + 1 end
check(n == 2, "conflict set has " .. n .. " cells, want 2")
check(select(2, Logic.wrong(g)), "wrong entry not reported by check")
Logic.erase(g, i1)
check(next(Logic.conflicts(g)) == nil, "conflict stayed after erase")

-- Complete detection: filling the solution wins; undo un-wins; reveals count.
for _, i in ipairs(empty) do Logic.place(g, i, g.solution[i]) end
check(g.done and Logic.complete(g), "full correct board not done")
Logic.undo(g)
check(not g.done, "undo kept the board done")
Logic.reveal(g, empty[#empty])
check(g.done and g.reveals == 1, "reveal did not finish the board")

-- Serialize round-trip, and bad saves are refused.
local h = Logic.new("easy", 9)
Logic.place(h, (function() for i = 1, 81 do if h.given[i] == 0 then return i end end end)(), 3)
Logic.toggleNote(h, 81, 4)
h.elapsed = 125
local s = Logic.serialize(h)
local back = Logic.deserialize(s)
check(back and Logic.serialize(back) == s, "serialize round-trip")
Logic.undo(back)
Logic.undo(h)
check(Logic.serialize(back) == Logic.serialize(h), "undo after a round-trip differs")
check(Logic.deserialize("s1|easy|1") == nil and Logic.deserialize(s:gsub("^s1", "s0")) == nil, "bad save accepted")

print(fails == 0 and "PASS" or (fails .. " failures"))
os.exit(fails == 0 and 0 or 1)
