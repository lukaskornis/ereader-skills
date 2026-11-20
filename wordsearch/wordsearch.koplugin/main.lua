--[[
Word search: one full-screen widget that paints itself with Blitbuffer. Two modes, "home" (continue,
new board by size, toggles) and "game" (grid, word list, a win panel on top when solved).
A stroke draws a pencil trail under the finger (A2, segment boxes only); on release (DU) it snaps to the
nearest unfound word (logic.lua), which gets a thin black line through it. The board is saved in G_reader_settings after every find and
on close, so the home screen can offer Continue.
]]
local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local Logic = dofile(DIR .. "logic.lua")
local THEMES = dofile(DIR .. "words.lua")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
-- Pure black and white everywhere: every frame is thresholded, so A2 shows it exactly and the
-- panel never needs a flash to clear greys.
local INK_THRESHOLD = 0xA0
local PEN = math.max(3, math.floor(Screen:scaleBySize(2.5)))
local SAVE_KEY = "wordsearch_game"

local SCALE = Screen:scaleBySize(1000) / 1000
local faces = {}
-- Faces by pixel size; getFace scales by DPI, so undo that.
local function face(px, bold)
    px = math.floor(px)
    local key = (bold and "b" or "r") .. px
    if not faces[key] then
        faces[key] = Font:getFace(bold and "NotoSans-Bold.ttf" or "NotoSans-Regular.ttf", px / SCALE)
    end
    return faces[key]
end

local function textWidth(text, px, bold)
    return RenderText:sizeUtf8Text(0, Screen:getWidth() * 2, face(px, bold), text, true, false).x
end

-- Draws text with its capital letters centred on cy.
local function text(bb, s, x, cy, px, bold, color)
    RenderText:renderUtf8Text(bb, math.floor(x), math.floor(cy + px * 0.36), face(px, bold), s, true, false,
        color or BLACK)
end

local function textCentered(bb, s, cx, cy, px, bold, color)
    text(bb, s, cx - textWidth(s, px, bold) / 2, cy, px, bold, color)
end

-- x' range where a * x' lies in [lo, hi]; a == 0 means all or nothing.
local function solve(a, lo, hi)
    if a == 0 then
        if lo <= 0 and hi >= 0 then return -math.huge, math.huge end
        return math.huge, -math.huge
    end
    if a > 0 then return lo / a, hi / a end
    return hi / a, lo / a
end

-- A round-ended stroke from (x1, y1) to (x2, y2): the marker highlight around a word. Filled one row at
-- a time from the stadium's span on that row; paintCircle is per pixel and took 3.8 s for one board.
local function capsule(bb, x1, y1, x2, y2, r, color)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    local ux, uy = 0, 0
    if len > 0 then ux, uy = dx / len, dy / len end
    local r2 = r * r
    for y = math.floor(math.min(y1, y2) - r), math.ceil(math.max(y1, y2) + r) do
        local yc = y + 0.5
        local lo, hi = math.huge, -math.huge
        local d1, d2 = yc - y1, yc - y2
        if d1 * d1 <= r2 then
            local h = math.sqrt(r2 - d1 * d1)
            lo, hi = math.min(lo, x1 - h), math.max(hi, x1 + h)
        end
        if d2 * d2 <= r2 then
            local h = math.sqrt(r2 - d2 * d2)
            lo, hi = math.min(lo, x2 - h), math.max(hi, x2 + h)
        end
        if len > 0 then
            local a1, b1 = solve(-uy, -r - d1 * ux, r - d1 * ux)
            local a2, b2 = solve(ux, -d1 * uy, len - d1 * uy)
            local a, b = math.max(a1, a2) + x1, math.min(b1, b2) + x1
            if a <= b then lo, hi = math.min(lo, a), math.max(hi, b) end
        end
        if lo <= hi then
            local xa = math.floor(lo + 0.5)
            bb:paintRect(xa, y, math.floor(hi + 0.5) - xa, 1, color)
        end
    end
end

-- Every pixel in the box to 0 or 255. Frames are always unrotated BB8, whatever the screen's type.
local function binarize(bb, box)
    local data = ffi.cast("uint8_t*", bb.data)
    local stride = tonumber(bb.stride)
    for y = box.y, box.y + box.h - 1 do
        local row = data + y * stride
        for x = box.x, box.x + box.w - 1 do
            row[x] = row[x] < INK_THRESHOLD and 0 or 255
        end
    end
