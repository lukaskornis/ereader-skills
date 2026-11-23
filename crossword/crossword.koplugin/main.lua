--[[
Crossword: one paper-kit Page. Under the live top bar (crossword mark, puzzle title, undo and clue list
icons, menu at the far right) the grid fills the room left above a one-line clue bar and the kit's letter
keys. Tap a cell to move the cursor, the same cell again (or the clue bar) to turn Across/Down; the bar's
arrows and left/right swipes step through the clues. The clue list and the menu (puzzles, check, reveal,
reset, Pen/Pad) fold out over the page. Every move repaints and the kit refreshes only the changed cells;
opening, the clue list and a solved puzzle get one full refresh. Overlays live in panels.lua.
Pen (the default): letters are written straight onto the cells and read by paper/ink.lua, so the keys go and
the grid gets their room. A letter is read once the pen rests or the next stroke starts in another cell, in the
cell under the middle of its ink, so a word can be written across without pausing. A zigzag erases. Holding a
written cell offers the next best readings; a pick teaches the reader. A grid whose cells would get under about
8 mm shows a window of it that follows the current word.
]]
local Device = require("device")
local GestureRange = require("ui/gesturerange")
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
-- While a plugin loads, package.path holds only its own folder, so the shared kit is added by hand.
local PLUGINS = DIR:match("^(.*/)[^/]+/$")
if not package.path:find("paperkit.koplugin", 1, true) then
    package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
end
local Kit = require("paper.kit")
local Keyboard = require("paper.keyboard")
local Keys = require("paper.keys")
local Page = require("paper.page")
local Ink = require("paper.ink")
local Pen = require("paper.pen")
local Logic = dofile(DIR .. "logic.lua")
local Panels = dofile(DIR .. "panels.lua")

