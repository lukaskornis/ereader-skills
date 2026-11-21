--[[
Chess: one full-screen widget that paints itself with Blitbuffer. Two modes, "home" (continue, bot
levels, colour, two players) and "game" (board, captures, moves, a tool strip, a panel when it ends).
Everything is pure black and white: dark squares are a light dither, so DU shows the board exactly and
a tap's highlight refreshes only the board, fast. The bot (logic.lua) thinks after the player's move
has been painted. The game is saved in G_reader_settings after every move and on close.
]]
local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local Logic = dofile(DIR .. "logic.lua")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local SAVE_KEY = "chess_game"
local WON_KEY = "chess_won"
local GLYPH = {
    [1] = { "♙", "♘", "♗", "♖", "♕", "♔" },
    [-1] = { "♟", "♞", "♝", "♜", "♛", "♚" },
}
local PROMOS = { Logic.Q, Logic.R, Logic.B, Logic.N }
local START_COUNT = { 8, 2, 2, 2, 1, 1 }

local SCALE = Screen:scaleBySize(1000) / 1000
local faces = {}
local function face(px, kind)
    px = math.floor(px)
    local file = kind == "piece" and "FreeSerif.ttf" or kind == "bold" and "NotoSans-Bold.ttf"
        or kind == "serif" and "NotoSerif-Bold.ttf" or "NotoSans-Regular.ttf"
    local key = file .. px
    if not faces[key] then faces[key] = Font:getFace(file, px / SCALE) end
    return faces[key]
end

local function textWidth(s, px, kind)
    return RenderText:sizeUtf8Text(0, Screen:getWidth() * 2, face(px, kind), s, true, false).x
end

-- Text with its capitals centred on cy.
local function text(bb, s, x, cy, px, kind, color)
    RenderText:renderUtf8Text(bb, math.floor(x), math.floor(cy + px * 0.36), face(px, kind), s, true, false,
        color or BLACK)
end

local function textCentered(bb, s, cx, cy, px, kind, color)
    text(bb, s, cx - textWidth(s, px, kind) / 2, cy, px, kind, color)
end

-- One black pixel in four: reads as light grey and stays pure black and white for DU.
local function dither(bb, x, y, w, h)
    local data = ffi.cast("uint8_t*", bb.data)
    local stride = tonumber(bb.stride)
    for yy = y, y + h - 1 do
        if yy % 2 == 0 then
            local row = data + yy * stride
            for xx = x + (x % 2), x + w - 1, 2 do row[xx] = 0 end
        end
    end
end

-- A piece, white ones filled white so the dither doesn't show through.
local function piece(bb, p, cx, cy, px)
    local side = p > 0 and 1 or -1
    local kind = math.abs(p)
    local base = cy + px * 0.33
    local function glyph(s, color)
        local w = textWidth(s, px, "piece")
        RenderText:renderUtf8Text(bb, math.floor(cx - w / 2), math.floor(base), face(px, "piece"), s, true, false, color)
    end
    if side == 1 then glyph(GLYPH[-1][kind], WHITE) end
    glyph(GLYPH[side][kind], BLACK)
end

local function setting(key, default)
    local v = G_reader_settings:readSetting("chess_" .. key)
    if v == nil then return default end
    return v
end

local ChessWidget = InputContainer:extend{
    covers_fullscreen = true,
    is_chess = true,
}

function ChessWidget:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.saved = G_reader_settings:readSetting(SAVE_KEY)
    self.mode = "home"
    self.hits = {}
    self:registerTouchZones({
        { id = "chess_tap", ges = "tap", screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
          handler = function(g) return self:onTap(g.pos) end },
        { id = "chess_hold", ges = "hold", screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
          handler = function() return true end },
    })
end

function ChessWidget:hit(x, y, w, h, fn)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, fn = fn }
end

-- Layout --------------------------------------------------------------------------------------------

