--[[
Chess rules and a small bot, with no KOReader dependency (tested on the Mac with luajit).
Board: 10x12 mailbox, a1 = 21, h1 = 28, a8 = 91, h8 = 98; off-board squares hold OFF.
Pieces: P N B R Q K = 1..6, white positive, black negative. Side to move: 1 white, -1 black.
Move: integer from | to << 7 | promo << 14 | flag << 17 (flags: EP, CASTLE, DOUBLE).
The bot is negamax alpha-beta with quiescence, bounded by a node budget, so it is deterministic
for a given position, level and seed.
]]
local bit = require("bit")
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

local Logic = {}

local OFF = 7
local P, N, B, R, Q, K = 1, 2, 3, 4, 5, 6
local EP, CASTLE, DOUBLE = 1, 2, 4
local WK, WQ, BK, BQ = 1, 2, 4, 8
Logic.P, Logic.N, Logic.B, Logic.R, Logic.Q, Logic.K = P, N, B, R, Q, K

local KNIGHT = { -21, -19, -12, -8, 8, 12, 19, 21 }
local KING = { -11, -10, -9, -1, 1, 9, 10, 11 }
local BISHOP = { -11, -9, 9, 11 }
local ROOK = { -10, -1, 1, 10 }
local SLIDES = { [B] = BISHOP, [R] = ROOK, [Q] = KING }

-- Castling rights a move on this square takes away.
local CASTLE_MASK = {}
for s = 0, 119 do CASTLE_MASK[s] = 15 end
CASTLE_MASK[25] = 15 - WK - WQ
CASTLE_MASK[28] = 15 - WK
CASTLE_MASK[21] = 15 - WQ
CASTLE_MASK[95] = 15 - BK - BQ
CASTLE_MASK[98] = 15 - BK
CASTLE_MASK[91] = 15 - BQ

function Logic.sq(file, rank) return 21 + file + rank * 10 end
function Logic.fileRank(s) return (s - 21) % 10, math.floor((s - 21) / 10) end

local function encode(from, to, promo, flag)
    return bor(from, lshift(to, 7), lshift(promo or 0, 14), lshift(flag or 0, 17))
end
local function mFrom(m) return band(m, 127) end
local function mTo(m) return band(rshift(m, 7), 127) end
local function mPromo(m) return band(rshift(m, 14), 7) end
local function mFlag(m) return rshift(m, 17) end
Logic.from, Logic.to, Logic.promo = mFrom, mTo, mPromo

-- Positions ------------------------------------------------------------------------------------------

local LETTER = { p = P, n = N, b = B, r = R, q = Q, k = K }
local CHARS = { "p", "n", "b", "r", "q", "k" }

Logic.START = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

function Logic.new(fen)
    fen = fen or Logic.START
    local g = { board = {}, kings = {}, undo = {}, ply = 0 }
    for s = 0, 119 do g.board[s] = OFF end
    for rank = 0, 7 do
        for file = 0, 7 do g.board[Logic.sq(file, rank)] = 0 end
    end
    local placement, side, castle, ep, half, full = fen:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s*(%d*)%s*(%d*)")
    assert(placement, "bad FEN: " .. tostring(fen))
    local rank, file = 7, 0
    for ch in placement:gmatch(".") do
        if ch == "/" then
            rank, file = rank - 1, 0
        elseif ch:match("%d") then
            file = file + tonumber(ch)
        else
            local p = LETTER[ch:lower()]
            assert(p, "bad FEN piece: " .. ch)
            local s = Logic.sq(file, rank)
            g.board[s] = ch:match("%u") and p or -p
            if p == K then g.kings[ch:match("%u") and 1 or -1] = s end
            file = file + 1
        end
    end
    g.side = side == "b" and -1 or 1
    g.castle = 0
    if castle:find("K") then g.castle = g.castle + WK end
    if castle:find("Q") then g.castle = g.castle + WQ end
    if castle:find("k") then g.castle = g.castle + BK end
    if castle:find("q") then g.castle = g.castle + BQ end
    g.ep = 0
    if ep ~= "-" then g.ep = Logic.sq(ep:byte(1) - 97, ep:byte(2) - 49) end
    g.half = tonumber(half) or 0
    g.full = tonumber(full) or 1
    g.keys = { Logic.key(g) }
    g.moves = {}
    g.start = fen
    return g
