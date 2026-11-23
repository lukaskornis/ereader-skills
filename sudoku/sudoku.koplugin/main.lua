--[[
Sudoku: one paper-kit Page. The board fills the width under the live top bar (the mark is the sudoku grid,
the title the difficulty); under it a raised pad of the nine digits, then the tools: notes, erase, undo
and reveal. The menu at the far right folds out stats, a new game per difficulty, Check and Fill notes.
Tap a cell to select it, then a digit to place it (or note it in notes mode); hold a digit for the other
one, hold a cell for its candidate notes. Every move repaints and the kit refreshes only changed pixels.
]]
local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
-- While a plugin loads, package.path holds only its own folder, so the shared kit is added by hand.
local PLUGINS = DIR:match("^(.*/)[^/]+/$")
if not package.path:find("paperkit.koplugin", 1, true) then
    package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
end
local Kit = require("paper.kit")
local Page = require("paper.page")
local Logic = dofile(DIR .. "logic.lua")

local BLACK, WHITE = Kit.BLACK, Kit.WHITE
local SAVE_KEY = "sudoku_game"
local DIFF_PATTERNS = { easy = "blank", medium = "dots", hard = "hatch" }

local function setting(key, default)
    local v = G_reader_settings:readSetting("sudoku_" .. key)
    if v == nil then return default end
    return v
end

local function clock(seconds)
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local SudokuPage = Page:extend{
    is_sudoku = true,
    icon = "sudoku",
    menu = "dots-vertical",
    title = _("Sudoku"),
}

function SudokuPage:init()
    Page.init(self)
    self.game = Logic.deserialize(G_reader_settings:readSetting(SAVE_KEY))
    if not self.game then self:newGame(setting("diff", "easy")) end
    self.notes_mode = false
    self.layout = self:computeLayout()
    self.faces = {}
    self:resumeClock()
end

-- Layout ---------------------------------------------------------------------------------------------

-- The board takes the full width when the two rows below it still get a touch-sized height; otherwise
-- it shrinks so they do. Spare height sits between board and pad, which is pinned to the bottom.
function SudokuPage:computeLayout()
    local k = self.kit
    local G, top, sh = k:px(Kit.G), k:px(Kit.TOPBAR), k:px(Kit.SHADOW)
    local W, H = self.dimen.w, self.dimen.h
    local fixed = top + 4 * G + 2 * sh
    local row = math.floor((H - fixed - (W - 2 * G)) / 2)
    row = math.max(k:px(Kit.TOUCH), math.min(k:px(56), row))
    local cell = math.floor(math.min(W - 2 * G, H - fixed - 2 * row) / 9)
    local side = cell * 9
    local tools_y = H - G - sh - row
    return {
        cell = cell, side = side, row = row,
        gx = math.floor((W - side) / 2), gy = top + G,
        pad_y = tools_y - G - sh - row, tools_y = tools_y,
    }
end

function SudokuPage:cellAt(x, y)
    local L = self.layout
    local c = math.floor((x - L.gx) / L.cell) + 1
    local r = math.floor((y - L.gy) / L.cell) + 1
    if r < 1 or c < 1 or r > 9 or c > 9 then return nil end
    return (r - 1) * 9 + c
end

-- Painting -------------------------------------------------------------------------------------------

-- Givens in the kit's bold serif, the player's digits in the regular cut: same size, lighter stroke.
function SudokuPage:face(px, given)
    local key = px .. (given and "b" or "r")
    local f = self.faces[key]
    if not f then
        f = Font:getFace(given and "NotoSerif-Bold.ttf" or "NotoSerif-Regular.ttf", px / self.kit.font_scale)
        self.faces[key] = f
    end
    return f
end

function SudokuPage:digit(bb, d, px, given, cx, cy, color)
    local face = self:face(px, given)
    local s = tostring(d)
    local w = RenderText:sizeUtf8Text(0, self.dimen.w, face, s, true, false).x
    RenderText:renderUtf8Text(bb, cx - math.floor(w / 2), cy + math.floor(px * 0.36), face, s, true, false, color)
    return w
end

function SudokuPage:paintTo(bb, x, y)
    local diff = Logic.diff(self.game.diff).name
    self.title = self.message or diff
    Page.paintTo(self, bb, x, y)
end

function SudokuPage:paintBody(bb, top)
    self:paintBoard(bb)
    self:paintPad(bb)
    self:paintTools(bb)
    if self.game.done then self:paintWin(bb) end
    if self.menu_open then self:paintMenu(bb, top) end
end