end

local function setting(key, default)
    local v = G_reader_settings:readSetting("wordsearch_" .. key)
    if v == nil then return default end
    return v
end

local function themeWords(name)
    for _, theme in ipairs(THEMES) do
        if theme.name == name then return #theme.words end
    end
    return 0
end

local function themeFound(collected, name)
    local got = 0
    for _ in pairs(collected[name] or {}) do got = got + 1 end
    return got
end

local function themesComplete(collected)
    local complete = 0
    for _, theme in ipairs(THEMES) do
        if themeFound(collected, theme.name) >= #theme.words then complete = complete + 1 end
    end
    return complete
end

local function clock(seconds)
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

-- One square per word, filled once it is found.
local function progressSquares(bb, x, y, sq, g, color)
    local done = #g.words - Logic.remaining(g)
    local gap = math.max(4, math.floor(sq * 0.35))
    local bw = math.max(2, math.floor(sq * 0.1))
    for k = 1, #g.words do
        if k <= done then
            bb:paintRect(x, y, sq, sq, color)
        else
            bb:paintBorder(x, y, sq, sq, bw, color)
        end
        x = x + sq + gap
    end
end

local WordSearchWidget = InputContainer:extend{
    covers_fullscreen = true,
    is_wordsearch = true,
}

function WordSearchWidget:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.game = G_reader_settings:readSetting(SAVE_KEY)
    self.mode = "home"
    self.hits = {}
    local all = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }
    local function zone(id, ges, handler)
        return { id = "wordsearch_" .. id, ges = ges, screen_zone = all, handler = handler }
    end
    self:registerTouchZones({
        zone("touch", "touch", function(g) return self:onStrokeStart(g.pos) end),
        zone("pan", "pan", function(g) return self:onStrokeMove(g.pos) end),
        zone("hold_pan", "hold_pan", function(g) return self:onStrokeMove(g.pos) end),
        zone("pan_release", "pan_release", function(g) return self:onStrokeEnd(g.pos) end),
        zone("hold_release", "hold_release", function(g) return self:onStrokeEnd(g.pos) end),
        zone("swipe", "swipe", function(g) return self:onSwipe(g) end),
        zone("tap", "tap", function(g) return self:onTap(g.pos) end),
        zone("hold", "hold", function() return true end),
    })
end

-- Layout --------------------------------------------------------------------------------------------

function WordSearchWidget:gameLayout()
    local W, H = self.dimen.w, self.dimen.h
    local m = math.floor(math.min(W, H) * 0.035)
    local header = math.floor(math.min(W, H) * 0.11)
    local n = self.game.n
    local L = { m = m, header = header, n = n }
    if W > H then
        local side = math.min(H - header - 2 * m, math.floor(W * 0.6))
        L.cell = math.floor(side / n)
        L.gx, L.gy = m, header + m
        L.list = Geom:new{ x = L.gx + L.cell * n + 2 * m, y = header + m }
        L.list.w, L.list.h = W - L.list.x - m, H - L.list.y - m
    else
        local side = math.min(W - 2 * m, math.floor(H * 0.62))
        L.cell = math.floor(side / n)
        L.gx, L.gy = math.floor((W - L.cell * n) / 2), header + m
        L.list = Geom:new{ x = m, y = L.gy + L.cell * n + m }
        L.list.w, L.list.h = W - 2 * m, H - L.list.y - m
    end
    return L
end

function WordSearchWidget:cellCenter(r, c)
    local L = self.layout
    return L.gx + (c - 0.5) * L.cell, L.gy + (r - 0.5) * L.cell
end

function WordSearchWidget:toCells(pos)
    local L = self.layout
    return (pos.x - L.gx) / L.cell, (pos.y - L.gy) / L.cell
end

function WordSearchWidget:lineBox(r1, c1, r2, c2)
    local L = self.layout
    local pad = 6
    return Geom:new{
        x = L.gx + (math.min(c1, c2) - 1) * L.cell - pad,
        y = L.gy + (math.min(r1, r2) - 1) * L.cell - pad,
        w = (math.abs(c2 - c1) + 1) * L.cell + 2 * pad,
        h = (math.abs(r2 - r1) + 1) * L.cell + 2 * pad,
    }
end