function ChessWidget:metrics()
    local W, H = self.dimen.w, self.dimen.h
    local S = math.min(W, H)
    local m = math.floor(S * 0.03)
    local header = math.floor(S * 0.1)
    local side = math.min(W - 2 * m, H - header - math.floor(S * 0.36))
    local cell = math.floor(side / 8)
    return { W = W, H = H, S = S, m = m, header = header, cell = cell,
             bx = math.floor((W - cell * 8) / 2), by = header + math.floor(S * 0.06) }
end

function ChessWidget:boardBox()
    local L = self.layout
    return Geom:new{ x = L.bx - 4, y = L.by - 4, w = L.cell * 8 + 8, h = L.cell * 8 + 8 }
end

-- Screen column/row (0 at top left) of a square, and back.
function ChessWidget:toScreen(s)
    local f, r = Logic.fileRank(s)
    if self.flipped then return 7 - f, r end
    return f, 7 - r
end

function ChessWidget:toSquare(col, row)
    if self.flipped then return Logic.sq(7 - col, row) end
    return Logic.sq(col, 7 - row)
end

-- Painting ------------------------------------------------------------------------------------------

function ChessWidget:paintTo(bb, x, y)
    local W, H = self.dimen.w, self.dimen.h
    if not self.frame then self.frame = Blitbuffer.new(W, H, Blitbuffer.TYPE_BB8) end
    local f = self.frame
    self.hits = {}
    f:fill(WHITE)
    if self.mode == "game" then
        self:paintGame(f)
        if self.over then self:paintOver(f) end
        if self.promo then self:paintPromo(f) end
    else
        self:paintHome(f)
    end
    bb:blitFrom(f, x, y, 0, 0, W, H)
end

-- A thick straight line: one square of side pen per step.
local function line(bb, x1, y1, x2, y2, pen)
    local steps = math.max(1, math.ceil(math.max(math.abs(x2 - x1), math.abs(y2 - y1))))
    for i = 0, steps do
        local t = i / steps
        bb:paintRect(math.floor(x1 + (x2 - x1) * t - pen / 2), math.floor(y1 + (y2 - y1) * t - pen / 2), pen, pen, BLACK)
    end
end

local function chevron(bb, cx, cy, size, pen)
    line(bb, cx + size / 2, cy - size, cx - size / 2, cy, pen)
    line(bb, cx - size / 2, cy, cx + size / 2, cy + size, pen)
end

local function cross(bb, cx, cy, size, pen)
    line(bb, cx - size, cy - size, cx + size, cy + size, pen)
    line(bb, cx - size, cy + size, cx + size, cy - size, pen)
end