function SudokuPage:paintBoard(bb)
    local k, g, L = self.kit, self.game, self.layout
    local cell, gx, gy = L.cell, L.gx, L.gy
    local sel = self.selected
    local hl = sel and Logic.value(g, sel) or 0
    local conflicts = Logic.conflicts(g)
    local big = math.floor(cell * 0.62)
    local sub = cell / 3
    local small = math.floor(sub * 0.7)
    local line = k.line
    local thin = math.max(1, math.floor(line / 2))
    local thick = line + thin
    local mark_w = math.floor(cell * 0.46)

    for i = 1, 81 do
        local r, c = Logic.ROW[i], Logic.COL[i]
        local x, y = gx + (c - 1) * cell, gy + (r - 1) * cell
        local cx, cy = x + math.floor(cell / 2), y + math.floor(cell / 2)
        local v = Logic.value(g, i)
        local fg = BLACK
        if i == sel then
            bb:paintRect(x, y, cell, cell, BLACK)
            fg = WHITE
        elseif v ~= 0 and v == hl then
            -- Same digit as the selection: an inner frame, so the digit itself stays plain.
            bb:paintBorder(x + 2 * line, y + 2 * line, cell - 4 * line, cell - 4 * line, line, BLACK)
        end
        if v ~= 0 then
            self:digit(bb, v, big, Logic.isGiven(g, i), cx, cy, fg)
            if conflicts[i] then
                -- A clash in a row, column or box: underlined.
                bb:paintRect(cx - math.floor(mark_w / 2), cy + math.floor(big * 0.36) + line, mark_w, line, fg)
            end
            if self.wrong and self.wrong[i] then
                -- Checked and wrong: struck through.
                bb:paintRect(cx - math.floor(mark_w / 2), cy - math.floor(line / 2), mark_w, line, fg)
            end
        elseif g.notes[i] ~= 0 then
            for d = 1, 9 do
                if Logic.hasNote(g, i, d) then
                    local nx = x + math.floor(((d - 1) % 3 + 0.5) * sub)
                    local ny = y + math.floor((math.floor((d - 1) / 3) + 0.5) * sub)
                    local color = fg
                    if d == hl and i ~= sel then
                        local s = math.floor(sub) - 2 * thin
                        bb:paintRect(nx - math.floor(s / 2), ny - math.floor(s / 2), s, s, BLACK)
                        color = WHITE
                    end
                    self:digit(bb, d, small, false, nx, ny, color)
                end
            end
        end
    end

    -- Thin lines between cells, heavier ones around the boxes and the board.
    for n = 1, 8 do
        if n % 3 ~= 0 then
            bb:paintRect(gx + n * cell - math.floor(thin / 2), gy, thin, L.side, BLACK)
            bb:paintRect(gx, gy + n * cell - math.floor(thin / 2), L.side, thin, BLACK)
        end
    end
    for n = 0, 9, 3 do
        local o = math.min(math.max(0, n * cell - math.floor(thick / 2)), L.side - thick)
        bb:paintRect(gx + o, gy, thick, L.side, BLACK)
        bb:paintRect(gx, gy + o, L.side, thick, BLACK)
    end

    self:target({ x = gx, y = gy, w = L.side, h = L.side },
        function(x, y) self:select(self:cellAt(x, y)) end,
        function(x, y)
            local i = self:cellAt(x, y)
            if not i then return end
            self.selected = i
            self:move(Logic.autoNotes(g, i))
        end)
end

-- The nine digits in one raised frame. In notes mode each digit sits where its note would, small.
function SudokuPage:paintPad(bb)
    local k, g, L = self.kit, self.game, self.layout
    local G = k:px(Kit.G)
    local x, y, w, h = G, L.pad_y, self.dimen.w - 2 * G, L.row
    k:raised(bb, x, y, w, h)
    local cur = self.selected and Logic.value(self.game, self.selected) or 0
    local big = math.floor(h * 0.6)
    for d = 1, 9 do
        local sx = x + math.floor(w * (d - 1) / 9)
        local ex = x + math.floor(w * d / 9)
        if d > 1 then bb:paintRect(sx, y, k.line, h, BLACK) end
        local cx, cy = math.floor((sx + ex) / 2), y + math.floor(h / 2)
        local color = BLACK
        if d == cur then
            bb:paintRect(sx + k.line, y + k.line, ex - sx - (d == 9 and 2 or 1) * k.line, h - 2 * k.line, BLACK)
            color = WHITE
        end
        if self.notes_mode then
            local sub = (h - 2 * k.line) / 3
            self:digit(bb, d, math.floor(sub * 0.85), false,
                cx + math.floor(((d - 1) % 3 - 1) * sub), cy + math.floor((math.floor((d - 1) / 3) - 1) * sub), color)
        else
            self:digit(bb, d, big, true, cx, cy, color)
        end
        -- All nine on the board: the digit is done, a line under it says so.
        if Logic.placed(g, d) >= 9 then
            local mw = math.floor((ex - sx) * 0.4)
            bb:paintRect(cx - math.floor(mw / 2), y + h - 3 * k.line, mw, k.line, color)
        end
        self:target({ x = sx, y = y, w = ex - sx, h = h + k:px(Kit.SHADOW) },
            function() self:input(d, self.notes_mode) end,
            function() self:input(d, not self.notes_mode) end)
    end