function WordSearchWidget:wordBox(w)
    local p = Logic.cells(w)
    local r1, c1, r2, c2 = p[1], p[2], p[1], p[2]
    for k = 3, #p, 2 do
        r1, r2 = math.min(r1, p[k]), math.max(r2, p[k])
        c1, c2 = math.min(c1, p[k + 1]), math.max(c2, p[k + 1])
    end
    return self:lineBox(r1, c1, r2, c2)
end

function WordSearchWidget:hit(x, y, w, h, fn)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, fn = fn }
end

-- Painting ------------------------------------------------------------------------------------------

-- The whole page is drawn off screen; callers threshold only the part they show.
function WordSearchWidget:renderFrame()
    local W, H = self.dimen.w, self.dimen.h
    if not self.frame then self.frame = Blitbuffer.new(W, H, Blitbuffer.TYPE_BB8) end
    local bb = self.frame
    self.hits = {}
    bb:fill(WHITE)
    if self.mode == "game" then
        self:paintGame(bb)
        if self.game.done then self:paintWin(bb) end
    else
        self:paintHome(bb)
    end
end

function WordSearchWidget:paintTo(bb, x, y)
    self:renderFrame()
    binarize(self.frame, self.dimen)
    bb:blitFrom(self.frame, x, y, 0, 0, self.dimen.w, self.dimen.h)
end

