--[[
Word search: one paper-kit Page (live top bar, kit parts) with two modes, "home" (stats, continue, switches,
board sizes) and "game" (grid, word list, a win card on top when solved). The bar's mark is the word search
icon; in a game its title is the theme and how many words are found.
A stroke draws a pencil trail under the finger (painted straight to the screen, A2, segment boxes only); on
release it snaps to the nearest unfound word (logic.lua), which gets a thin black line through it, and the
kit's diff refresh clears the trail. The board is saved after every find and on close, so home can offer
Continue.
]]
local Device = require("device")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
-- While a plugin loads, package.path holds only its own folder, so the shared kit is added by hand.
local PLUGINS = DIR:match("^(.*/)[^/]+/$")
if not package.path:find("paperkit.koplugin", 1, true) then
    package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
end
local Kit = require("paper.kit")
local Page = require("paper.page")
local Logic = dofile(DIR .. "logic.lua")
local THEMES = dofile(DIR .. "words.lua")

local BLACK, WHITE = Kit.BLACK, Kit.WHITE
local SAVE_KEY = "wordsearch_game"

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

local WordsPage = Page:extend{
    edge_swipes = false, -- strokes or swipes are this page's input
    is_wordsearch = true,
    icon = "wordsearch",
    title = _("Word search"),
}

-- Strokes take the touch, pan and release events off the kit's input mixin while a board is open;
-- everything else (taps on the bar and the buttons) goes to the kit as usual.
local STROKE_EVENTS = {}

function WordsPage:init()
    Page.init(self)
    for name, fn in pairs(STROKE_EVENTS) do self[name] = fn end
    self.game = G_reader_settings:readSetting(SAVE_KEY)
    self.mode = "home"
    self.pen_r = math.max(3, self.kit:px(1.5))
end

-- Layout --------------------------------------------------------------------------------------------

function WordsPage:gameLayout()
    local k = self.kit
    local G, top = k:px(Kit.G), k:px(Kit.TOPBAR)
    local W, H = self.dimen.w, self.dimen.h
    local n = self.game.n
    local L = { n = n }
    if W > H then
        local side = math.min(H - top - 2 * G, math.floor(W * 0.6))
        L.cell = math.floor(side / n)
        L.gx, L.gy = G, top + G
        L.list = { x = L.gx + L.cell * n + 2 * G, y = top + G }
        L.list.w, L.list.h = W - L.list.x - G, H - L.list.y - G
    else
        local side = math.min(W - 2 * G, math.floor((H - top) * 0.64))
        L.cell = math.floor(side / n)
        L.gx, L.gy = math.floor((W - L.cell * n) / 2), top + G
        L.list = { x = G, y = L.gy + L.cell * n + G }
        L.list.w, L.list.h = W - 2 * G, H - L.list.y - G
    end
    return L
end

function WordsPage:toCells(pos)
    local L = self.layout
    return (pos.x - L.gx) / L.cell, (pos.y - L.gy) / L.cell
end

-- Painting ------------------------------------------------------------------------------------------