end

function Logic.squareName(s)
    local f, r = Logic.fileRank(s)
    return string.char(97 + f) .. (r + 1)
end

function Logic.fen(g)
    local rows = {}
    for rank = 7, 0, -1 do
        local row, empty = {}, 0
        for file = 0, 7 do
            local p = g.board[Logic.sq(file, rank)]
            if p == 0 then
                empty = empty + 1
            else
                if empty > 0 then row[#row + 1] = empty; empty = 0 end
                local c = CHARS[math.abs(p)]
                row[#row + 1] = p > 0 and c:upper() or c
            end
        end
        if empty > 0 then row[#row + 1] = empty end
        rows[#rows + 1] = table.concat(row)
    end
    local c = ""
    if band(g.castle, WK) ~= 0 then c = c .. "K" end
    if band(g.castle, WQ) ~= 0 then c = c .. "Q" end
    if band(g.castle, BK) ~= 0 then c = c .. "k" end
    if band(g.castle, BQ) ~= 0 then c = c .. "q" end
    return string.format("%s %s %s %s %d %d", table.concat(rows, "/"), g.side == 1 and "w" or "b",
        c == "" and "-" or c, g.ep == 0 and "-" or Logic.squareName(g.ep), g.half, g.full)
end

-- Repetition key: placement, side, castling, en passant (the first four FEN fields).
function Logic.key(g)
    local f = Logic.fen(g)
    return f:match("^(%S+ %S+ %S+ %S+)")
end

-- Attacks and move generation -------------------------------------------------------------------------

-- Is square s attacked by side `by`?
local function attacked(b, s, by)
    local pawn = by * P
    if by == 1 then
        if b[s - 9] == pawn or b[s - 11] == pawn then return true end
    else
        if b[s + 9] == pawn or b[s + 11] == pawn then return true end
    end
    local knight, king = by * N, by * K
    for i = 1, 8 do
        if b[s + KNIGHT[i]] == knight then return true end
        if b[s + KING[i]] == king then return true end
    end
    local bishop, rook, queen = by * B, by * R, by * Q
    for i = 1, 4 do
        local d = BISHOP[i]
        local t = s + d
        local p = b[t]
        while p == 0 do t = t + d; p = b[t] end
        if p == bishop or p == queen then return true end
        d = ROOK[i]
        t = s + d
        p = b[t]
        while p == 0 do t = t + d; p = b[t] end
        if p == rook or p == queen then return true end
    end
    return false
end
Logic.attacked = function(g, s, by) return attacked(g.board, s, by) end

function Logic.inCheck(g)
    return attacked(g.board, g.kings[g.side], -g.side)
end

local function addPawnMove(list, from, to, flag, last_rank)
    if last_rank then
        list[#list + 1] = encode(from, to, Q, flag)
        list[#list + 1] = encode(from, to, N, flag)
        list[#list + 1] = encode(from, to, R, flag)
        list[#list + 1] = encode(from, to, B, flag)
    else
        list[#list + 1] = encode(from, to, 0, flag)
    end
end

-- Pseudo-legal moves (own king may be left in check). captures_only for quiescence.
local function generate(g, list, captures_only)
    local b, side = g.board, g.side
    for s = 21, 98 do
        local p = b[s] * side
        if p > 0 and p ~= OFF * side then
            if p == P then
                local fwd = 10 * side
                local rank = math.floor((s - 21) / 10)
                local last = (side == 1 and rank == 6) or (side == -1 and rank == 1)
                local t = s + fwd
                if b[t] == 0 and (not captures_only or last) then
                    addPawnMove(list, s, t, 0, last)
                    local home = (side == 1 and rank == 1) or (side == -1 and rank == 6)
                    if home and not captures_only and b[t + fwd] == 0 then
                        list[#list + 1] = encode(s, t + fwd, 0, DOUBLE)
                    end
                end
                for _, d in ipairs({ fwd - 1, fwd + 1 }) do
                    t = s + d
                    local q = b[t]
                    if q ~= OFF and q * side < 0 then
                        addPawnMove(list, s, t, 0, last)
                    elseif t == g.ep and g.ep ~= 0 then
                        list[#list + 1] = encode(s, t, 0, EP)
                    end
                end
            elseif p == N or p == K then
                local dirs = p == N and KNIGHT or KING
                for i = 1, 8 do
                    local t = s + dirs[i]
                    local q = b[t]
                    if q ~= OFF and (q * side < 0 or (q == 0 and not captures_only)) then
                        list[#list + 1] = encode(s, t)
                    end
                end
                if p == K and not captures_only then
                    if side == 1 and s == 25 then
                        if band(g.castle, WK) ~= 0 and b[26] == 0 and b[27] == 0 and b[28] == R
                            and not attacked(b, 25, -1) and not attacked(b, 26, -1) and not attacked(b, 27, -1) then
                            list[#list + 1] = encode(25, 27, 0, CASTLE)
                        end
                        if band(g.castle, WQ) ~= 0 and b[24] == 0 and b[23] == 0 and b[22] == 0 and b[21] == R
                            and not attacked(b, 25, -1) and not attacked(b, 24, -1) and not attacked(b, 23, -1) then
                            list[#list + 1] = encode(25, 23, 0, CASTLE)
                        end
                    elseif side == -1 and s == 95 then
                        if band(g.castle, BK) ~= 0 and b[96] == 0 and b[97] == 0 and b[98] == -R
                            and not attacked(b, 95, 1) and not attacked(b, 96, 1) and not attacked(b, 97, 1) then
                            list[#list + 1] = encode(95, 97, 0, CASTLE)
                        end
                        if band(g.castle, BQ) ~= 0 and b[94] == 0 and b[93] == 0 and b[92] == 0 and b[91] == -R
                            and not attacked(b, 95, 1) and not attacked(b, 94, 1) and not attacked(b, 93, 1) then
                            list[#list + 1] = encode(95, 93, 0, CASTLE)
                        end
                    end
                end
            else
                local dirs = SLIDES[p]
                for i = 1, #dirs do
                    local d = dirs[i]
                    local t = s + d
                    local q = b[t]
                    while q == 0 do
                        if not captures_only then list[#list + 1] = encode(s, t) end
                        t = t + d
                        q = b[t]
                    end
                    if q ~= OFF and q * side < 0 then list[#list + 1] = encode(s, t) end
                end
            end
        end
    end
    return list
end

-- Make / unmake -------------------------------------------------------------------------------------------

local function make(g, m)
    local b, side = g.board, g.side
    local from, to, promo, flag = mFrom(m), mTo(m), mPromo(m), mFlag(m)
    local piece, captured = b[from], b[to]
    local u = g.undo
    local n = #u
    u[n + 1] = m
    u[n + 2] = captured
    u[n + 3] = g.castle
    u[n + 4] = g.ep
    u[n + 5] = g.half
    b[to] = promo ~= 0 and promo * side or piece
    b[from] = 0
    if flag == EP then
        b[to - 10 * side] = 0
    elseif flag == CASTLE then
        if to == from + 2 then
            b[from + 1], b[from + 3] = b[from + 3], 0
        else
            b[from - 1], b[from - 4] = b[from - 4], 0
        end
    end
    if piece == K * side then g.kings[side] = to end
    g.castle = band(g.castle, CASTLE_MASK[from], CASTLE_MASK[to])
    g.ep = flag == DOUBLE and (from + 10 * side) or 0
    g.half = (captured ~= 0 or piece == P * side) and 0 or g.half + 1
    g.side = -side
    g.ply = g.ply + 1
end

local function unmake(g)
    local u = g.undo
    local n = #u
    local m, captured = u[n - 4], u[n - 3]
    g.castle, g.ep, g.half = u[n - 2], u[n - 1], u[n]
    for i = n, n - 4, -1 do u[i] = nil end
    local side = -g.side
    g.side = side
    g.ply = g.ply - 1
    local b = g.board
    local from, to, promo, flag = mFrom(m), mTo(m), mPromo(m), mFlag(m)
    local piece = promo ~= 0 and P * side or b[to]
    b[from] = piece
    b[to] = captured
    if piece == K * side then g.kings[side] = from end
    if flag == EP then
        b[to - 10 * side] = -P * side
    elseif flag == CASTLE then
        if to == from + 2 then
            b[from + 3], b[from + 1] = b[from + 1], 0
        else
            b[from - 4], b[from - 1] = b[from - 1], 0
        end
    end
end
Logic.make, Logic.unmake = make, unmake

function Logic.legalMoves(g)
    local list, legal = generate(g, {}), {}
    local side = g.side
    for i = 1, #list do
        make(g, list[i])
        if not attacked(g.board, g.kings[side], -side) then legal[#legal + 1] = list[i] end
        unmake(g)
    end
    return legal
end

function Logic.perft(g, depth)
    if depth == 0 then return 1 end
    local list, total = generate(g, {}), 0
    local side = g.side
    for i = 1, #list do
        make(g, list[i])
        if not attacked(g.board, g.kings[side], -side) then total = total + Logic.perft(g, depth - 1) end
        unmake(g)
    end
    return total
end

-- Notation --------------------------------------------------------------------------------------------------

function Logic.uci(m)
    local s = Logic.squareName(mFrom(m)) .. Logic.squareName(mTo(m))
    if mPromo(m) ~= 0 then s = s .. CHARS[mPromo(m)] end
    return s
end

function Logic.parseUci(g, s)
    for _, m in ipairs(Logic.legalMoves(g)) do
        if Logic.uci(m) == s then return m end
    end
end

local SAN = { "", "N", "B", "R", "Q", "K" }

function Logic.san(g, m)
    local b = g.board
    local from, to = mFrom(m), mTo(m)
    local kind = math.abs(b[from])
    local s
    if mFlag(m) == CASTLE then
        s = to > from and "O-O" or "O-O-O"
    else
        local capture = b[to] ~= 0 or mFlag(m) == EP
        s = SAN[kind]
        if kind == P then
            if capture then s = Logic.squareName(from):sub(1, 1) end
        else
            local same_file, same_rank, other = false, false, false
            for _, o in ipairs(Logic.legalMoves(g)) do
                local of = mFrom(o)
                if o ~= m and mTo(o) == to and of ~= from and b[of] == b[from] then
                    other = true
                    if (of - 21) % 10 == (from - 21) % 10 then same_file = true end
                    if math.floor((of - 21) / 10) == math.floor((from - 21) / 10) then same_rank = true end
                end
            end
            if other then
                local name = Logic.squareName(from)
                if not same_file then s = s .. name:sub(1, 1)
                elseif not same_rank then s = s .. name:sub(2, 2)
                else s = s .. name end
            end
        end
        if capture then s = s .. "x" end
        s = s .. Logic.squareName(to)
        if mPromo(m) ~= 0 then s = s .. "=" .. SAN[mPromo(m)] end
    end
    make(g, m)
    if Logic.inCheck(g) then
        s = s .. (#Logic.legalMoves(g) == 0 and "#" or "+")
    end
    unmake(g)
    return s
end

-- Game level: moves with history, repetition and results -------------------------------------------------

function Logic.play(g, m)
    local san = Logic.san(g, m)
    make(g, m)
    if g.side == 1 then g.full = g.full + 1 end
    g.moves[#g.moves + 1] = { m = m, san = san }
    g.keys[#g.keys + 1] = Logic.key(g)
end

function Logic.takeBack(g)
    if #g.moves == 0 then return false end
    unmake(g)
    if g.side == -1 then g.full = g.full - 1 end
    g.moves[#g.moves] = nil
    g.keys[#g.keys] = nil
    return true
end

local function insufficient(b)
    local minors, other = 0, 0
    for s = 21, 98 do
        local p = math.abs(b[s])
        if p ~= 0 and p ~= OFF and p ~= K then
            if p == N or p == B then minors = minors + 1 else other = other + 1 end
        end
    end
    return other == 0 and minors <= 1
end

-- "play", "checkmate", "stalemate", "fifty", "repetition" or "material".
function Logic.status(g)
    if #Logic.legalMoves(g) == 0 then
        return Logic.inCheck(g) and "checkmate" or "stalemate"
    end
    if g.half >= 100 then return "fifty" end
    local key, seen = g.keys[#g.keys], 0
    for i = 1, #g.keys do
        if g.keys[i] == key then seen = seen + 1 end
    end
    if seen >= 3 then return "repetition" end
    if insufficient(g.board) then return "material" end
    return "play"
end

-- Replays a saved game: start FEN plus UCI moves.
function Logic.load(save)
    local g = Logic.new(save.start)
    for _, u in ipairs(save.moves or {}) do
        local m = Logic.parseUci(g, u)
        if not m then break end
        Logic.play(g, m)
    end
    return g
end

function Logic.save(g)
    local moves = {}
    for i, mv in ipairs(g.moves) do moves[i] = Logic.uci(mv.m) end
    return { start = g.start, moves = moves }
end

-- Evaluation ------------------------------------------------------------------------------------------------

local VALUE = { 100, 320, 330, 500, 900, 0 }
Logic.VALUE = VALUE

-- Piece-square tables from white's side, rank 8 first (simplified evaluation function).
local PST_ROWS = {
    [P] = {
        0, 0, 0, 0, 0, 0, 0, 0,
        50, 50, 50, 50, 50, 50, 50, 50,
        10, 10, 20, 30, 30, 20, 10, 10,
        5, 5, 10, 25, 25, 10, 5, 5,
        0, 0, 0, 20, 20, 0, 0, 0,
        5, -5, -10, 0, 0, -10, -5, 5,
        5, 10, 10, -20, -20, 10, 10, 5,
        0, 0, 0, 0, 0, 0, 0, 0 },
    [N] = {
        -50, -40, -30, -30, -30, -30, -40, -50,
        -40, -20, 0, 0, 0, 0, -20, -40,
        -30, 0, 10, 15, 15, 10, 0, -30,
        -30, 5, 15, 20, 20, 15, 5, -30,
        -30, 0, 15, 20, 20, 15, 0, -30,
        -30, 5, 10, 15, 15, 10, 5, -30,
        -40, -20, 0, 5, 5, 0, -20, -40,
        -50, -40, -30, -30, -30, -30, -40, -50 },
    [B] = {
        -20, -10, -10, -10, -10, -10, -10, -20,
        -10, 0, 0, 0, 0, 0, 0, -10,
        -10, 0, 5, 10, 10, 5, 0, -10,
        -10, 5, 5, 10, 10, 5, 5, -10,
        -10, 0, 10, 10, 10, 10, 0, -10,
        -10, 10, 10, 10, 10, 10, 10, -10,
        -10, 5, 0, 0, 0, 0, 5, -10,
        -20, -10, -10, -10, -10, -10, -10, -20 },
    [R] = {
        0, 0, 0, 0, 0, 0, 0, 0,
        5, 10, 10, 10, 10, 10, 10, 5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        0, 0, 0, 5, 5, 0, 0, 0 },
    [Q] = {
        -20, -10, -10, -5, -5, -10, -10, -20,
        -10, 0, 0, 0, 0, 0, 0, -10,
        -10, 0, 5, 5, 5, 5, 0, -10,
        -5, 0, 5, 5, 5, 5, 0, -5,
        0, 0, 5, 5, 5, 5, 0, -5,
        -10, 5, 5, 5, 5, 5, 0, -10,
        -10, 0, 5, 0, 0, 0, 0, -10,
        -20, -10, -10, -5, -5, -10, -10, -20 },
    [K] = {
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -20, -30, -30, -40, -40, -30, -30, -20,
        -10, -20, -20, -20, -20, -20, -20, -10,
        20, 20, 0, 0, 0, 0, 20, 20,
        20, 30, 10, 0, 0, 10, 30, 20 },
}
local KING_END = {
    -50, -40, -30, -20, -20, -30, -40, -50,
    -30, -20, -10, 0, 0, -10, -20, -30,
    -30, -10, 20, 30, 30, 20, -10, -30,
    -30, -10, 30, 40, 40, 30, -10, -30,
    -30, -10, 30, 40, 40, 30, -10, -30,
    -30, -10, 20, 30, 30, 20, -10, -30,
    -30, -30, 0, 0, 0, 0, -30, -30,
    -50, -30, -30, -30, -30, -30, -30, -50 }

-- PST[piece][side][square], value included; KEND the king's endgame table.
local PST, KEND = {}, { [1] = {}, [-1] = {} }
for p = 1, 6 do
    PST[p] = { [1] = {}, [-1] = {} }
    for rank = 0, 7 do
        for file = 0, 7 do
            local s = Logic.sq(file, rank)
            local white = (7 - rank) * 8 + file + 1
            local black = rank * 8 + file + 1
            PST[p][1][s] = VALUE[p] + PST_ROWS[p][white]
            PST[p][-1][s] = VALUE[p] + PST_ROWS[p][black]
            if p == K then
                KEND[1][s] = KING_END[white]
                KEND[-1][s] = KING_END[black]
            end
        end
    end
end

-- Score for the side to move, in centipawns.
local function evaluate(g)
    local b = g.board
    local score, queens, minors = 0, 0, 0
    for s = 21, 98 do
        local p = b[s]
        if p ~= 0 and p ~= OFF then
            if p > 0 then
                if p ~= K then score = score + PST[p][1][s] end
                if p == Q then queens = queens + 1 elseif p ~= P and p ~= K then minors = minors + 1 end
            else
                if p ~= -K then score = score - PST[-p][-1][s] end
                if p == -Q then queens = queens + 1 elseif p ~= -P and p ~= -K then minors = minors + 1 end
            end
        end
    end
    local endgame = queens == 0 or (queens <= 2 and minors <= 2)
    local kt = endgame and KEND or PST[K]
    local wk, bk = g.kings[1], g.kings[-1]
    score = score + kt[1][wk] - kt[-1][bk]
    return score * g.side
end
Logic.evaluate = evaluate

-- Search -------------------------------------------------------------------------------------------------------

local MATE = 100000
local INF = 1000000
Logic.MATE = MATE

-- Levels: depth, root noise (centipawns), node budget. Level 1 blunders freely; 8 searches deepest.
Logic.LEVELS = {
    { depth = 1, noise = 400, nodes = 2000 },
    { depth = 1, noise = 150, nodes = 4000 },
    { depth = 2, noise = 80, nodes = 15000 },
    { depth = 2, noise = 30, nodes = 30000 },
    { depth = 3, noise = 15, nodes = 60000 },
    { depth = 4, noise = 0, nodes = 120000 },
    { depth = 5, noise = 0, nodes = 250000 },
    { depth = 6, noise = 0, nodes = 500000 },
}

local function nextRandom(state)
    state.seed = (state.seed * 16807) % 2147483647
    return state.seed / 2147483647
end

-- Orders moves in place: captures by victim value minus attacker, then promotions, then killers.
local function order(g, list, killer)
    local b = g.board
    local keys = {}
    for i = 1, #list do
        local m = list[i]
        local victim = math.abs(b[mTo(m)])
        local k = 0
        if victim ~= 0 then k = 10000 + VALUE[victim] * 10 - VALUE[math.abs(b[mFrom(m)])] / 10
        elseif mFlag(m) == EP then k = 10000 + 990 end
        if mPromo(m) == Q then k = k + 9000 end
        if m == killer then k = k + 5000 end
        keys[m] = k
    end
    table.sort(list, function(x, y)
        if keys[x] ~= keys[y] then return keys[x] > keys[y] end
        return x < y
    end)
end

local Abort = {}

local function quiesce(g, s, alpha, beta, qdepth)
    s.nodes = s.nodes + 1
    if s.nodes > s.budget then error(Abort) end
    local stand = evaluate(g)
    if stand >= beta then return stand end
    if stand > alpha then alpha = stand end
    if qdepth <= 0 then return alpha end
    local list = generate(g, {}, true)
    order(g, list)
    local side = g.side
    for i = 1, #list do
        make(g, list[i])
        if not attacked(g.board, g.kings[side], -side) then
            local v = -quiesce(g, s, -beta, -alpha, qdepth - 1)
            unmake(g)
            if v >= beta then return v end
            if v > alpha then alpha = v end
        else
            unmake(g)
        end
    end
    return alpha
end

local function search(g, s, depth, alpha, beta, ply)
    if depth <= 0 then return quiesce(g, s, alpha, beta, 6) end
    s.nodes = s.nodes + 1
    if s.nodes > s.budget then error(Abort) end
    if g.half >= 100 then return 0 end
    local list = generate(g, {})
    order(g, list, s.killers[ply])
    local side = g.side
    local any = false
    local best = -INF
    for i = 1, #list do
        local m = list[i]
        make(g, m)
        if not attacked(g.board, g.kings[side], -side) then
            any = true
            local v = -search(g, s, depth - 1, -beta, -alpha, ply + 1)
            unmake(g)
            if v > best then best = v end
            if v > alpha then alpha = v end
            if alpha >= beta then
                if g.board[mTo(m)] == 0 then s.killers[ply] = m end
                break
            end
        else
            unmake(g)
        end
    end
    if not any then
        return attacked(g.board, g.kings[side], -side) and -(MATE - ply) or 0
    end
    return best
end

-- Scores every root move at this depth. Exact scores when noise is on (each move gets a full window),
-- otherwise alpha-beta from the best so far.
local function rootScores(g, s, moves, depth, exact)
    local scores = {}
    local alpha = -INF
    local base = #g.undo
    for i = 1, #moves do
        make(g, moves[i])
        local v
        local ok, err = pcall(function()
            if exact then
                v = -search(g, s, depth - 1, -INF, INF, 1)
            else
                v = -search(g, s, depth - 1, -INF, -alpha, 1)
            end
        end)
        -- An abort leaves the search's moves on the board: take them all back.
        while #g.undo > base do unmake(g) end
        if not ok then
            if err == Abort then return nil end
            error(err, 0)
        end
        -- A fail-low only bounds the score from above: keep it strictly below the best so far.
        if not exact and i > 1 and v <= alpha then v = alpha - 1 end
        scores[moves[i]] = v
        if v > alpha then alpha = v end
    end
    return scores
end

-- Picks the bot's move. Returns move, score (centipawns, mover's view) and nodes searched.
function Logic.bestMove(g, level, seed)
    local L = Logic.LEVELS[level] or Logic.LEVELS[#Logic.LEVELS]
    local moves = Logic.legalMoves(g)
    if #moves == 0 then return nil end
    local s = { nodes = 0, budget = L.nodes, killers = {}, seed = seed or 1 }
    order(g, moves)
    local exact = L.noise > 0
    local scores
    for depth = 1, L.depth do
        -- Depth one always finishes, so there is always a legal answer.
        s.budget = depth == 1 and math.huge or L.nodes
        local found = rootScores(g, s, moves, depth, exact)
        if not found then break end
        scores = found
        table.sort(moves, function(x, y)
            if scores[x] ~= scores[y] then return scores[x] > scores[y] end
            return x < y
        end)
        if scores[moves[1]] >= MATE - 100 then break end
    end
    local best, best_v = moves[1], -INF
    for i = 1, #moves do
        local m = moves[i]
        local v = scores[m] or -INF
        if exact then v = v + (nextRandom(s) * 2 - 1) * L.noise end
        if v > best_v then best, best_v = m, v end
    end
    return best, scores[best], s.nodes
end

return Logic