-- Letter tiles, alternating solid and outlined, as used by the titles.
function WordSearchWidget:paintTiles(bb, word, cx, cy, t)
    local gap = math.floor(t * 0.12)
    local x = math.floor(cx - (#word * t + (#word - 1) * gap) / 2)
    for i = 1, #word do
        local solid = i % 2 == 1
        if solid then
            bb:paintRoundedRect(x, math.floor(cy - t / 2), t, t, BLACK, math.floor(t * 0.18))
        else
            bb:paintBorder(x, math.floor(cy - t / 2), t, t, math.max(3, math.floor(t * 0.06)), BLACK, math.floor(t * 0.18))
        end
        textCentered(bb, word:sub(i, i), x + t / 2, cy, t * 0.62, true, solid and WHITE or BLACK)
        x = x + t + gap
    end
    return #word * t + (#word - 1) * gap
end

-- n x n cells in a box: a square where `dark(r, c)`, else a small dot.
local function miniGrid(bb, x, y, side, n, dark)
    local cell = side / n
    local s = math.max(1, math.floor(cell * 0.78))
    local d = math.max(2, math.floor(cell * 0.26))
    for r = 1, n do
        for c = 1, n do
            local cx, cy = math.floor(x + (c - 1) * cell), math.floor(y + (r - 1) * cell)
            if dark(r, c) then
                bb:paintRect(cx, cy, s, s, BLACK)
            else
                bb:paintRect(cx + math.floor((s - d) / 2), cy + math.floor((s - d) / 2), d, d, BLACK)
            end
        end
    end
end

local function closeIcon(bb, cx, cy, size)
    local h = size / 2
    capsule(bb, cx - h, cy - h, cx + h, cy + h, math.max(2, size / 12), BLACK)
    capsule(bb, cx - h, cy + h, cx + h, cy - h, math.max(2, size / 12), BLACK)
end

local function switch(bb, x, cy, w, on)
    local h = math.floor(w * 0.52)
    local y = math.floor(cy - h / 2)
    local kr = math.floor(h / 2) - 7
    if on then
        bb:paintRoundedRect(x, y, w, h, BLACK, math.floor(h / 2))
        capsule(bb, x + w - h / 2, cy, x + w - h / 2, cy, kr, WHITE)
    else
        bb:paintBorder(x, y, w, h, 4, BLACK, math.floor(h / 2))
        capsule(bb, x + h / 2, cy, x + h / 2, cy, kr, BLACK)
    end
end

-- A hand-drawn looking line from (x1, y1) to (x2, y2): a gentle wobble, its shape picked by `seed`.
local function scribble(bb, x1, y1, x2, y2, r, amp, seed)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    local nx, ny = -dy / len, dx / len
    local steps = 14
    local px, py = x1, y1
    for k = 1, steps do
        local t = k / steps
        local o = amp * (math.sin(t * 5.1 + 0.4 + seed) * 0.6 + math.sin(t * 11.3 + seed * 1.7) * 0.25) * math.sin(t * math.pi)
        local x, y = x1 + dx * t + nx * o, y1 + dy * t + ny * o
        capsule(bb, px, py, x, y, r, BLACK)
        px, py = x, y
    end
end

-- Outlined letter tiles, WORD crossed by a hand-drawn line. Returns the logo's height.
function WordSearchWidget:paintLogo(bb, top, t)
    local W = self.dimen.w
    local tile = math.floor(t * 0.95)
    local gap = math.floor(tile * 0.1)
    local function row(word, cy)
        local x = math.floor(W / 2 - (#word * tile + (#word - 1) * gap) / 2)
        for i = 1, #word do
            bb:paintBorder(x, math.floor(cy - tile / 2), tile, tile, math.max(3, math.floor(tile * 0.05)), BLACK,
                math.floor(tile * 0.16))
            textCentered(bb, word:sub(i, i), x + tile / 2, cy, tile * 0.6, true)
            x = x + tile + gap
        end
        return x - gap
    end
    local cy1 = top + tile / 2
    local right = row("WORD", cy1)
    local left = W - right
    scribble(bb, left - tile * 0.25, cy1 + tile * 0.05, right + tile * 0.25, cy1 - tile * 0.05,
        math.max(5, tile * 0.07), tile * 0.14, 0)
    row("SEARCH", cy1 + tile + gap * 2)
    return tile * 2 + gap * 2
end

function WordSearchWidget:paintHome(bb)
    local W, H = self.dimen.w, self.dimen.h
    local S = math.min(W, H)
    local m = math.floor(S * 0.05)
    local t = math.floor(math.min((S - 2 * m) / 7.5, H * 0.08))
    local y = m + t / 2

    y = m + self:paintLogo(bb, m, t)
    local found = setting("seen_count", 0)
    if found > 0 then
        textCentered(bb, found .. " " .. (found == 1 and _("word found") or _("words found")), W / 2, y + t * 0.3,
            t * 0.32, true)
        y = y + t * 0.55
    end
    local collected = setting("themes", {})
    if next(collected) then
        textCentered(bb, _("Themes complete") .. " " .. themesComplete(collected) .. " " .. _("of") .. " " .. #THEMES,
            W / 2, y + t * 0.3, t * 0.32, false)
        y = y + t * 0.55
    end
    local cs = math.floor(t * 0.45)
    closeIcon(bb, W - m, m, cs)
    self:hit(W - m - t, 0, t + m, t + m, function() self:onClose() end)
    y = y + m * 0.6

    local g = self.game
    if g and not g.done then
        local ch = math.floor(t * 1.7)
        local pad = math.floor(ch * 0.14)
        bb:paintRoundedRect(m, y, W - 2 * m, ch, BLACK, 28)
        local thumb = ch - 2 * pad
        bb:paintRoundedRect(m + pad - 6, y + pad - 6, thumb + 12, thumb + 12, WHITE, 12)
        local found = {}
        for _, w in ipairs(g.words) do
            if w.found then
                local p = Logic.cells(w)
                for k = 1, #p, 2 do found[p[k] * 100 + p[k + 1]] = true end
            end
        end
        miniGrid(bb, m + pad, y + pad, thumb, g.n, function(rr, cc) return found[rr * 100 + cc] end)
        local tx = m + 2 * pad + thumb + pad
        local total = #g.words
        text(bb, _("Continue"), tx, y + ch * 0.27, t * 0.55, true, WHITE)
        text(bb, g.theme .. "  ·  " .. Logic.size(g.size).name, tx, y + ch * 0.53, t * 0.36, false, WHITE)
        local sq = math.floor(math.min(t * 0.24, (W - m - pad - tx) / (total * 1.35)))
        progressSquares(bb, tx, math.floor(y + ch * 0.8 - sq / 2), sq, g, WHITE)
        self:hit(m, y, W - 2 * m, ch, function() self:startGame() end)
        y = y + ch + m * 0.6
    end

    text(bb, _("New puzzle"), m, y + t * 0.3, t * 0.42, true)
    y = y + t * 0.7
    local gap = math.floor(m * 0.4)
    local cw = math.floor((W - 2 * m - 3 * gap) / 4)
    local ch = math.floor(t * 0.95)
    for i, size in ipairs(Logic.SIZES) do
        local cx = m + (i - 1) * (cw + gap)
        bb:paintBorder(cx, y, cw, ch, 4, BLACK, math.floor(ch / 2))
        textCentered(bb, size.name, cx + cw / 2, y + ch / 2, t * 0.4, true)
        self:hit(cx, y, cw, ch, function() self:newGame(size.key) end)
    end
    y = y + ch + m * 0.8

    local rows = {
        { key = "diagonals", label = _("Diagonal words"), default = true },
        { key = "bends", label = _("Bending words"), default = false },
        { key = "show_left", label = _("Show progress"), default = true },
        { key = "hide_words", label = _("Hide word list"), default = false },
    }
    local rh = math.floor(t * 0.75)
    for _, row in ipairs(rows) do
        local on = setting(row.key, row.default)
        text(bb, row.label, m, y + rh / 2, t * 0.4, false)
        switch(bb, W - m - math.floor(t), math.floor(y + rh / 2), math.floor(t), on)
        self:hit(0, y, W, rh, function()
            G_reader_settings:saveSetting("wordsearch_" .. row.key, not on)
            UIManager:setDirty(self, "ui")
        end)
        bb:paintRect(m, y + rh, W - 2 * m, 2, BLACK)
        y = y + rh
    end
    if y + m * 1.5 < H - m / 2 then
        textCentered(bb, _("Draw across a word to cross it out."), W / 2, y + m * 1.5, t * 0.32, false, BLACK)
    end
end

function WordSearchWidget:paintGame(bb)
    local g, L = self.game, self.layout
    local W = self.dimen.w
    local header = L.header

    -- Header: back chevron, theme, one hollow square per word that fills as words are found.
    local hy = header * 0.4
    local cs = header * 0.22
    local cx = L.m + cs * 0.5
    local pen = math.max(3, math.floor(header * 0.03))
    capsule(bb, cx + cs * 0.5, hy - cs, cx - cs * 0.5, hy, pen, BLACK)
    capsule(bb, cx - cs * 0.5, hy, cx + cs * 0.5, hy + cs, pen, BLACK)
    self:hit(0, 0, L.m + header, header, function() self:goHome() end)
    textCentered(bb, g.theme, W / 2, hy, header * 0.34, true)
    if setting("show_left", true) then
        local total = #g.words
        local sq = math.floor(math.min(header * 0.24, (W - 2 * L.m) / (total * 1.35)))
        local row = total * sq + (total - 1) * math.max(4, math.floor(sq * 0.35))
        progressSquares(bb, math.floor((W - row) / 2), math.floor(header * 0.86 - sq / 2), sq, g, BLACK)
    end
    local bonus = Logic.bonusFound(g)
    if bonus > 0 then
        local label = _("Bonus") .. " +" .. bonus
        local bpx = header * 0.22
        text(bb, label, W - L.m - textWidth(label, bpx, true), hy, bpx, true, BLACK)
    end

    self:paintGrid(bb)
    self:paintWordList(bb)
end

-- Letters, then a thin black line through every found word (bonus too), shaped like the stroke that found it.
function WordSearchWidget:paintGrid(bb)
    local g, L = self.game, self.layout
    local n, cell = g.n, L.cell
    local px = cell * 0.56
    for rr = 1, n do
        for cc = 1, n do
            local x, y = self:cellCenter(rr, cc)
            textCentered(bb, Logic.letter(g, rr, cc), x, y, px, true, BLACK)
        end
    end
    local r = math.max(2, cell * 0.04)
    for _, w in ipairs(g.words) do self:paintFoundLine(bb, w, r) end
    for _, w in ipairs(g.bonus or {}) do self:paintFoundLine(bb, w, r) end
end

function WordSearchWidget:paintFoundLine(bb, w, r)
    if not w.found then return end
    local L, cell = self.layout, self.layout.cell
    local pts = Logic.strokePoints(w, 0.32)
    for j = 2, #pts do
        capsule(bb, L.gx + pts[j - 1][1] * cell, L.gy + pts[j - 1][2] * cell,
            L.gx + pts[j][1] * cell, L.gy + pts[j][2] * cell, r, BLACK)
    end
end

function WordSearchWidget:paintWordList(bb)
    local g, area = self.game, self.layout.list
    local list = g.words
    if setting("hide_words", false) then
        list = {}
        for _, w in ipairs(g.words) do
            if w.found then list[#list + 1] = w end
        end
        if #list == 0 then return end
    end
    local count = #list
    local px, cols, rows, colw
    for size = math.floor(self.layout.cell * 0.6), 18, -2 do
        local maxw = 0
        for _, w in ipairs(list) do maxw = math.max(maxw, textWidth(w.w, size, true)) end
        colw = maxw + size * 1.6
        cols = math.max(1, math.floor((area.w + size * 1.6) / colw))
        rows = math.ceil(count / cols)
        px = size
        if rows * size * 1.75 <= area.h then break end
    end
    local lh = px * 1.75
    local block_w = cols * colw - px * 1.6
    local x0 = area.x + math.max(0, (area.w - block_w) / 2)
    local y0 = area.y + math.max(0, (area.h - rows * lh) / 2)
    for i, w in ipairs(list) do
        local col, row = math.floor((i - 1) / rows), (i - 1) % rows
        local x, cy = x0 + col * colw, y0 + row * lh + lh / 2
        text(bb, w.w, x, cy, px, true, BLACK)
        if w.found then
            local tw = textWidth(w.w, px, true)
            local tilt = px * 0.14 * (i % 2 == 0 and 1 or -1)
            scribble(bb, x - px * 0.2, cy + tilt, x + tw + px * 0.2, cy - tilt, math.max(2, px * 0.05), px * 0.32, i)
        end
    end
end

-- Win panel: confetti over the board, a card with tiles, time and stars.
function WordSearchWidget:paintWin(bb)
    local W, H = self.dimen.w, self.dimen.h
    local g = self.game
    local rnd = Logic.rng(g.seed or 1)
    for _ = 1, 70 do
        local x, y, s = rnd(W), rnd(H), 6 + rnd(18)
        local kind = rnd(3)
        if kind == 1 then
            bb:paintCircle(x, y, s, BLACK)
        elseif kind == 2 then
            bb:paintRect(x, y, s * 2, s, BLACK)
        else
            bb:paintCircle(x, y, s, BLACK, 4)
        end
    end
    local S = math.min(W, H)
    local pw, ph = math.floor(S * 0.86), math.floor(S * 0.78)
    local px, py = math.floor((W - pw) / 2), math.floor((H - ph) / 2)
    bb:paintRoundedRect(px - 10, py - 10, pw + 20, ph + 20, WHITE, 44)
    bb:paintBorder(px, py, pw, ph, 8, BLACK, 36)
    local t = math.floor(pw / 8.5)
    local y = py + ph * 0.17
    self:paintTiles(bb, "SOLVED", W / 2, y, t)

    local per_word = (g.elapsed or 0) / math.max(1, #g.words)
    local stars = per_word < 20 and 3 or per_word < 40 and 2 or 1
    local ss = math.floor(t * 1.05)
    y = y + t * 0.9
    for i = 1, 3 do
        local icon = IconWidget:new{ icon = i <= stars and "star.full" or "star.empty", width = ss, height = ss }
        icon:paintTo(bb, math.floor(W / 2 + (i - 2) * ss * 1.15 - ss / 2), math.floor(y))
        icon:free()
    end
    y = y + ss + t * 0.45
    textCentered(bb, clock(g.elapsed or 0), W / 2, y, t * 0.75, true)
    y = y + t * 0.8
    textCentered(bb, g.theme .. "  ·  " .. Logic.size(g.size).name .. "  ·  " .. #g.words .. " " .. _("words"),
        W / 2, y, t * 0.36, false, BLACK)
    if g.bonus and #g.bonus > 0 then
        y = y + t * 0.5
        textCentered(bb, _("Bonus") .. " " .. Logic.bonusFound(g) .. " " .. _("of") .. " " .. #g.bonus,
            W / 2, y, t * 0.36, true, BLACK)
    end
    y = y + t * 0.5
    textCentered(bb, g.theme .. " " .. themeFound(setting("themes", {}), g.theme) .. " " .. _("of") .. " "
        .. themeWords(g.theme), W / 2, y, t * 0.36, false, BLACK)

    local bh = math.floor(t * 0.95)
    local bw = math.floor((pw - 3 * t * 0.5) / 2)
    local by = math.floor(py + ph - t * 0.5 - bh)
    local b1 = math.floor(px + t * 0.5)
    local b2 = b1 + bw + math.floor(t * 0.5)
    bb:paintRoundedRect(b1, by, bw, bh, BLACK, math.floor(bh / 2))
    textCentered(bb, _("Play again"), b1 + bw / 2, by + bh / 2, t * 0.4, true, WHITE)
    self:hit(b1, by, bw, bh, function() self:newGame(g.size) end)
    bb:paintBorder(b2, by, bw, bh, 5, BLACK, math.floor(bh / 2))
    textCentered(bb, _("Menu"), b2 + bw / 2, by + bh / 2, t * 0.4, true)
    self:hit(b2, by, bw, bh, function() self:goHome() end)
end

-- State ---------------------------------------------------------------------------------------------

function WordSearchWidget:tick()
    if not self.started then return end
    local now = os.time()
    self.game.elapsed = (self.game.elapsed or 0) + now - self.started
    self.started = now
end

function WordSearchWidget:save()
    if not self.game then return end
    self:tick()
    G_reader_settings:saveSetting(SAVE_KEY, self.game)
end

function WordSearchWidget:startGame()
    self.mode = "game"
    self.layout = self:gameLayout()
    self.started = not self.game.done and os.time() or nil
    UIManager:setDirty(self, "ui")
end

function WordSearchWidget:newGame(size_key)
    local last = self.game and self.game.theme
    self.game = Logic.generate(THEMES, size_key, setting("diagonals", true), os.time(), last,
        setting("bends", false))
    self:save()
    self:startGame()
end

function WordSearchWidget:goHome()
    self:save()
    self.started = nil
    self.mode = "home"
    self.stroke = nil
    UIManager:setDirty(self, "ui")
end

function WordSearchWidget:found(w)
    local g = self.game
    w.found = true
    local seen = G_reader_settings:readSetting("wordsearch_seen") or {}
    if not seen[w.w] then
        seen[w.w] = true
        G_reader_settings:saveSetting("wordsearch_seen", seen)
        G_reader_settings:saveSetting("wordsearch_seen_count", setting("seen_count", 0) + 1)
    end
    local collected = setting("themes", {})
    local theme = collected[g.theme] or {}
    if not theme[w.w] then
        theme[w.w] = true
        collected[g.theme] = theme
        G_reader_settings:saveSetting("wordsearch_themes", collected)
    end
    if Logic.remaining(g) == 0 then
        g.done = true
        self:tick()
        self.started = nil
    end
    self:save()
    -- Disk write after the screen work, so it never delays the line.
    UIManager:scheduleIn(0.3, function() G_reader_settings:flush() end)
end

-- Strokes -------------------------------------------------------------------------------------------
-- The finger draws like a pencil: each move paints a segment straight into the framebuffer and
-- refreshes only that segment with A2, once per input batch. On release the page is re-rendered off
-- screen (the trail gone, a found word crossed out) and only the touched boxes are copied and
-- refreshed with DU, which clears the trail without the grey ghost A2 leaves. No UIManager repaint,
-- no flash.

function WordSearchWidget:strokeActive()
    return self.mode == "game" and self.game and not self.game.done
end

function WordSearchWidget:isOnTop()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget == self
end

-- Copies boxes of a fresh frame to the screen and refreshes each with DU.
function WordSearchWidget:showBoxes(boxes)
    if not self:isOnTop() then
        UIManager:setDirty(self, "ui")
        return
    end
    self:renderFrame()
    for _, box in ipairs(boxes) do
        box = box:intersect(self.dimen)
        if box.w > 0 and box.h > 0 then
            binarize(self.frame, box)
            Screen.bb:blitFrom(self.frame, box.x, box.y, box.x, box.y, box.w, box.h)
            Screen:refreshFast(box.x, box.y, box.w, box.h)
        end
    end
end

local function penBox(x1, y1, x2, y2)
    local pad = PEN + 2
    local x, y = math.floor(math.min(x1, x2)) - pad, math.floor(math.min(y1, y2)) - pad
    return Geom:new{ x = x, y = y, w = math.ceil(math.abs(x2 - x1)) + 2 * pad, h = math.ceil(math.abs(y2 - y1)) + 2 * pad }
end

function WordSearchWidget:pen(x1, y1, x2, y2)
    local s = self.stroke
    if not self:isOnTop() then return end
    capsule(Screen.bb, x1, y1, x2, y2, PEN, BLACK)
    local box = penBox(x1, y1, x2, y2)
    s.box = s.box and s.box:combine(box) or box
    s.dirty = s.dirty and s.dirty:combine(box) or box
    if s.scheduled then return end
    s.scheduled = true
    UIManager:nextTick(function()
        s.scheduled = false
        local d = s.dirty
        s.dirty = nil
        if d and self.stroke == s then
            d = d:intersect(self.dimen)
            Screen:refreshA2(d.x, d.y, d.w, d.h)
        end
    end)
end

-- Wipes the trail of a stroke whose gesture ended without a release event.
function WordSearchWidget:dropStroke()
    local s = self.stroke
    if not s then return end
    self.stroke = nil
    if s.box then self:showBoxes({ s.box }) end
end

function WordSearchWidget:onStrokeStart(pos)
    if not self:strokeActive() then return false end
    self:dropStroke()
    local fx, fy = self:toCells(pos)
    local n = self.game.n
    if fx < 0 or fy < 0 or fx >= n or fy >= n then
        return false
    end
    self.stroke = { sx = fx, sy = fy, x = pos.x, y = pos.y, pts = { { fx, fy } } }
    self:pen(pos.x, pos.y, pos.x, pos.y)
    return true
end

function WordSearchWidget:onStrokeMove(pos)
    local s = self.stroke
    if not s or not pos then return false end
    s.ex, s.ey = self:toCells(pos)
    s.pts[#s.pts + 1] = { s.ex, s.ey }
    self:pen(s.x, s.y, pos.x, pos.y)
    s.x, s.y = pos.x, pos.y
    return true
end

function WordSearchWidget:onStrokeEnd(pos)
    local s = self.stroke
    if not s then return false end
    if pos then s.ex, s.ey = self:toCells(pos) end
    self.stroke = nil
    local boxes = {}
    if s.ex then s.pts[#s.pts + 1] = { s.ex, s.ey } end
    local w = s.ex and Logic.snap(self.game, s.pts)
    local box = s.box
    if w then
        if not w.cells then w.path = Logic.fitStroke(s.pts, w) end
        self:found(w)
        local L = self.layout
        local wb = self:wordBox(w)
        box = box and box:combine(wb) or wb
        if self.game.done then
            UIManager:setDirty(self, "ui")
            return true
        end
        boxes[#boxes + 1] = L.list
        boxes[#boxes + 1] = Geom:new{ x = 0, y = 0, w = self.dimen.w, h = L.header + L.m }
    end
    if box then table.insert(boxes, 1, box) end
    self:showBoxes(boxes)
    return true
end

-- A fast stroke ends as a swipe, which reports where it started plus direction and distance.
local SWIPE_DIRS = {
    north = { 0, -1 }, south = { 0, 1 }, east = { 1, 0 }, west = { -1, 0 },
    northeast = { 0.7071, -0.7071 }, northwest = { -0.7071, -0.7071 },
    southeast = { 0.7071, 0.7071 }, southwest = { -0.7071, 0.7071 },
}

function WordSearchWidget:onSwipe(ges)
    if not self:strokeActive() then return self.mode == "game" end
    if not self.stroke then self:onStrokeStart(ges.pos) end
    local s = self.stroke
    if not s then return true end
    local v = SWIPE_DIRS[ges.direction]
    if v and ges.distance then
        s.ex, s.ey = self:toCells({ x = ges.pos.x + v[1] * ges.distance, y = ges.pos.y + v[2] * ges.distance })
    end
    return self:onStrokeEnd(nil)
end

function WordSearchWidget:onTap(pos)
    self:dropStroke()
    for i = #self.hits, 1, -1 do
        local h = self.hits[i]
        if pos.x >= h.x and pos.x < h.x + h.w and pos.y >= h.y and pos.y < h.y + h.h then
            h.fn()
            return true
        end
    end
    return true
end

function WordSearchWidget:onFlushSettings()
    self:save()
end

function WordSearchWidget:onClose()
    UIManager:close(self, "ui")
    return true
end

function WordSearchWidget:onCloseWidget()
    self:save()
    if self.frame then
        self.frame:free()
        self.frame = nil
    end
end

local WordSearch = WidgetContainer:extend{
    name = "wordsearch",
}

function WordSearch:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the page up by flag, not by a module field: `ink reload` swaps the module.
function WordSearch:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_wordsearch then return w.widget end
    end
    local widget = WordSearchWidget:new{}
    UIManager:show(widget, "ui")
    return widget
end

function WordSearch:addToMainMenu(menu_items)
    menu_items.wordsearch = {
        text = _("Word search"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return WordSearch