local BLACK, WHITE = Kit.BLACK, Kit.WHITE
-- Where the player's own .ipuz files go: <koreader data dir>/crosswords (created on first open).
local USER_DIR = DataStorage:getDataDir() .. "/crosswords"
-- Personal handwriting samples, shared by every app that reads ink.
local INK_KEY = "paper_ink_samples"
-- A letter of several strokes is read once the pen has rested this long.
local INK_PAUSE_S = 0.45
-- While Pen is on, a move this far (dp) already starts a stroke (KOReader's 35 dp turned short bars into taps).
local PEN_PAN_DP = 10
-- Ink smaller than this share of a cell is a tap, not a stroke.
local TAP_INK = 0.15
-- Cells never get smaller than this (units, about 8 mm): a bigger grid shows a window of itself instead.
local MIN_CELL = 30
local LETTERS = Ink.set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
local PEN_EVENTS = {}

local function setting(key, default)
    local v = G_reader_settings:readSetting("crossword_" .. key)
    if v == nil then return default end
    return v
end

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function ipuzFiles(dir, prefix, out)
    if lfs.attributes(dir, "mode") ~= "directory" then return end
    local names = {}
    for name in lfs.dir(dir) do
        if name:lower():match("%.ipuz$") then names[#names + 1] = name end
    end
    table.sort(names)
    for _, name in ipairs(names) do out[#out + 1] = { id = prefix .. name, path = dir .. "/" .. name } end
end

-- Bundled puzzles first, then the player's own.
local function catalog()
    local list = {}
    ipuzFiles(DIR .. "puzzles", "", list)
    if lfs.attributes(USER_DIR, "mode") ~= "directory" then lfs.mkdir(USER_DIR) end
    ipuzFiles(USER_DIR, "user/", list)
    return list
end

local CrosswordPage = Page:extend{
    edge_swipes = false, -- strokes or swipes are this page's input
    is_crossword = true,
    icon = "crossword",
    menu = "dots-vertical",
    actions = { "arrow-back-up", "list" },
    title = _("Crossword"),
}

function CrosswordPage:init()
    Page.init(self)
    -- The kit mixes its input handlers onto the instance, so these overrides go on the instance too.
    self.inputRefresh = CrosswordPage.refreshScreen
    for name, fn in pairs(PEN_EVENTS) do self[name] = fn end
    self.ges_events.MultiSwipe = { GestureRange:new{ ges = "multiswipe", range = self.dimen } }
    self.input_mode = setting("input", "pen")
    self.pen = Pen.new(self, math.max(2, self.kit:px(1.2)))
    self:penThreshold()
    self.keys = Keys.new("", "puzzle")
    self.paintKey = Keyboard.paintKey
    self.catalog = catalog()
    self:openPuzzle(setting("current") or (self.catalog[1] and self.catalog[1].id))
end

-- Puzzles -------------------------------------------------------------------------------------------

function CrosswordPage:indexOf(id)
    for n, e in ipairs(self.catalog) do
        if e.id == id then return n end
    end
end

-- Opens puzzle id with its saved progress; a file that can't be read is skipped for the next one.
function CrosswordPage:openPuzzle(id)
    local n = self:indexOf(id) or 1
    for _ = 1, #self.catalog do
        local e = self.catalog[n]
        local p, err = Logic.parseIpuz(readFile(e.path), e.id)
        if p then
            p.title = p.title or e.id:gsub("%.ipuz$", "")
            self.game = Logic.deserialize(setting("progress", {})[e.id], p) or Logic.new(p)
            self.index, self.message, self.list_open, self.menu_open = n, nil, false, false
            self:dropInk()
            self.reads, self.unread, self.fix, self.view = {}, nil, nil, { r0 = 0, c0 = 0 }
            G_reader_settings:saveSetting("crossword_current", e.id)
            self.layout = nil
            self:resumeClock()
            return true
        end
        self.message = e.id .. ": " .. tostring(err)
        n = n % #self.catalog + 1
    end
    return false
end

-- The next puzzle in the list (step -1: the one before); "next" skips solved ones while any are left.
function CrosswordPage:stepPuzzle(step, skip_solved)
    self:save()
    local solved, n = setting("solved", {}), self.index
    for _ = 1, #self.catalog do
        n = (n - 1 + step) % #self.catalog + 1
        if not skip_solved or not solved[self.catalog[n].id] then break end
    end
    self:openPuzzle(self.catalog[n].id)
    self.want_full = true
end

-- Layout ---------------------------------------------------------------------------------------------

-- Pad: keys at the bottom (up to 60 units a row), the clue bar above them, the grid in the room left, centred;
-- keys shrink (not under 44 units) only when the grid would get less than about half the width. Pen: no keys,
-- the grid takes their room and the clue bar sits right under it. Cells under MIN_CELL make the grid a window
-- of vr x vc cells (view.r0, view.c0 its top-left offset) that follows the current word.
function CrosswordPage:computeLayout()
    local k, p = self.kit, self.game.p
    local G, top, sh = k:px(Kit.G), k:px(Kit.TOPBAR), k:px(Kit.SHADOW)
    local W, H = self.dimen.w, self.dimen.h
    local bar_h = k:px(Kit.BUTTON)
    local fixed = top + G + G + bar_h + sh + G
    local keys_h = 0
    if self.input_mode ~= "pen" then
        fixed = fixed + G
        local pitch = k:px(60)
        local want = math.floor((W - 2 * G) * 0.55)
        if H - fixed - 3 * pitch < want then pitch = math.max(k:px(44), math.floor((H - fixed - want) / 3)) end
        keys_h = 3 * pitch
    end
    local avail_w, avail_h = W - 2 * G, H - fixed - keys_h
    local cell = math.floor(math.min(avail_w / p.w, avail_h / p.h))
    cell = math.max(cell, math.min(k:px(MIN_CELL), math.floor(math.min(avail_w, avail_h) / 3)))
    local vc, vr = math.min(p.w, math.floor(avail_w / cell)), math.min(p.h, math.floor(avail_h / cell))
    local gw, gh = cell * vc, cell * vr
    local gy = top + G
    local bar_y = gy + gh + G
    return {
        cell = cell, gw = gw, gh = gh, gx = math.floor((W - gw) / 2), gy = gy, vc = vc, vr = vr,
        scroll = vc < p.w or vr < p.h,
        bar_y = bar_y, bar_h = bar_h,
        keys_top = keys_h > 0 and H - G - keys_h or bar_y,
    }
end

-- Keeps the window over the current word (a long word: over the cursor). After pen writing only the cursor
-- has to stay in view, so the window never moves under a word being written.
function CrosswordPage:followView()
    local L, g, v = self.layout, self.game, self.view
    if not L.scroll then v.r0, v.c0 = 0, 0 return end
    local w = g.p.w
    local key = g.cursor .. g.dir
    local cells = { g.cursor }
    local wd = Logic.word(g)
    if key ~= self.view_key and not self.pen_wrote and wd then cells = wd.cells end
    self.view_key, self.pen_wrote = key, nil
    local r0, r1, c0, c1 = math.huge, 0, math.huge, 0
    for _, i in ipairs(cells) do
        local r, c = math.floor((i - 1) / w), (i - 1) % w
        r0, r1, c0, c1 = math.min(r0, r), math.max(r1, r), math.min(c0, c), math.max(c1, c)
    end
    local function fit(o, lo, hi, n, total, cur)
        if hi - lo + 1 > n then lo, hi = cur, cur end
        if lo < o then o = lo elseif hi >= o + n then o = hi - n + 1 end
        return math.max(0, math.min(total - n, o))
    end
    local cr, cc = math.floor((g.cursor - 1) / w), (g.cursor - 1) % w
    v.r0 = fit(v.r0, r0, r1, L.vr, g.p.h, cr)
    v.c0 = fit(v.c0, c0, c1, L.vc, w, cc)
end

function CrosswordPage:cellAt(x, y)
    local L, p, v = self.layout, self.game.p, self.view
    local c = math.floor((x - L.gx) / L.cell)
    local r = math.floor((y - L.gy) / L.cell)
    if r < 0 or c < 0 or r >= L.vr or c >= L.vc then return nil end
    return (r + v.r0) * p.w + c + v.c0 + 1
end

-- Top-left pixel of cell i in the window (it may lie outside).
function CrosswordPage:cellXY(i)
    local L, p, v = self.layout, self.game.p, self.view
    local r, c = math.floor((i - 1) / p.w) - v.r0, (i - 1) % p.w - v.c0
    return L.gx + c * L.cell, L.gy + r * L.cell
end

-- Painting -------------------------------------------------------------------------------------------

function CrosswordPage:paintTo(bb, x, y)
    self.title = self.message or self.game.p.title
    Page.paintTo(self, bb, x, y)
end

function CrosswordPage:paintBody(bb, top)
    if not self.layout then self.layout = self:computeLayout() end
    self:followView()
    self:paintGrid(bb)
    self:paintClueBar(bb)
    if self.input_mode == "pen" then
        self.key_grid = nil
    else
        Keyboard.paintKeys(self, bb, self.layout.keys_top)
    end
    if self.fix then self:paintFix(bb) end
    if self.game.done then Panels.win(self, bb, top) end
    if self.list_open then Panels.clues(self, bb, top) end
    if self.menu_open then Panels.menu(self, bb, top) end
end

-- A diagonal from the bottom-left corner to the top-right one: this cell was checked and is wrong.
local function slash(bb, x, y, s, w, color)
    for t = 0, s - w do bb:paintRect(x + t, y + s - w - t, w, w, color) end
end

-- A small solid triangle in the top-right corner: the letter was revealed.
local function corner(bb, x, y, cell, s, color)
    for j = 0, s - 1 do bb:paintRect(x + cell - s + j, y + j, s - j, 1, color) end
end

function CrosswordPage:paintGrid(bb)
    local k, g, L, v = self.kit, self.game, self.layout, self.view
    local p, cell, gx, gy = g.p, L.cell, L.gx, L.gy
    -- A solved grid drops the cursor and the word highlight.
    local word = not g.done and Logic.word(g)
    local inword = {}
    if word then for _, i in ipairs(word.cells) do inword[i] = true end end
    local letter_px = math.floor(cell * 0.56)
    local num_px = math.max(k:px(9), math.min(k:px(Kit.SIZES.small), math.floor(cell * 0.28)))
    local pad = math.max(k.line, math.floor(cell * 0.06))
    local line = k.line
    local thin = math.max(1, math.floor(line / 2))
    local frame = math.max(2 * line, math.floor(cell * 0.09))
    for r = v.r0 + 1, v.r0 + L.vr do
        for c = v.c0 + 1, v.c0 + L.vc do
            local i = (r - 1) * p.w + c
            local x, y = gx + (c - v.c0 - 1) * cell, gy + (r - v.r0 - 1) * cell
            if Logic.isBlock(g, i) then
                bb:paintRect(x, y, cell, cell, BLACK)
            else
                local fg = BLACK
                if inword[i] and i ~= g.cursor then k:pattern(bb, x, y, cell, cell, "dots") end
                local n = p.numbers[i]
                if n then
                    -- The number sits on a white chip so the word's dots never cut through it.
                    local s = tostring(n)
                    local nw = k:textWidth(s, num_px)
                    if inword[i] then bb:paintRect(x + thin, y + thin, nw + frame + pad, num_px + frame, WHITE) end
                    k:text(bb, s, num_px, x + frame + thin, y + frame + math.floor(num_px * 0.8), nil, fg)
                end
                local e = g.entry[i]
                if e ~= "" then
                    local lp = #e > 1 and math.floor(letter_px * 0.5) or letter_px
                    local base = y + cell - math.floor((cell - lp) / 2) + math.floor(lp * 0.05)
                    if inword[i] and i ~= g.cursor then
                        local lw = k:textWidth(e, lp)
                        bb:paintRect(x + math.floor((cell - lw) / 2) - pad, base - lp, lw + 2 * pad, lp + pad, WHITE)
                    end
                    k:text(bb, e, lp, x + math.floor(cell / 2), base, "middle", fg)
                elseif self.unread == i then
                    -- Ink that read as no letter: a question mark until the next move.
                    local base = y + cell - math.floor((cell - letter_px) / 2)
                    k:text(bb, "?", letter_px, x + math.floor(cell / 2), base, "middle", fg)
                end
                if g.revealed[i] then corner(bb, x, y, cell, math.floor(cell * 0.22), fg) end
                if g.wrong[i] then slash(bb, x + pad, y + pad, cell - 2 * pad, line, fg) end
                -- The cursor: a heavy frame inside the cell, so it never reads as a block beside one.
                if i == g.cursor and not g.done then bb:paintBorder(x, y, cell, cell, frame, BLACK) end
            end
        end
    end
    for n = 1, L.vc - 1 do bb:paintRect(gx + n * cell - math.floor(thin / 2), gy, thin, L.gh, BLACK) end
    for n = 1, L.vr - 1 do bb:paintRect(gx, gy + n * cell - math.floor(thin / 2), L.gw, thin, BLACK) end
    bb:paintBorder(gx, gy, L.gw, L.gh, line, BLACK)
    -- A side with more grid beyond it is dashed: the grid goes on there.
    local dash = math.max(line, math.floor(cell / 4))
    local function dashed(x, y, horizontal, len)
        for t = dash, len - dash, 2 * dash do
            if horizontal then bb:paintRect(x + t, y, dash, line, WHITE) else bb:paintRect(x, y + t, line, dash, WHITE) end
        end
    end
    if v.r0 > 0 then dashed(gx, gy, true, L.gw) end
    if v.r0 + L.vr < p.h then dashed(gx, gy + L.gh - line, true, L.gw) end
    if v.c0 > 0 then dashed(gx, gy, false, L.gh) end
    if v.c0 + L.vc < p.w then dashed(gx + L.gw - line, gy, false, L.gh) end
    self:target({ x = gx, y = gy, w = L.gw, h = L.gh },
        function(tx, ty)
            self.unread = nil
            Logic.select(g, self:cellAt(tx, ty))
            self:moved({})
        end,
        function(tx, ty)
            local i = self:cellAt(tx, ty)
            if self.input_mode == "pen" and i and self.reads[i] then
                self.fix = i
            else
                self:openList()
            end
        end)
end

function CrosswordPage:clueLabel(wd)
    return wd.num .. (wd.dir == "across" and _("A") or _("D"))
end

-- The current clue on one raised bar with an arrow at each end: arrows step through the clues, a tap on the
-- text turns the direction, a hold opens the clue list. A clue too long for one line wraps to two smaller ones.
function CrosswordPage:paintClueBar(bb)
    local k, L, g = self.kit, self.layout, self.game
    local G = k:px(Kit.G)
    local x, y, w, h = G, L.bar_y, self.dimen.w - 2 * G, L.bar_h
    k:raised(bb, x, y, w, h)
    local s = k:px(24)
    local aw = h
    k:icon(bb, "chevron-left", x + math.floor((aw - s) / 2), y + math.floor((h - s) / 2), s)
    k:icon(bb, "chevron-right", x + w - aw + math.floor((aw - s) / 2), y + math.floor((h - s) / 2), s)
    bb:paintRect(x + aw, y, k.line, h, BLACK)
    bb:paintRect(x + w - aw - k.line, y, k.line, h, BLACK)
    local wd = Logic.word(g)
    local tx, tw = x + aw + G, w - 2 * aw - 2 * G
    if wd then
        local label = self:clueLabel(wd)
        local lw = k:text(bb, label, "subtitle", tx, y + math.floor(h / 2 + k:px(Kit.SIZES.subtitle * 0.35)))
        local cx, cw = tx + lw + k:px(8), tw - lw - k:px(8)
        local clue = wd.clue or "…"
        if k:textWidth(clue, "subtitle") <= cw then
            k:text(bb, clue, "subtitle", cx, y + math.floor(h / 2 + k:px(Kit.SIZES.subtitle * 0.35)))
        else
            local lh = k:lineHeight("normal")
            local base = y + math.floor((h - 2 * lh) / 2) + math.floor(lh * 0.8)
            k:wrap(bb, clue, "normal", cx, base, cw, 2)
        end
    end
    local sh = k:px(Kit.SHADOW)
    self:target({ x = x, y = y, w = aw, h = h + sh }, function() self:stepClue(-1) end)
    self:target({ x = x + w - aw, y = y, w = aw, h = h + sh }, function() self:stepClue(1) end)
    self:target({ x = x + aw, y = y, w = w - 2 * aw, h = h + sh },
        function() Logic.toggle(g) self:moved({}) end,
        function() self:openList() end)
end

-- Input ----------------------------------------------------------------------------------------------

function CrosswordPage:onKey(key, hold)
    if self.game.done then return end
    self.unread = nil
    if key.kind == "char" then
        self:moved(Logic.type(self.game, key.ch))
    elseif key.kind == "back" then
        self:moved(Logic.backspace(self.game))
    end
end

function CrosswordPage:stepClue(step)
    Logic.nextClue(self.game, step)
    self:moved({})
end

function CrosswordPage:onAction(i)
    if i == 1 then
        self:moved(Logic.undo(self.game))
    else
        self:openList()
    end
end

function CrosswordPage:openList()
    self.menu_open = false
    self.list_open = not self.list_open
    self.list_offset = nil
    self.want_full = true
end

function CrosswordPage:onMenu()
    self.list_open = false
    self.menu_open = not self.menu_open
end

-- Left and right swipes step through the clues; up and down scroll a long clue list.
function CrosswordPage:swipe(arg, ges)
    local d = ges.direction
    if self.list_open then
        if d == "north" or d == "south" then Panels.scroll(self, d == "north" and 1 or -1) end
        return true
    end
    if self.menu_open or self.game.done then return Kit.Input.onSwipe(self, arg, ges) end
    if d == "west" then self:stepClue(1) elseif d == "east" then self:stepClue(-1)
    else return Kit.Input.onSwipe(self, arg, ges) end
    self:inputRefresh()
    return true
end

-- One full refresh when a panel opens or closes or a puzzle changes; otherwise the kit's changed-pixel refresh.
function CrosswordPage:refreshScreen(h)
    if self.want_full then
        self.want_full = nil
        if self.closed then return end
        UIManager:setDirty(self, "full")
        return
    end
    return Kit.Input.inputRefresh(self, h)
end

-- After any move: the check message goes, a fresh solve is counted (full refresh), the save follows.
function CrosswordPage:moved(changed)
    if #changed > 0 then self.message = nil end
    if self.game.done and self.started then self:finish() end
    if not self.game.done and not self.started then self:resumeClock() end
    if #changed > 0 then self:save() end
end

function CrosswordPage:check(scope)
    local n = Logic.check(self.game, scope)
    self.menu_open = false
    if n > 0 then
        self.message = n == 1 and _("1 wrong") or n .. " " .. _("wrong")
    elseif scope == "puzzle" and not Logic.full(self.game) then
        self.message = _("No mistakes so far")
    else
        self.message = _("No mistakes")
    end
end

function CrosswordPage:reveal(scope)
    self.menu_open = false
    self:moved(Logic.reveal(self.game, scope))
end

function CrosswordPage:reset()
    self.menu_open = false
    self.game.elapsed = 0
    self:moved(Logic.reset(self.game))
    self:resumeClock()
    self.want_full = true
end

-- State ----------------------------------------------------------------------------------------------

function CrosswordPage:tick()
    if not self.started then return end
    local now = os.time()
    self.game.elapsed = (self.game.elapsed or 0) + now - self.started
    self.started = now
end

function CrosswordPage:resumeClock()
    self.started = (not self.game.done) and os.time() or nil
end

function CrosswordPage:finish()
    self:tick()
    self.started = nil
    local g = self.game
    local solved = setting("solved", {})
    if not solved[g.p.id] then
        solved[g.p.id] = g.elapsed
        G_reader_settings:saveSetting("crossword_solved", solved)
    end
    self.want_full = true
end

function CrosswordPage:save()
    if not self.game then return end
    self:tick()
    local progress = setting("progress", {})
    progress[self.game.p.id] = Logic.serialize(self.game)
    G_reader_settings:saveSetting("crossword_progress", progress)
    if not self.flush_due then
        self.flush_due = function() self.flush_due = nil; G_reader_settings:flush() end
        UIManager:scheduleIn(0.3, self.flush_due)
    end
end

function CrosswordPage:onShow()
    Page.onShow(self)
    UIManager:setDirty(self, "full")
end

function CrosswordPage:onFlushSettings()
    self:save()
end

function CrosswordPage:onCloseWidget()
    self:save()
    self:dropInk()
    Page.onCloseWidget(self)
    self:penThreshold()
end

-- Pen ------------------------------------------------------------------------------------------------
-- Touch starts a stroke on the grid, pans extend it (ink painted straight to the screen by Pen), and the
-- release adds it to the letter being written. The letter is read once the pen rests INK_PAUSE_S (one scheduled
-- task, re-armed by each stroke) or when the next stroke starts in another cell, clear of the ink so far, so a
-- word written across without pauses splits into one letter per cell. The repaint after the read diffs the
-- ink away and shows the letter.

function CrosswordPage:recognizer()
    if not self.rec then
        self.rec = Ink.new{ templates = Ink.letters(), labels = LETTERS,
            samples = G_reader_settings:readSetting(INK_KEY) }
    end
    return self.rec
end

-- KOReader starts a pan only after PAN_THRESHOLD; Pen lowers it so short strokes aren't taps.
function CrosswordPage:penThreshold()
    local gd = Device.input and Device.input.gesture_detector
    if not gd then return end
    local want = self.input_mode == "pen" and not self.closed
    if want and not self.pan_default then
        self.pan_default = gd.PAN_THRESHOLD
        gd.PAN_THRESHOLD = Device.screen:scaleByDPI(PEN_PAN_DP)
    elseif not want and self.pan_default then
        gd.PAN_THRESHOLD = self.pan_default
        self.pan_default = nil
    end
end

function CrosswordPage:setInput(mode)
    self.menu_open = false
    if mode == self.input_mode then return end
    self:dropInk()
    self.input_mode = mode
    G_reader_settings:saveSetting("crossword_input", mode)
    self.layout = nil
    self.reads, self.unread, self.fix = {}, nil, nil
    self:penThreshold()
    self.want_full = true
end

function CrosswordPage:penActive()
    return self.input_mode == "pen" and self.layout and not self.game.done and not self.menu_open
        and not self.list_open and not self.card and not self.fix
end

function CrosswordPage:onGrid(x, y)
    local L = self.layout
    return x >= L.gx and y >= L.gy and x < L.gx + L.gw and y < L.gy + L.gh
end

-- The cell under the middle of the ink: strokes may spill over the cell's borders.
function CrosswordPage:inkCell(strokes)
    local x0, y0, x1, y1 = Ink.bounds(strokes)
    local L = self.layout
    local cx = math.max(L.gx, math.min(L.gx + L.gw - 1, (x0 + x1) / 2))
    local cy = math.max(L.gy, math.min(L.gy + L.gh - 1, (y0 + y1) / 2))
    return self:cellAt(cx, cy), x0, y0, x1, y1
end

function CrosswordPage:dropInk()
    if self.ink and self.ink.due then UIManager:unschedule(self.ink.due) end
    self.ink, self.stroke = nil, nil
    if self.pen then self.pen:stop() end
end

function CrosswordPage:strokeStart(pos)
    if not self:penActive() or not self:onGrid(pos.x, pos.y) then return false end
    local ink = self.ink
    if ink then
        if ink.due then UIManager:unschedule(ink.due); ink.due = nil end
        -- A stroke that starts in another cell, clear of the ink so far, begins the next letter.
        local i, x0, y0, x1, y1 = self:inkCell(ink.strokes)
        local m = self.layout.cell / 8
        local inside = pos.x >= x0 - m and pos.x <= x1 + m and pos.y >= y0 - m and pos.y <= y1 + m
        if self:cellAt(pos.x, pos.y) ~= i and not inside then self:finishInk(true) end
    end
    self.stroke = { pos.x, pos.y }
    self.pen:line(pos.x, pos.y, pos.x, pos.y)
    return true
end

function CrosswordPage:strokeMove(pos)
    local s = self.stroke
    if not s or not pos then return s ~= nil end
    local n = #s
    s[n + 1], s[n + 2] = pos.x, pos.y
    self.pen:line(s[n - 1], s[n], pos.x, pos.y)
    return true
end

function CrosswordPage:strokeEnd(pos)
    local s = self.stroke
    if not s then return false end
    self:strokeMove(pos)
    self.stroke = nil
    local x0, y0, x1, y1 = Ink.bounds({ s })
    if not self.ink and math.max(x1 - x0, y1 - y0) < self.layout.cell * TAP_INK then
        -- Barely moved: a tap that jittered past the lowered pan threshold.
        self.pen:stop()
        Kit.Input.onTap(self, nil, { pos = { x = s[1], y = s[2] } })
        return true
    end
    local ink = self.ink or { strokes = {} }
    self.ink = ink
    table.insert(ink.strokes, s)
    ink.due = function() ink.due = nil; self:finishInk() end
    UIManager:scheduleIn(INK_PAUSE_S, ink.due)
    return true
end

-- quiet: the next letter is already being written, so the repaint waits for it (the ink stays on screen and
-- the letter shows with the next repaint) unless this one was the last.
function CrosswordPage:finishInk(quiet)
    local ink = self.ink
    if not ink then return end
    self:dropInk()
    local i = self:inkCell(ink.strokes)
    if i then self:readInk(i, ink.strokes) end
    if not quiet then self:refresh() end
end

-- Writes what the ink says: a zigzag erases every cell under it, a letter goes in cell i, and ink that reads
-- as nothing leaves a question mark. Every read is kept until the next puzzle, for corrections.
function CrosswordPage:readInk(i, strokes)
    local g = self.game
    self.unread = nil
    self.pen_wrote = true
    if Ink.isScribble(strokes, Ink.SCRIBBLE_TURNS_LETTERS) then
        local x0, y0, x1, y1 = Ink.bounds(strokes)
        local L, cells, seen = self.layout, {}, {}
        local h = L.cell / 2
        for y = y0, y1, h do
            for x = x0, x1, h do
                local c = self:cellAt(x, y)
                if c and not seen[c] then seen[c] = true table.insert(cells, c) end
            end
        end
        for _, c in ipairs(cells) do self.reads[c] = nil end
        Logic.write(g, i, g.entry[i])
        self:moved(Logic.erase(g, cells))
        return
    end
    if Logic.isBlock(g, i) then return end
    local r = self:recognizer():recognize(strokes, nil, 6)
    self.reads[i] = { strokes = strokes, ranked = r.ranked, label = r.label }
    if not r.label then
        Logic.write(g, i, g.entry[i])
        self.unread = i
        self:moved({})
        return
    end
    self:moved(Logic.write(g, i, r.label))
end

-- The other readings of a written cell, best first, in a panel by its row; a pick replaces the letter and
-- keeps the ink as a personal sample, so the next one like it reads right.
function CrosswordPage:paintFix(bb)
    local k, L, i = self.kit, self.layout, self.fix
    local read = self.reads[i]
    if not read then self.fix = nil return end
    local G, W, H = k:px(Kit.G), self.dimen.w, self.dimen.h
    local bh, sh = k:px(Kit.BUTTON), k:px(Kit.SHADOW)
    local h = 2 * G + bh
    local _, cy = self:cellXY(i)
    local y = cy + L.cell + G
    if y + h + sh + G > H then y = cy - G - h - sh end
    local noop = function() end
    self:target({ x = 0, y = 0, w = W, h = H }, function() self.fix = nil end, noop)
    self:target({ x = G, y = y, w = W - 2 * G, h = h + sh }, noop, noop)
    bb:paintRect(0, y - G, W, h + sh + 2 * G, WHITE)
    k:raised(bb, G, y, W - 2 * G, h)
    local picks = {}
    for _, label in ipairs(read.ranked) do
        if label ~= read.label then table.insert(picks, label) end
    end
    local slots = 5
    local sw = math.floor((W - 4 * G - (slots - 1) * G) / slots)
    for n, label in ipairs(picks) do
        if n > slots then break end
        local r = k:accent(bb, 2 * G + (n - 1) * (sw + G), y + G, sw, bh, label)
        self:target(r, function() self:correct(i, label) end)
    end
end

function CrosswordPage:correct(i, letter)
    local read = self.reads[i]
    self.fix = nil
    if not read then return end
    self.reads[i] = nil
    local rec = self:recognizer()
    rec:add(letter, read.strokes)
    G_reader_settings:saveSetting(INK_KEY, rec:samples())
    self.pen_wrote = true
    self:moved(Logic.write(self.game, i, letter))
end

function PEN_EVENTS:onTouch(arg, ges)
    if self:strokeStart(ges.pos) then return true end
    return Kit.Input.onTouch(self, arg, ges)
end

function PEN_EVENTS:onPan(arg, ges)
    if self:strokeMove(ges.pos) then return true end
    return Kit.Input.onPan(self, arg, ges)
end
PEN_EVENTS.onHoldPan = PEN_EVENTS.onPan

function PEN_EVENTS:onPanRelease(arg, ges)
    if self:strokeEnd(ges.pos) then return true end
    return Kit.Input.onPanRelease(self, arg, ges)
end

function PEN_EVENTS:onHoldRelease(arg, ges)
    if self:strokeEnd(ges.pos) then return true end
    return Kit.Input.onHoldRelease(self, arg, ges)
end

-- A fast stroke ends as a swipe (or a multiswipe when it turned): its pans already traced the path. Other
-- swipes step through the clues.
function PEN_EVENTS:onSwipe(arg, ges)
    if self:strokeEnd(ges.end_pos) then return true end
    return CrosswordPage.swipe(self, arg, ges)
end

function PEN_EVENTS:onMultiSwipe(_, ges)
    self:strokeEnd(ges.end_pos)
    return true
end

-- A touch that never moved arrives as a tap: a letter in progress is read first, then the tap moves the cursor.
function PEN_EVENTS:onTap(arg, ges)
    self.stroke = nil
    self.pen:stop()
    if self.ink then self:finishInk() end
    return Kit.Input.onTap(self, arg, ges)
end

-- A hold on a still finger keeps its meaning (the readings of a written cell, or the clue list); once the
-- finger has moved it is a slow stroke.
function PEN_EVENTS:onHold(arg, ges)
    if self.stroke and #self.stroke > 2 then return true end
    self.stroke = nil
    self.pen:stop()
    if self.ink then self:finishInk() end
    return Kit.Input.onHold(self, arg, ges)
end

local Crossword = WidgetContainer:extend{
    name = "crossword",
}

function Crossword:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the page up by flag, not by a module field: `ink reload` swaps the module.
function Crossword:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_crossword then return w.widget end
    end
    local page = CrosswordPage:new{ kit = Kit.new(DIR .. "icons") }
    if not page.game then
        page:onCloseWidget()
        return nil
    end
    UIManager:show(page, "full")
    return page
end

function Crossword:addToMainMenu(menu_items)
    menu_items.crossword = {
        text = _("Crossword"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return Crossword
