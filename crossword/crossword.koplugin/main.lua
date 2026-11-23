--[[
Crossword: one paper-kit Page. Under the live top bar (crossword mark, puzzle title, undo and clue list
icons, menu at the far right) the grid fills the room left above a one-line clue bar and the kit's letter
keys. Tap a cell to move the cursor, the same cell again (or the clue bar) to turn Across/Down; the bar's
arrows and left/right swipes step through the clues. The clue list and the menu (puzzles, check, reveal,
reset) fold out over the page. Every move repaints and the kit refreshes only the changed cells; opening,
the clue list and a solved puzzle get one full refresh. Overlays live in panels.lua.
]]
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
local Logic = dofile(DIR .. "logic.lua")
local Panels = dofile(DIR .. "panels.lua")

local BLACK, WHITE = Kit.BLACK, Kit.WHITE
-- Where the player's own .ipuz files go: <koreader data dir>/crosswords (created on first open).
local USER_DIR = DataStorage:getDataDir() .. "/crosswords"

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
    self.onSwipe = CrosswordPage.swipe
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

-- Keys at the bottom (up to 60 units a row), the clue bar above them, the grid in the room left, centred.
-- Keys shrink (not under 44 units) only when the grid would get less than about half the width.
function CrosswordPage:computeLayout()
    local k, p = self.kit, self.game.p
    local G, top, sh = k:px(Kit.G), k:px(Kit.TOPBAR), k:px(Kit.SHADOW)
    local W, H = self.dimen.w, self.dimen.h
    local bar_h = k:px(Kit.BUTTON)
    local fixed = top + G + G + bar_h + sh + G + G
    local pitch = k:px(60)
    local want = math.floor((W - 2 * G) * 0.55)
    if H - fixed - 3 * pitch < want then pitch = math.max(k:px(44), math.floor((H - fixed - want) / 3)) end
    local avail_h = H - fixed - 3 * pitch
    local cell = math.floor(math.min((W - 2 * G) / p.w, avail_h / p.h))
    local gw, gh = cell * p.w, cell * p.h
    local gy = top + G
    return {
        cell = cell, gw = gw, gh = gh, gx = math.floor((W - gw) / 2), gy = gy,
        bar_y = gy + gh + G, bar_h = bar_h, keys_top = H - G - 3 * pitch,
    }
end

function CrosswordPage:cellAt(x, y)
    local L, p = self.layout, self.game.p
    local c = math.floor((x - L.gx) / L.cell) + 1
    local r = math.floor((y - L.gy) / L.cell) + 1
    if r < 1 or c < 1 or r > p.h or c > p.w then return nil end
    return (r - 1) * p.w + c
end

-- Painting -------------------------------------------------------------------------------------------

function CrosswordPage:paintTo(bb, x, y)
    self.title = self.message or self.game.p.title
    Page.paintTo(self, bb, x, y)
end

function CrosswordPage:paintBody(bb, top)
    if not self.layout then self.layout = self:computeLayout() end
    self:paintGrid(bb)
    self:paintClueBar(bb)
    Keyboard.paintKeys(self, bb, self.layout.keys_top)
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
    local k, g, L = self.kit, self.game, self.layout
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
    for r = 1, p.h do
        for c = 1, p.w do
            local i = (r - 1) * p.w + c
            local x, y = gx + (c - 1) * cell, gy + (r - 1) * cell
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
                end
                if g.revealed[i] then corner(bb, x, y, cell, math.floor(cell * 0.22), fg) end
                if g.wrong[i] then slash(bb, x + pad, y + pad, cell - 2 * pad, line, fg) end
                -- The cursor: a heavy frame inside the cell, so it never reads as a block beside one.
                if i == g.cursor and not g.done then bb:paintBorder(x, y, cell, cell, frame, BLACK) end
            end
        end
    end
    for n = 1, p.w - 1 do bb:paintRect(gx + n * cell - math.floor(thin / 2), gy, thin, L.gh, BLACK) end
    for n = 1, p.h - 1 do bb:paintRect(gx, gy + n * cell - math.floor(thin / 2), L.gw, thin, BLACK) end
    bb:paintBorder(gx, gy, L.gw, L.gh, line, BLACK)
    self:target({ x = gx, y = gy, w = L.gw, h = L.gh },
        function(tx, ty) Logic.select(g, self:cellAt(tx, ty)) self:moved({}) end,
        function() self:openList() end)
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
    Page.onCloseWidget(self)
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
