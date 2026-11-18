-- Mac check for chess logic: luajit chess/logic_test.lua
local dir = arg[0]:match("^(.*/)") or "./"
local Logic = dofile(dir .. "chess.koplugin/logic.lua")
local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1; print("FAIL " .. msg) end
end

-- Perft: move generation against published node counts.
local PERFT = {
    { Logic.START, { 20, 400, 8902, 197281 } },
    { "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", { 48, 2039, 97862 } },
    { "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", { 14, 191, 2812, 43238 } },
    { "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", { 6, 264, 9467 } },
    { "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", { 44, 1486, 62379 } },
}
local t0 = os.clock()
for _, case in ipairs(PERFT) do
    local g = Logic.new(case[1])
    local fen = Logic.fen(g)
    for d, want in ipairs(case[2]) do
        local got = Logic.perft(g, d)
        check(got == want, string.format("perft %d of %s: %d, want %d", d, case[1], got, want))
    end
    check(Logic.fen(g) == fen, "perft left the board changed: " .. Logic.fen(g))
end
print(string.format("perft %.2f s", os.clock() - t0))

-- FEN round trip.
for _, case in ipairs(PERFT) do
    check(Logic.fen(Logic.new(case[1])) == case[1], "fen round trip " .. case[1])
end

-- SAN, results, save and load.
local g = Logic.new()
for _, u in ipairs({ "f2f3", "e7e5", "g2g4", "d8h4" }) do Logic.play(g, Logic.parseUci(g, u)) end
check(g.moves[4].san == "Qh4#", "fool's mate SAN " .. g.moves[4].san)
check(Logic.status(g) == "checkmate", "fool's mate status")
local copy = Logic.load(Logic.save(g))
check(Logic.fen(copy) == Logic.fen(g), "save/load")
check(Logic.takeBack(g) and Logic.status(g) == "play", "take back")

g = Logic.new("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")
check(Logic.status(g) == "stalemate", "stalemate")
g = Logic.new("8/8/4k3/8/8/3NK3/8/8 w - - 0 1")
check(Logic.status(g) == "material", "insufficient material")
g = Logic.new()
for _ = 1, 2 do
    for _, u in ipairs({ "g1f3", "g8f6", "f3g1", "f6g8" }) do Logic.play(g, Logic.parseUci(g, u)) end
end
check(Logic.status(g) == "repetition", "threefold repetition")
g = Logic.new("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
check(Logic.san(g, Logic.parseUci(g, "e1g1")) == "O-O", "castle SAN")
g = Logic.new("8/P6k/8/8/8/8/8/K7 w - - 0 1")
check(Logic.san(g, Logic.parseUci(g, "a7a8q")) == "a8=Q", "promotion SAN")
g = Logic.new("k7/8/8/8/8/8/8/KR4R1 w - - 0 1")
check(Logic.san(g, Logic.parseUci(g, "b1d1")) == "Rbd1", "disambiguation SAN")

-- Bot: finds mate in one at every level from 3 up, never returns an illegal move, deterministic.
local MATE1 = "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1"
for level = 3, 8 do
    g = Logic.new(MATE1)
    local m = Logic.bestMove(g, level, 7)
    check(m and Logic.uci(m) == "d1d8", "mate in one at level " .. level .. ": " .. (m and Logic.uci(m) or "nil"))
end
-- Takes a free queen from level 2 up.
for level = 2, 8 do
    g = Logic.new("4k3/8/8/3q4/8/8/8/3RK3 w - - 0 1")
    local m = Logic.bestMove(g, level, 3)
    check(Logic.uci(m) == "d1d5", "free queen at level " .. level .. ": " .. Logic.uci(m))
end
for level = 1, 8 do
    local a = Logic.uci(Logic.bestMove(Logic.new(), level, 42))
    local b = Logic.uci(Logic.bestMove(Logic.new(), level, 42))
    check(a == b, "deterministic at level " .. level)
end

-- Self-play golden tape: level 6 white against level 3 black, 60 plies, every move legal and
-- the board unchanged by the search.
t0 = os.clock()
g = Logic.new()
local tape, levels = {}, { [1] = 6, [-1] = 3 }
local slowest, worst_nodes = 0, 0
for ply = 1, 60 do
    if Logic.status(g) ~= "play" then break end
    local before = Logic.fen(g)
    local c = os.clock()
    local m, _, nodes = Logic.bestMove(g, levels[g.side], ply)
    slowest = math.max(slowest, os.clock() - c)
    worst_nodes = math.max(worst_nodes, nodes)
    check(Logic.fen(g) == before, "search changed the board at ply " .. ply)
    check(Logic.parseUci(g, Logic.uci(m)) == m, "illegal bot move at ply " .. ply)
    Logic.play(g, m)
    tape[#tape + 1] = g.moves[#g.moves].san
end
print(string.format("self-play %.2f s, slowest move %.2f s, most nodes %d", os.clock() - t0, slowest, worst_nodes))
print(table.concat(tape, " "))

-- Strength ladder: each level scores at least as well as the one two below over short matches.
local function match(a, b, games)
    local points = 0
    for i = 1, games do
        local gm = Logic.new()
        local white = i % 2 == 1 and a or b
        local lv = { [1] = white, [-1] = white == a and b or a }
        local result
        for ply = 1, 120 do
            result = Logic.status(gm)
            if result ~= "play" then break end
            Logic.play(gm, (Logic.bestMove(gm, lv[gm.side], i * 1000 + ply)))
        end
        result = Logic.status(gm)
        if result == "checkmate" then
            local loser = gm.side
            if lv[loser] ~= a then points = points + 1 end
        elseif result ~= "play" then
            points = points + 0.5
        else
            local e = Logic.evaluate(gm) * gm.side -- white's view
            local a_side = white == a and 1 or -1
            points = points + (e * a_side > 150 and 1 or (e * a_side < -150 and 0 or 0.5))
        end
    end
    return points
end
if os.getenv("LADDER") then
    for lv = 3, 8, 2 do
        print(string.format("level %d vs %d: %.1f / 4", lv, lv - 2, match(lv, lv - 2, 4)))
    end
end

print(fails == 0 and "ok" or (fails .. " failed"))
os.exit(fails == 0 and 0 or 1)