end

function SudokuPage:paintTools(bb)
    local k, L = self.kit, self.layout
    local G = k:px(Kit.G)
    local tools = {
        { "pencil", function() self.notes_mode = not self.notes_mode end, self.notes_mode },
        { "eraser", function() if self.selected then self:move(Logic.erase(self.game, self.selected)) end end },
        { "arrow-back-up", function() self:undo() end },
        { "bulb", function() if self.selected then self:reveal() end end },
    }
    local w = math.floor((self.dimen.w - 2 * G - 3 * G) / #tools)
    for n, t in ipairs(tools) do
        local r = k:iconButton(bb, G + (n - 1) * (w + G), L.tools_y, w, L.row, t[1], t[3])
        self:target(r, t[2])
    end
end

-- Stat icon and number on one baseline.
function SudokuPage:stat(bb, icon, value, x, base)
    local k = self.kit
    local s = k:px(20)
    k:icon(bb, icon, x, base - s + k:px(3), s)
    k:text(bb, tostring(value), "subtitle", x + s + k:px(6), base)
end

function SudokuPage:diffSegments(bb, x, y, w)
    local k = self.kit
    local items, chosen = {}, 1
    for i, d in ipairs(Logic.DIFFS) do
        items[i] = { label = d.name, pattern = DIFF_PATTERNS[d.key] }
        if d.key == self.game.diff then chosen = i end
    end
    local h = k:px(Kit.BUTTON + 16)
    local rects = k:segments(bb, x, y, w, h, k:px(20), items, chosen)
    for i, r in ipairs(rects) do
        self:target(r, function() self:newGame(Logic.DIFFS[i].key) end)
    end
    return h
end

-- The foldout under the bar: stats, a new game per difficulty, Check and Fill notes. A tap outside closes it.
function SudokuPage:paintMenu(bb, top)
    local k = self.kit
    local G = k:px(Kit.G)
    local W = self.dimen.w
    local bh = k:px(Kit.BUTTON)
    local h = 2 * G + k:px(20) + 2 * G + k:px(Kit.BUTTON + 16) + 2 * G + bh + k:px(Kit.SHADOW) + 2 * G
    local x, y, w = G, top + G, W - 2 * G
    local noop = function() end
    self:target({ x = 0, y = 0, w = W, h = self.dimen.h }, function() self.menu_open = false end, noop)
    -- Taps inside the panel but off its controls do nothing.
    self:target({ x = x, y = y, w = w, h = h }, noop, noop)
    bb:paintRect(x - G, y - G, w + 2 * G, h + 2 * G, WHITE)
    k:raised(bb, x, y, w, h)
    local inner = w - 2 * G
    local base = y + 2 * G + k:px(20)
    local slot = math.floor(inner / 2)
    local best = setting("best", {})[self.game.diff]
    self:stat(bb, "check", setting("solved", 0), x + G, base)
    self:stat(bb, "star", best and clock(best) or "–", x + G + slot, base)
    local sy = base + 2 * G
    sy = sy + self:diffSegments(bb, x + G, sy, inner) + 2 * G
    local bw = math.floor((inner - G) / 2)
    local r1 = k:button(bb, x + G, sy, bw, bh, _("Check"))
    self:target(r1, function() self.menu_open = false self:check() end)
    local r2 = k:button(bb, x + 2 * G + bw, sy, bw, bh, _("Fill notes"))
    self:target(r2, function() self.menu_open = false self:move(Logic.autoNotes(self.game)) end)
end

function SudokuPage:paintWin(bb)
    local k, g = self.kit, self.game
    local W, H = self.dimen.w, self.dimen.h
    local G = k:px(Kit.G)
    local top = k:px(Kit.TOPBAR)
    -- The finished board stays readable but takes no input; the bar's menu still works.
    self:target({ x = 0, y = top, w = W, h = H - top }, function() end, function() end)
    -- Confetti: paper scraps, seeded by the puzzle so a repaint draws the same ones.
    local rnd = Logic.rng(g.seed or 1)
    for _ = 1, 60 do
        local s = k:px(3 + rnd(5))
        bb:paintRect(rnd(W), top + rnd(H - top), s * (1 + rnd(2)), s, BLACK)
    end
    local seg = k:px(Kit.BUTTON + 16)
    local pw = W - 4 * G
    local ph = 2 * G + k:px(Kit.SIZES.title) + G + k:px(Kit.SIZES.subtitle) + 2 * G + seg + 2 * G
    local px, py = 2 * G, math.floor((H - ph) / 2)
    bb:paintRect(px - G, py - G, pw + 2 * G, ph + 2 * G, WHITE)
    k:box(bb, px, py, pw, ph)
    local mid = math.floor(W / 2)
    local y = py + 2 * G + k:px(Kit.SIZES.title)
    k:text(bb, _("Solved") .. "  " .. clock(g.elapsed or 0), "title", mid, y, "middle")
    y = y + G + k:px(Kit.SIZES.subtitle)
    local sub = Logic.diff(g.diff).name
    if g.record then sub = sub .. " · " .. _("New best!") end
    if g.reveals > 0 then sub = sub .. " · " .. g.reveals .. " " .. _("revealed") end
    k:text(bb, sub, "subtitle", mid, y, "middle")
    self:diffSegments(bb, px + G, y + 2 * G, pw - 2 * G)
end

-- Moves ----------------------------------------------------------------------------------------------

function SudokuPage:select(i)
    if not i then return end
    self.selected = i
end

function SudokuPage:input(d, as_note)
    local g, i = self.game, self.selected
    if not i then return end
    if as_note then
        self:move(Logic.toggleNote(g, i, d))
    elseif g.entry[i] == d then
        self:move(Logic.erase(g, i))
    else
        self:move(Logic.place(g, i, d))
    end
end

function SudokuPage:undo()
    if self.game.done then return end
    local changed = Logic.undo(self.game)
    if #changed > 0 then self.selected = changed[#changed] end
    self:move(changed)
end

function SudokuPage:reveal()
    self:move(Logic.reveal(self.game, self.selected))
end

function SudokuPage:check()
    local g = self.game
    local wrong, any = Logic.wrong(g)
    g.checks = g.checks + 1
    self.wrong = any and wrong or nil
    self.message = any and nil or _("No mistakes")
    self:save()
end

-- After any change: marks from Check and its message go, a win is counted, the save follows.
function SudokuPage:move(changed)
    if #changed == 0 then return end
    self.wrong, self.message = nil, nil
    if self.game.done and self.started then self:finish() end
    if not self.game.done and not self.started then self:resumeClock() end
    self:save()
end

-- State ----------------------------------------------------------------------------------------------

function SudokuPage:tick()
    if not self.started then return end
    local now = os.time()
    self.game.elapsed = (self.game.elapsed or 0) + now - self.started
    self.started = now
end

function SudokuPage:resumeClock()
    self.started = (not self.game.done) and os.time() or nil
end

function SudokuPage:save()
    if not self.game then return end
    self:tick()
    G_reader_settings:saveSetting(SAVE_KEY, Logic.serialize(self.game))
    if not self.flush_due then
        self.flush_due = function() self.flush_due = nil; G_reader_settings:flush() end
        UIManager:scheduleIn(0.3, self.flush_due)
    end
end

function SudokuPage:newGame(diff_key)
    self.game = Logic.new(diff_key, os.time())
    G_reader_settings:saveSetting("sudoku_diff", self.game.diff)
    self.selected, self.wrong, self.message, self.menu_open = nil, nil, nil, false
    self:resumeClock()
    self:save()
end

function SudokuPage:finish()
    local g = self.game
    self:tick()
    self.started = nil
    G_reader_settings:saveSetting("sudoku_solved", setting("solved", 0) + 1)
    if g.reveals > 0 then return end
    local best = setting("best", {})
    if not best[g.diff] or g.elapsed < best[g.diff] then
        best[g.diff] = g.elapsed
        g.record = true
        G_reader_settings:saveSetting("sudoku_best", best)
    end
end

function SudokuPage:onMenu()
    self.menu_open = not self.menu_open
end

function SudokuPage:onFlushSettings()
    self:save()
end

function SudokuPage:onCloseWidget()
    self:save()
    Page.onCloseWidget(self)
end

local Sudoku = WidgetContainer:extend{
    name = "sudoku",
}

function Sudoku:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the page up by flag, not by a module field: `ink reload` swaps the module.
function Sudoku:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_sudoku then return w.widget end
    end
    local page = SudokuPage:new{ kit = Kit.new(DIR .. "icons") }
    UIManager:show(page, "ui")
    return page
end

function Sudoku:addToMainMenu(menu_items)
    menu_items.sudoku = {
        text = _("Sudoku"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return Sudoku