-- The board at (x, y), cell px a side; `marks` adds selection, targets, last move and check.
function ChessWidget:paintBoard(bb, g, x, y, cell, marks)
    for row = 0, 7 do
        for col = 0, 7 do
            if (row + col) % 2 == 1 then dither(bb, x + col * cell, y + row * cell, cell, cell) end
        end
    end
    local pen = math.max(2, math.floor(cell * 0.04))
    if marks then
        local last = g.moves[#g.moves]
        if last then
            for _, s in ipairs({ Logic.from(last.m), Logic.to(last.m) }) do
                local c, r = self:toScreen(s)
                bb:paintBorder(x + c * cell + pen, y + r * cell + pen, cell - 2 * pen, cell - 2 * pen, pen, BLACK)
            end
        end
        if self.sel then
            local c, r = self:toScreen(self.sel)
            bb:paintBorder(x + c * cell, y + r * cell, cell, cell, pen * 3, BLACK)
        end
    end
    for row = 0, 7 do
        for col = 0, 7 do
            local p = g.board[self:toSquare(col, row)]
            if p ~= 0 then piece(bb, p, x + col * cell + cell / 2, y + row * cell + cell / 2, cell * 0.86) end
        end
    end
    if marks then
        if Logic.inCheck(g) then
            local c, r = self:toScreen(g.kings[g.side])
            bb:paintCircle(math.floor(x + c * cell + cell / 2), math.floor(y + r * cell + cell / 2),
                math.floor(cell * 0.47), BLACK, pen * 2)
        end
        for _, m in ipairs(self.targets or {}) do
            local c, r = self:toScreen(Logic.to(m))
            local cx, cy = math.floor(x + c * cell + cell / 2), math.floor(y + r * cell + cell / 2)
            if g.board[Logic.to(m)] == 0 then
                bb:paintCircle(cx, cy, math.floor(cell * 0.13), WHITE)
                bb:paintCircle(cx, cy, math.floor(cell * 0.1), BLACK)
            else
                bb:paintCircle(cx, cy, math.floor(cell * 0.48), BLACK, pen * 2)
            end
        end
    end
    bb:paintBorder(x - pen, y - pen, cell * 8 + 2 * pen, cell * 8 + 2 * pen, pen, BLACK)
end

-- Pieces `side` has taken, smallest first.
local function captured(g, side)
    local count = { 0, 0, 0, 0, 0, 0 }
    for s = 21, 98 do
        local p = g.board[s]
        if p ~= 7 and p ~= 0 and (p > 0 and 1 or -1) == -side then count[math.abs(p)] = count[math.abs(p)] + 1 end
    end
    local out = {}
    for kind = 1, 5 do
        for _ = 1, math.max(0, START_COUNT[kind] - count[kind]) do out[#out + 1] = GLYPH[-side][kind] end
    end
    return table.concat(out)
end

function ChessWidget:title()
    local s = self.state
    if s.mode == "two" then return _("Two players") end
    return _("Bot") .. " · " .. _("Level") .. " " .. s.level
end

function ChessWidget:paintGame(bb)
    local g, L, st = self.game, self.layout, self.state
    local W, m, header = L.W, L.m, L.header
    local hy = header * 0.55
    local cs = header * 0.2
    chevron(bb, m + cs * 0.4, hy, cs, math.max(3, math.floor(header * 0.04)))
    self:hit(0, 0, m + header * 1.2, header, function() self:goHome() end)
    text(bb, self:title(), m + header * 0.6, hy, header * 0.3, "bold")

    -- Captures beside each player: the side at the top of the board first.
    local top = self.flipped and 1 or -1
    local cpx = L.cell * 0.42
    local caps_top, caps_bottom = captured(g, top), captured(g, -top)
    text(bb, caps_top, W - m - textWidth(caps_top, cpx, "piece"), L.by - L.S * 0.03, cpx, "piece")
    local below = L.by + L.cell * 8 + L.S * 0.035
    text(bb, caps_bottom, W - m - textWidth(caps_bottom, cpx, "piece"), below, cpx, "piece")

    local status
    if self.thinking then
        status = _("Thinking…")
    elseif not self.over then
        local mine = st.mode == "two" or g.side == st.you
        status = (g.side == 1 and _("White") or _("Black")) .. (mine and " " .. _("to move") or "")
        if Logic.inCheck(g) then status = status .. " · " .. _("check") end
    end
    if status then text(bb, status, m, below, L.S * 0.032, "bold") end

    self:paintBoard(bb, g, L.bx, L.by, L.cell, true)
    self:paintMoves(bb, below + L.S * 0.06)
    self:paintStrip(bb)
end

-- The latest moves that fit on one line, newest bold.
function ChessWidget:paintMoves(bb, cy)
    local g, L = self.game, self.layout
    local px = L.S * 0.03
    local parts = {}
    local room = L.W - 2 * L.m
    local used = 0
    for i = #g.moves, 1, -1 do
        local ply = i + (g.start:match(" b ") and 1 or 0)
        local label = g.moves[i].san
        if ply % 2 == 1 then label = math.floor((ply + 1) / 2) .. ". " .. label end
        local w = textWidth(label .. "  ", px)
        if used + w > room then break end
        used = used + w
        table.insert(parts, 1, label)
    end
    local x = L.m
    for i, label in ipairs(parts) do
        local bold = i == #parts
        text(bb, label, x, cy, px, bold and "bold" or nil)
        x = x + textWidth(label .. "  ", px, bold and "bold" or nil)
    end
end

function ChessWidget:paintStrip(bb)
    local L = self.layout
    local h = math.floor(L.S * 0.11)
    local y = L.H - h
    bb:paintRect(0, y, L.W, 2, BLACK)
    local tools = {
        { _("Undo"), function() self:undo() end },
        { _("Flip"), function() self:flip() end },
        { self.state.mode == "bot" and _("Resign") or _("Draw"), function() self:resign() end },
        { _("New"), function() self:newGame(self.state) end },
    }
    local w = L.W / #tools
    for i, t in ipairs(tools) do
        local x = (i - 1) * w
        textCentered(bb, t[1], x + w / 2, y + h / 2, L.S * 0.034, "bold")
        self:hit(x, y, w, h, t[2])
    end
end

function ChessWidget:paintPromo(bb)
    local L, g = self.layout, self.game
    local cell = L.cell
    local w, h = cell * 4 + 40, cell + 40
    local x, y = math.floor((L.W - w) / 2), math.floor(L.by + cell * 4 - h / 2)
    bb:paintRoundedRect(x - 6, y - 6, w + 12, h + 12, WHITE, 24)
    bb:paintBorder(x, y, w, h, 5, BLACK, 20)
    for i, kind in ipairs(PROMOS) do
        local cx = x + 20 + (i - 1) * cell
        piece(bb, kind * g.side, cx + cell / 2, y + 20 + cell / 2, cell * 0.86)
        self:hit(cx, y, cell, h, function() self:promote(kind) end)
    end
end

local RESULT = {
    checkmate = _("Checkmate"), stalemate = _("Stalemate"), fifty = _("Draw · fifty moves"),
    repetition = _("Draw · repetition"), material = _("Draw · no mating material"),
    resign = _("Resigned"), draw = _("Draw agreed"),
}

function ChessWidget:paintOver(bb)
    local L, st = self.layout, self.state
    local pw, ph = math.floor(L.S * 0.78), math.floor(L.S * 0.5)
    local px, py = math.floor((L.W - pw) / 2), math.floor(L.by + L.cell * 4 - ph / 2)
    bb:paintRoundedRect(px - 10, py - 10, pw + 20, ph + 20, WHITE, 40)
    bb:paintBorder(px, py, pw, ph, 6, BLACK, 32)
    local t = L.S * 0.06
    textCentered(bb, RESULT[self.over.reason] or "", L.W / 2, py + ph * 0.2, t, "serif")
    textCentered(bb, self.over.line, L.W / 2, py + ph * 0.38, t * 0.45)
    local bh = math.floor(t * 1.2)
    local bw = math.floor((pw - t * 1.5) / 2)
    local by = math.floor(py + ph * 0.55)
    local b1, b2 = math.floor(px + t * 0.5), math.floor(px + t + bw)
    local nextLevel = st.mode == "bot" and self.over.won and st.level < #Logic.LEVELS
    bb:paintRoundedRect(b1, by, bw, bh, BLACK, math.floor(bh / 2))
    local primary = nextLevel and _("Level") .. " " .. (st.level + 1) .. " ›" or _("Rematch")
    textCentered(bb, primary, b1 + bw / 2, by + bh / 2, t * 0.42, "bold", WHITE)
    self:hit(b1, by, bw, bh, function()
        local nst = { mode = st.mode, level = nextLevel and st.level + 1 or st.level, colour = st.colour }
        self:newGame(nst)
    end)
    bb:paintBorder(b2, by, bw, bh, 4, BLACK, math.floor(bh / 2))
    textCentered(bb, _("Review"), b2 + bw / 2, by + bh / 2, t * 0.42, "bold")
    self:hit(b2, by, bw, bh, function() self.over.hidden = true; self:repaint("ui") end)
    local y3 = by + bh + t * 0.4
    bb:paintBorder(b1, y3, pw - t, bh, 4, BLACK, math.floor(bh / 2))
    textCentered(bb, _("Home"), L.W / 2, y3 + bh / 2, t * 0.42, "bold")
    self:hit(b1, y3, pw - t, bh, function() self:goHome() end)
end

function ChessWidget:paintHome(bb)
    local W, H = self.dimen.w, self.dimen.h
    local S = math.min(W, H)
    local m = math.floor(S * 0.06)
    local t = S * 0.05
    cross(bb, W - m, m, math.floor(t * 0.3), math.max(3, math.floor(t * 0.07)))
    self:hit(W - m * 2.5, 0, m * 2.5, m * 2.5, function() self:onClose() end)

    local y = m * 1.4
    piece(bb, -Logic.N, W / 2, y + t * 1.1, t * 2.6)
    y = y + t * 2.5
    textCentered(bb, _("Chess"), W / 2, y, t * 0.95, "serif")
    y = y + t * 1.3

    local function section(label)
        text(bb, label:upper(), m, y, t * 0.32, "bold")
        y = y + t * 0.6
    end

    local saved = self.saved
    if saved and not saved.over then
        section(_("Continue"))
        local ch = math.floor(S * 0.22)
        bb:paintBorder(m, y, W - 2 * m, ch, 4, BLACK, 20)
        local g = Logic.load(saved)
        local cell = math.floor((ch - 30) / 8)
        local was = self.flipped
        self.flipped = saved.flipped
        self:paintBoard(bb, g, m + 15, y + 15, cell, false)
        self.flipped = was
        local tx = m + 15 + cell * 8 + 30
        local st = saved.state
        text(bb, st.mode == "two" and _("Two players") or _("Bot") .. " · " .. _("Level") .. " " .. st.level,
            tx, y + ch * 0.32, t * 0.48, "bold")
        local mine = st.mode == "two" or g.side == st.you
        text(bb, (mine and _("Your move") or _("Bot to move")) .. " · " .. _("move") .. " " .. g.full,
            tx, y + ch * 0.6, t * 0.36)
        self:hit(m, y, W - 2 * m, ch, function() self:resume() end)
        y = y + ch + t * 0.8
    end

    section(_("Play the bot"))
    local won = setting("won", {})
    local nextLevel = 1
    while won[nextLevel] and nextLevel < #Logic.LEVELS do nextLevel = nextLevel + 1 end
    local gap = math.floor(S * 0.015)
    local n = #Logic.LEVELS
    local lw = math.floor((W - 2 * m - (n - 1) * gap) / n)
    local lh = math.floor(t * 1.15)
    for i = 1, n do
        local x = m + (i - 1) * (lw + gap)
        local filled = won[i]
        if filled then
            bb:paintRoundedRect(x, y, lw, lh, BLACK, 12)
        else
            bb:paintBorder(x, y, lw, lh, i == nextLevel and 8 or 3, BLACK, 12)
        end
        textCentered(bb, tostring(i), x + lw / 2, y + lh / 2, t * 0.5, "bold", filled and WHITE or BLACK)
        self:hit(x, y, lw, lh, function()
            self:newGame({ mode = "bot", level = i, colour = setting("colour", "white") })
        end)
    end
    y = y + lh + gap * 2

    local colour = setting("colour", "white")
    local opts = { { "white", "♔ " .. _("White") }, { "black", "♚ " .. _("Black") }, { "random", _("Random") } }
    local bw = math.floor((W - 2 * m - 2 * gap) / 3)
    for i, o in ipairs(opts) do
        local x = m + (i - 1) * (bw + gap)
        local on = colour == o[1]
        if on then bb:paintRoundedRect(x, y, bw, lh, BLACK, 12) else bb:paintBorder(x, y, bw, lh, 3, BLACK, 12) end
        local label = o[2]
        local lpx = t * 0.42
        local tw = textWidth(label, lpx, "piece")
        text(bb, label, x + (bw - tw) / 2, y + lh / 2, lpx, "piece", on and WHITE or BLACK)
        self:hit(x, y, bw, lh, function()
            G_reader_settings:saveSetting("chess_colour", o[1])
            self:repaint("fast")
        end)
    end
    y = y + lh + t * 0.9

    section(_("Two players"))
    bb:paintBorder(m, y, W - 2 * m, lh, 3, BLACK, 12)
    textCentered(bb, _("New game on this reader"), W / 2, y + lh / 2, t * 0.42, "bold")
    self:hit(m, y, W - 2 * m, lh, function() self:newGame({ mode = "two" }) end)
end

-- State ---------------------------------------------------------------------------------------------

function ChessWidget:repaint(mode, box)
    if box then
        UIManager:setDirty(self, function() return mode, box end)
    else
        UIManager:setDirty(self, mode)
    end
end

function ChessWidget:save()
    if not self.game then return end
    local data = Logic.save(self.game)
    data.state = self.state
    data.flipped = self.flipped
    data.over = self.over and true or nil
    self.saved = data
    G_reader_settings:saveSetting(SAVE_KEY, data)
end

function ChessWidget:startGame()
    self.mode = "game"
    self.layout = self:metrics()
    self.sel, self.targets, self.promo = nil, nil, nil
    self:repaint("full")
    self:maybeBot()
end

function ChessWidget:resume()
    local saved = self.saved
    self.game = Logic.load(saved)
    self.state = saved.state
    self.flipped = saved.flipped
    self.over = nil
    self:startGame()
end

function ChessWidget:newGame(st)
    st = { mode = st.mode, level = st.level or 1, colour = st.colour or "white" }
    if st.mode == "bot" then
        local c = st.colour
        if c == "random" then c = os.time() % 2 == 0 and "white" or "black" end
        st.you = c == "black" and -1 or 1
    else
        st.you = 1
    end
    st.seed = os.time()
    self.state = st
    self.game = Logic.new()
    self.flipped = st.you == -1
    self.over = nil
    self:save()
    self:startGame()
end

function ChessWidget:goHome()
    self:save()
    self.mode = "home"
    self.thinking = nil
    self:repaint("ui")
end

function ChessWidget:finish(reason, winner)
    local st = self.state
    local won = st.mode == "bot" and winner == st.you
    local line
    if winner == 0 then
        line = _("Draw after") .. " " .. #self.game.moves .. " " .. _("moves")
    elseif st.mode == "bot" then
        line = (won and _("You beat level ") or _("Level ") .. st.level .. _(" wins")) .. (won and st.level or "")
            .. " · " .. math.ceil(#self.game.moves / 2) .. " " .. _("moves")
    else
        line = (winner == 1 and _("White") or _("Black")) .. " " .. _("wins")
    end
    self.over = { reason = reason, winner = winner, won = won, line = line }
    if won then
        local list = setting("won", {})
        list[st.level] = true
        G_reader_settings:saveSetting(WON_KEY, list)
    end
end

function ChessWidget:checkEnd()
    local status = Logic.status(self.game)
    if status == "play" then return false end
    local winner = status == "checkmate" and -self.game.side or 0
    self:finish(status, winner)
    return true
end

function ChessWidget:afterMove()
    self.sel, self.targets = nil, nil
    local ended = self:checkEnd()
    self:save()
    self:repaint("ui")
    UIManager:scheduleIn(0.5, function() G_reader_settings:flush() end)
    if not ended then self:maybeBot() end
end

function ChessWidget:maybeBot()
    local st, g = self.state, self.game
    if self.over or st.mode ~= "bot" or g.side == st.you or self.thinking then return end
    self.thinking = true
    self:repaint("fast", self:statusBox())
    -- Runs after the player's move has been painted.
    UIManager:scheduleIn(0.05, function()
        if self.game ~= g or self.mode ~= "game" then self.thinking = nil return end
        local m = Logic.bestMove(g, st.level, st.seed + #g.moves)
        self.thinking = nil
        if m then Logic.play(g, m) end
        self:afterMove()
    end)
end

function ChessWidget:statusBox()
    local L = self.layout
    local y = L.by + L.cell * 8
    return Geom:new{ x = 0, y = y, w = L.W, h = math.floor(L.S * 0.08) }
end

function ChessWidget:undo()
    if self.thinking then return end
    local g, st = self.game, self.state
    self.over = nil
    Logic.takeBack(g)
    if st.mode == "bot" and g.side ~= st.you then Logic.takeBack(g) end
    self.sel, self.targets, self.promo = nil, nil, nil
    self:save()
    self:repaint("ui")
    self:maybeBot()
end

function ChessWidget:flip()
    self.flipped = not self.flipped
    self:save()
    self:repaint("ui")
end

function ChessWidget:resign()
    if self.over then return end
    if self.state.mode == "bot" then
        self:finish("resign", -self.state.you)
    else
        self:finish("draw", 0)
    end
    self:save()
    self:repaint("ui")
end

function ChessWidget:promote(kind)
    local p = self.promo
    self.promo = nil
    for _, m in ipairs(p.moves) do
        if Logic.promo(m) == kind then
            Logic.play(self.game, m)
            return self:afterMove()
        end
    end
    self:repaint("ui")
end

function ChessWidget:tapBoard(col, row)
    local g, st = self.game, self.state
    if self.thinking or self.over then return end
    if st.mode == "bot" and g.side ~= st.you then return end
    local s = self:toSquare(col, row)
    if self.sel then
        local hits = {}
        for _, m in ipairs(self.targets) do
            if Logic.to(m) == s then hits[#hits + 1] = m end
        end
        if #hits > 1 then
            self.promo = { moves = hits }
            return self:repaint("ui")
        elseif #hits == 1 then
            Logic.play(g, hits[1])
            return self:afterMove()
        end
    end
    local p = g.board[s]
    if p ~= 0 and (p > 0 and 1 or -1) == g.side and s ~= self.sel then
        self.sel = s
        self.targets = {}
        for _, m in ipairs(Logic.legalMoves(g)) do
            if Logic.from(m) == s then self.targets[#self.targets + 1] = m end
        end
    else
        self.sel, self.targets = nil, nil
    end
    self:repaint("fast", self:boardBox())
end

function ChessWidget:onTap(pos)
    for i = #self.hits, 1, -1 do
        local h = self.hits[i]
        if pos.x >= h.x and pos.x < h.x + h.w and pos.y >= h.y and pos.y < h.y + h.h then
            h.fn()
            return true
        end
    end
    if self.mode ~= "game" or self.promo or (self.over and not self.over.hidden) then return true end
    local L = self.layout
    local col, row = math.floor((pos.x - L.bx) / L.cell), math.floor((pos.y - L.by) / L.cell)
    if col >= 0 and col < 8 and row >= 0 and row < 8 then self:tapBoard(col, row) end
    return true
end

function ChessWidget:onFlushSettings()
    self:save()
end

function ChessWidget:onClose()
    UIManager:close(self, "ui")
    return true
end

function ChessWidget:onCloseWidget()
    self:save()
    if self.frame then
        self.frame:free()
        self.frame = nil
    end
end

local Chess = WidgetContainer:extend{
    name = "chess",
}

function Chess:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the page up by flag, not by a module field: `ink reload` swaps the module.
function Chess:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_chess then return w.widget end
    end
    local widget = ChessWidget:new{}
    UIManager:show(widget, "ui")
    return widget
end

function Chess:addToMainMenu(menu_items)
    menu_items.chess = {
        text = _("Chess"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return Chess