function WordsPage:paintTo(bb, x, y)
    local g = self.game
    if self.mode == "game" then
        local title = g.theme
        if setting("show_left", true) then
            title = title .. "  " .. (#g.words - Logic.remaining(g)) .. "/" .. #g.words
        end
        local bonus = Logic.bonusFound(g)
        if bonus > 0 then title = title .. "  +" .. bonus end
        self.title = title
    else
        self.title = _("Word search")
    end
    Page.paintTo(self, bb, x, y)
end

function WordsPage:paintBody(bb, top)
    if self.mode == "game" then
        self:paintGrid(bb)
        self:paintWordList(bb)
        if self.game.done then self:paintWin(bb) end
    else
        self:paintHome(bb, top)
    end
end

-- Icon and number on one baseline, in a fixed slot.
function WordsPage:stat(bb, icon, value, x, base)
    local k = self.kit
    local s = k:px(20)
    k:icon(bb, icon, x, base - s + k:px(3), s)
    k:text(bb, tostring(value), "subtitle", x + s + k:px(6), base)
end

-- Square letter tiles in a row, alternating solid and outlined, centred on cx: the app's own mark.
function WordsPage:tiles(bb, word, cx, y, t)
    local k = self.kit
    local gap = math.max(k.line, math.floor(t * 0.12))
    local x = math.floor(cx - (#word * t + (#word - 1) * gap) / 2)
    local size = math.floor(t * 0.62)
    for i = 1, #word do
        local solid = i % 2 == 1
        k:box(bb, x, y, t, t, solid and BLACK or WHITE)
        k:text(bb, word:sub(i, i), size, x + math.floor(t / 2), y + math.floor(t / 2 + size * 0.36), "middle",
            solid and WHITE or BLACK)
        x = x + t + gap
    end
end

function WordsPage:paintHome(bb, top)
    local k = self.kit
    local G = k:px(Kit.G)
    local W, H = self.dimen.w, self.dimen.h
    local y = top + G

    -- What you have built up: words found, puzzles solved, themes collected in full.
    local base = y + k:px(20)
    local slot = math.floor((W - 2 * G) / 3)
    self:stat(bb, "search", setting("seen_count", 0), G, base)
    self:stat(bb, "check", setting("solved", 0), G + slot, base)
    self:stat(bb, "star", themesComplete(setting("themes", {})) .. "/" .. #THEMES, G + 2 * slot, base)
    y = base + 2 * G

    local bh = k:px(Kit.BUTTON + 16)
    local g = self.game
    if g and not g.done then
        local sub = g.theme .. " · " .. Logic.size(g.size).name .. " · "
            .. (#g.words - Logic.remaining(g)) .. " " .. _("of") .. " " .. #g.words
        local r = k:button(bb, G, y, W - 2 * G, bh, _("Continue"), sub)
        self:target(r, function() self:startGame() end)
        y = y + r.h + 2 * G
    end

    local rows = {
        { key = "diagonals", label = _("Diagonal words"), default = true },
        { key = "show_left", label = _("Show progress"), default = true },
        { key = "hide_words", label = _("Hide word list"), default = false },
    }
    for _, row in ipairs(rows) do
        local on = setting(row.key, row.default)
        local tr = k:toggle(bb, W - G - k:px(52), y, on)
        k:text(bb, row.label, "normal", G, y + tr.h - k:px(6))
        self:target({ x = 0, y = y - math.floor(G / 2), w = W, h = tr.h + G }, function()
            G_reader_settings:saveSetting("wordsearch_" .. row.key, not on)
        end)
        y = y + tr.h + G
    end
    y = y + G

    -- Sizes fill the rest: each tile is that board's own grid of dots with one word filled in, its name on a
    -- paper label.
    local sh = k:px(Kit.SHADOW)
    local cw = math.floor((W - 3 * G) / 2)
    local ch = math.floor((H - y - 2 * G - 2 * sh) / 2)
    for i, size in ipairs(Logic.SIZES) do
        local cx = G + ((i - 1) % 2) * (cw + G)
        local cy = y + math.floor((i - 1) / 2) * (ch + sh + G)
        local r = k:raised(bb, cx, cy, cw, ch)
        self:miniGrid(bb, cx, cy, cw, ch, size.n)
        local sub = size.n .. "×" .. size.n .. " · " .. size.words .. " " .. _("words")
        local lw = math.max(k:textWidth(size.name, "subtitle"), k:textWidth(sub, "small")) + 2 * G
        local lh = k:px(Kit.SIZES.subtitle + Kit.SIZES.small + 4) + 2 * G
        local lx, ly = cx + math.floor((cw - lw) / 2), cy + math.floor((ch - lh) / 2)
        k:box(bb, lx, ly, lw, lh)
        local mid = cx + math.floor(cw / 2)
        k:text(bb, size.name, "subtitle", mid, ly + G + k:px(Kit.SIZES.subtitle * 0.8), "middle")
        k:text(bb, sub, "small", mid, ly + lh - G - k:px(Kit.SIZES.small * 0.2), "middle")
        self:target(r, function() self:newGame(size.key) end)
    end
end

-- n x n dots inside a tile, with one diagonal word of solid squares running through it.
function WordsPage:miniGrid(bb, x, y, w, h, n)
    local k = self.kit
    local in_w, in_h = w - 2 * k.line, h - 2 * k.line
    local cell = math.floor(math.min(in_w / n, in_h / n))
    local ox = x + k.line + math.floor((in_w - cell * n) / 2)
    local oy = y + k.line + math.floor((in_h - cell * n) / 2)
    local s = math.max(2, math.floor(cell * 0.7))
    local d = math.max(k.line, math.floor(cell * 0.18))
    local from = math.floor(n * 0.15)
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local px, py = ox + c * cell, oy + r * cell
            if r == c and r >= from and r < n - from then
                bb:paintRect(px + math.floor((cell - s) / 2), py + math.floor((cell - s) / 2), s, s, BLACK)
            else
                bb:paintRect(px + math.floor((cell - d) / 2), py + math.floor((cell - d) / 2), d, d, BLACK)
            end
        end
    end
end

-- Letters, then a thin black line through every found word (bonus too), shaped like the stroke that found it.
function WordsPage:paintGrid(bb)
    local k, g, L = self.kit, self.game, self.layout
    local n, cell = g.n, L.cell
    local size = math.floor(cell * 0.56)
    local drop = math.floor(size * 0.36)
    for rr = 1, n do
        local cy = L.gy + math.floor((rr - 0.5) * cell) + drop
        for cc = 1, n do
            k:text(bb, Logic.letter(g, rr, cc), size, L.gx + math.floor((cc - 0.5) * cell), cy, "middle")
        end
    end
    local r = math.max(2, cell * 0.04)
    for _, w in ipairs(g.words) do self:paintFoundLine(bb, w, r) end
    for _, w in ipairs(g.bonus or {}) do self:paintFoundLine(bb, w, r) end
end

function WordsPage:paintFoundLine(bb, w, r)
    if not w.found then return end
    local L, cell = self.layout, self.layout.cell
    local pts = Logic.strokePoints(w, 0.32)
    for j = 2, #pts do
        capsule(bb, L.gx + pts[j - 1][1] * cell, L.gy + pts[j - 1][2] * cell,
            L.gx + pts[j][1] * cell, L.gy + pts[j][2] * cell, r, BLACK)
    end
end

function WordsPage:paintWordList(bb)
    local k, g, area = self.kit, self.game, self.layout.list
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
    for units = Kit.SIZES.subtitle, Kit.SIZES.small, -1 do
        local size = k:px(units)
        local maxw = 0
        for _, w in ipairs(list) do maxw = math.max(maxw, k:textWidth(w.w, size)) end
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
        local x, cy = math.floor(x0 + col * colw), y0 + row * lh + lh / 2
        local tw = k:text(bb, w.w, px, x, math.floor(cy + px * 0.36))
        if w.found then
            local tilt = px * 0.14 * (i % 2 == 0 and 1 or -1)
            scribble(bb, x - px * 0.2, cy + tilt, x + tw + px * 0.2, cy - tilt, math.max(2, px * 0.05), px * 0.32, i)
        end
    end
end

-- Win card: paper confetti over the board, SOLVED in letter tiles, stars, time, the collection so far.
function WordsPage:paintWin(bb)
    local k, g = self.kit, self.game
    local W, H = self.dimen.w, self.dimen.h
    local G = k:px(Kit.G)
    local top = k:px(Kit.TOPBAR)
    local rnd = Logic.rng(g.seed or 1)
    for _ = 1, 60 do
        local s = k:px(3 + rnd(5))
        bb:paintRect(rnd(W), top + rnd(H - top), s * (1 + rnd(2)), s, BLACK)
    end

    local bh = k:px(Kit.BUTTON + 16)
    local ss = k:px(32)
    local pw = W - 4 * G
    local t = math.min(k:px(40), math.floor((pw - 2 * G) / 7))
    local ph = 2 * G + t + 2 * G + ss + G + k:px(Kit.SIZES.title) + G + k:px(Kit.SIZES.subtitle) + G
        + k:px(Kit.SIZES.small) + 2 * G + bh + k:px(Kit.SHADOW) + 2 * G
    local px, py = 2 * G, math.floor((H - ph) / 2)
    bb:paintRect(px - G, py - G, pw + 2 * G, ph + 2 * G, WHITE)
    k:box(bb, px, py, pw, ph)
    local mid = math.floor(W / 2)

    local y = py + 2 * G
    self:tiles(bb, "SOLVED", mid, y, t)
    y = y + t + 2 * G
    local per_word = (g.elapsed or 0) / math.max(1, #g.words)
    local stars = per_word < 20 and 3 or per_word < 40 and 2 or 1
    local sx = mid - math.floor((3 * ss + 2 * G) / 2)
    for i = 1, 3 do
        k:icon(bb, i <= stars and "star-filled" or "star", sx + (i - 1) * (ss + G), y, ss)
    end
    y = y + ss + G + k:px(Kit.SIZES.title)
    k:text(bb, clock(g.elapsed or 0), "title", mid, y, "middle")
    y = y + G + k:px(Kit.SIZES.subtitle)
    k:text(bb, g.theme .. " · " .. Logic.size(g.size).name .. " · " .. #g.words .. " " .. _("words"), "subtitle",
        mid, y, "middle")
    y = y + G + k:px(Kit.SIZES.small)
    local line = g.theme .. " " .. themeFound(setting("themes", {}), g.theme) .. " " .. _("of") .. " "
        .. themeWords(g.theme)
    if g.bonus and #g.bonus > 0 then
        line = _("Bonus") .. " " .. Logic.bonusFound(g) .. " " .. _("of") .. " " .. #g.bonus .. " · " .. line
    end
    k:text(bb, line, "small", mid, y, "middle")
    y = y + 2 * G

    local bw = math.floor((pw - 3 * G) / 2)
    local r1 = k:button(bb, px + G, y, bw, bh, _("Play again"))
    self:target(r1, function() self:newGame(g.size) end)
    local r2 = k:accent(bb, px + 2 * G + bw, y, bw, bh, _("Menu"))
    self:target(r2, function() self:goHome() end)
end

-- State ---------------------------------------------------------------------------------------------

function WordsPage:tick()
    if not self.started then return end
    local now = os.time()
    self.game.elapsed = (self.game.elapsed or 0) + now - self.started
    self.started = now
end

function WordsPage:save()
    if not self.game then return end
    self:tick()
    G_reader_settings:saveSetting(SAVE_KEY, self.game)
end

-- Disk write after the screen work, so it never delays the line.
function WordsPage:flushSoon()
    if self.flush_due then return end
    self.flush_due = function() self.flush_due = nil; G_reader_settings:flush() end
    UIManager:scheduleIn(0.3, self.flush_due)
end

function WordsPage:startGame()
    self.mode = "game"
    self.layout = self:gameLayout()
    self.started = not self.game.done and os.time() or nil
end

function WordsPage:newGame(size_key)
    local last = self.game and self.game.theme
    self.game = Logic.generate(THEMES, size_key, setting("diagonals", true), os.time(), last)
    self:save()
    self:startGame()
end

function WordsPage:goHome()
    self:save()
    self.started = nil
    self.mode = "home"
    self.stroke = nil
end

function WordsPage:found(w)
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
        G_reader_settings:saveSetting("wordsearch_solved", setting("solved", 0) + 1)
    end
    self:save()
    self:flushSoon()
end

function WordsPage:onBack()
    if self.mode == "game" then self:goHome() else self:close() end
end

function WordsPage:onFlushSettings()
    self:save()
end

function WordsPage:onCloseWidget()
    self:save()
    Page.onCloseWidget(self)
end

-- Strokes -------------------------------------------------------------------------------------------
-- The finger draws like a pencil: each move paints a segment straight into the framebuffer and sends that
-- segment's box to the kit as an A2 refresh, once per input batch. On release the kit repaints the page and
-- refreshes only what changed: the trail gone, a found word crossed out, the list and the bar's count.

function WordsPage:strokeActive()
    return self.mode == "game" and self.game and not self.game.done
end

function WordsPage:isOnTop()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget == self
end

function WordsPage:pen(x1, y1, x2, y2)
    local s = self.stroke
    if not self:isOnTop() then return end
    local r = self.pen_r
    capsule(Screen.bb, x1, y1, x2, y2, r, BLACK)
    local pad = r + 2
    local bx, by = math.floor(math.min(x1, x2)) - pad, math.floor(math.min(y1, y2)) - pad
    local box = { x = bx, y = by, w = math.ceil(math.abs(x2 - x1)) + 2 * pad, h = math.ceil(math.abs(y2 - y1)) + 2 * pad }
    if s.dirty then
        local d = s.dirty
        local x, y = math.min(d.x, box.x), math.min(d.y, box.y)
        box = { x = x, y = y, w = math.max(d.x + d.w, box.x + box.w) - x, h = math.max(d.y + d.h, box.y + box.h) - y }
    end
    s.dirty = box
    if s.scheduled then return end
    s.scheduled = true
    UIManager:nextTick(function()
        s.scheduled = false
        local d = s.dirty
        s.dirty = nil
        if not d or self.stroke ~= s then return end
        local x, y = math.max(0, d.x), math.max(0, d.y)
        local w, h = math.min(self.dimen.w, d.x + d.w) - x, math.min(self.dimen.h, d.y + d.h) - y
        if w > 0 and h > 0 then self:inputSend({ x = x, y = y, w = w, h = h }, "a2") end
    end)
end

-- Wipes the trail of a stroke whose gesture ended without a release event.
function WordsPage:dropStroke()
    if not self.stroke then return end
    self.stroke = nil
    self:refresh()
end

function WordsPage:strokeStart(pos)
    if not self:strokeActive() then return false end
    self:dropStroke()
    local fx, fy = self:toCells(pos)
    local n = self.game.n
    if fx < 0 or fy < 0 or fx >= n or fy >= n then return false end
    self.stroke = { sx = fx, sy = fy, x = pos.x, y = pos.y, pts = { { fx, fy } } }
    self:pen(pos.x, pos.y, pos.x, pos.y)
    return true
end

function WordsPage:strokeMove(pos)
    local s = self.stroke
    if not s or not pos then return false end
    s.ex, s.ey = self:toCells(pos)
    s.pts[#s.pts + 1] = { s.ex, s.ey }
    self:pen(s.x, s.y, pos.x, pos.y)
    s.x, s.y = pos.x, pos.y
    return true
end

function WordsPage:strokeEnd(pos)
    local s = self.stroke
    if not s then return false end
    if pos then s.ex, s.ey = self:toCells(pos) end
    self.stroke = nil
    local w = s.ex and Logic.snap(self.game, s.sx, s.sy, s.ex, s.ey)
    if w then
        if s.ex then s.pts[#s.pts + 1] = { s.ex, s.ey } end
        w.path = Logic.fitStroke(s.pts, w)
        self:found(w)
    end
    self:refresh()
    return true
end

-- A fast stroke ends as a swipe, which reports where it started plus direction and distance.
local SWIPE_DIRS = {
    north = { 0, -1 }, south = { 0, 1 }, east = { 1, 0 }, west = { -1, 0 },
    northeast = { 0.7071, -0.7071 }, northwest = { -0.7071, -0.7071 },
    southeast = { 0.7071, 0.7071 }, southwest = { -0.7071, 0.7071 },
}

function STROKE_EVENTS:onTouch(arg, ges)
    if self:strokeStart(ges.pos) then return true end
    return Kit.Input.onTouch(self, arg, ges)
end

function STROKE_EVENTS:onPan(arg, ges)
    if self:strokeMove(ges.pos) then return true end
    return Kit.Input.onPan(self, arg, ges)
end
STROKE_EVENTS.onHoldPan = STROKE_EVENTS.onPan

function STROKE_EVENTS:onPanRelease(arg, ges)
    if self:strokeEnd(ges.pos) then return true end
    return Kit.Input.onPanRelease(self, arg, ges)
end

function STROKE_EVENTS:onHoldRelease(arg, ges)
    if self:strokeEnd(ges.pos) then return true end
    return Kit.Input.onHoldRelease(self, arg, ges)
end

function STROKE_EVENTS:onSwipe(arg, ges)
    if not self:strokeActive() then return Kit.Input.onSwipe(self, arg, ges) end
    if not self.stroke then self:strokeStart(ges.pos) end
    local s = self.stroke
    if not s then return true end
    local v = SWIPE_DIRS[ges.direction]
    if v and ges.distance then
        s.ex, s.ey = self:toCells({ x = ges.pos.x + v[1] * ges.distance, y = ges.pos.y + v[2] * ges.distance })
    end
    return self:strokeEnd(nil)
end

-- A touch that never moved arrives as a tap: its dot is wiped by the tap's repaint.
function STROKE_EVENTS:onTap(arg, ges)
    local had = self.stroke ~= nil
    self.stroke = nil
    local handled = Kit.Input.onTap(self, arg, ges)
    if had then self:refresh() end
    return handled
end

function STROKE_EVENTS:onHold(arg, ges)
    if self.stroke then return true end
    return Kit.Input.onHold(self, arg, ges)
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
    local page = WordsPage:new{ kit = Kit.new(DIR .. "icons") }
    UIManager:show(page, "ui")
    return page
end

function WordSearch:addToMainMenu(menu_items)
    menu_items.wordsearch = {
        text = _("Word search"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return WordSearch
