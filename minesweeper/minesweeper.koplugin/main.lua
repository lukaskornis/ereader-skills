--[[
Minesweeper: one paper-kit Page (live top bar, kit parts) with two modes, "home" (stats, continue,
difficulty, size, no-guess switch) and "game" (board, win card on top). The bar's mark is the mine; in a
game its title is the mines left and its actions are the dig/flag mode and the hint (undo and new game
after a mine). Tap digs, hold flags, tapping a number clears around it. Every move repaints and the kit
refreshes only the changed pixels. No live clock, so an idle board never refreshes.
]]
local Blitbuffer = require("ffi/blitbuffer")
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
local SAVE_KEY = "minesweeper_game"
local DIFF_PATTERNS = { easy = "blank", normal = "dots", hard = "hatch" }

local function setting(key, default)
    local v = G_reader_settings:readSetting("minesweeper_" .. key)
    if v == nil then return default end
    return v
end

local function clock(seconds)
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local MinesPage = Page:extend{
    is_minesweeper = true,
    icon = "bomb",
    title = _("Mines"),
}

function MinesPage:init()
    Page.init(self)
    self.game = G_reader_settings:readSetting(SAVE_KEY)
    self.mode = "home"
    self.flagging = false
end

-- Layout ---------------------------------------------------------------------------------------------

function MinesPage:gameLayout()
    local k, g = self.kit, self.game
    local G, top = k:px(Kit.G), k:px(Kit.TOPBAR)
    local W, H = self.dimen.w, self.dimen.h
    local cell = math.floor(math.min((W - 2 * G) / g.cols, (H - top - 2 * G) / g.rows))
    local bw, bh = cell * g.cols, cell * g.rows
    return {
        cell = cell,
        gx = math.floor((W - bw) / 2),
        gy = top + G + math.floor((H - top - 2 * G - bh) / 2),
    }
end

function MinesPage:cellBox(i)
    local L = self.layout
    local r, c = Logic.rc(self.game, i)
    return { x = L.gx + (c - 1) * L.cell, y = L.gy + (r - 1) * L.cell, w = L.cell, h = L.cell }
end

function MinesPage:cellAt(x, y)
    local L, g = self.layout, self.game
    local c = math.floor((x - L.gx) / L.cell) + 1
    local r = math.floor((y - L.gy) / L.cell) + 1
    if r < 1 or c < 1 or r > g.rows or c > g.cols then return nil end
    return Logic.index(g, r, c)
end

-- Painting -------------------------------------------------------------------------------------------

function MinesPage:paintTo(bb, x, y)
    local g = self.game
    if self.mode == "game" then
        self.title = tostring(g.mines - Logic.flags(g))
        if g.boom then
            self.actions = { "refresh", "restore" }
        elseif g.bomb and not g.done then
            self.actions = { self.flagging and "flag" or "shovel", "bulb" }
        else
            self.actions = { self.flagging and "flag" or "shovel" }
        end
    else
        self.title, self.actions = _("Mines"), nil
    end
    Page.paintTo(self, bb, x, y)
end

function MinesPage:paintBody(bb, top)
    if self.mode == "game" then
        self:paintBoard(bb)
        if self.game.done then self:paintWin(bb) end
    else
        self:paintHome(bb, top)
    end
end

-- Icon and number on one baseline, in a fixed slot.
function MinesPage:stat(bb, icon, value, x, base)
    local k = self.kit
    local s = k:px(20)
    k:icon(bb, icon, x, base - s + k:px(3), s)
    k:text(bb, tostring(value), "subtitle", x + s + k:px(6), base)
end

function MinesPage:paintHome(bb, top)
    local k = self.kit
    local G = k:px(Kit.G)
    local W = self.dimen.w
    local y = top + G

    -- What you have built up: boards cleared, current streak, mines defused.
    local base = y + k:px(20)
    local slot = math.floor((W - 2 * G) / 3)
    self:stat(bb, "check", setting("wins", 0), G, base)
    self:stat(bb, "flame", setting("streak", 0), G + slot, base)
    self:stat(bb, "bomb", setting("defused", 0), G + 2 * slot, base)
    y = base + 2 * G

    local bh = k:px(Kit.BUTTON + 16)
    local g = self.game
    if g and not g.done and g.bomb then
        local sub = Logic.diff(g.diff).name .. " · " .. Logic.size(g.size).name .. " · "
            .. (g.mines - Logic.flags(g)) .. " " .. _("left")
        local r = k:button(bb, G, y, W - 2 * G, bh, g.boom and _("Try again") or _("Continue"), sub)
        self:target(r, function() self:startGame() end)
        y = y + r.h + 2 * G
    end

    local diff = setting("diff", "normal")
    local items, chosen = {}, 1
    for i, d in ipairs(Logic.DIFFS) do
        items[i] = { label = d.name, pattern = DIFF_PATTERNS[d.key] }
        if d.key == diff then chosen = i end
    end
    local rects = k:segments(bb, G, y, W - 2 * G, bh, k:px(20), items, chosen)
    for i, r in ipairs(rects) do
        self:target(r, function() G_reader_settings:saveSetting("minesweeper_diff", Logic.DIFFS[i].key) end)
    end
    y = y + bh + 2 * G

    local on = setting("logical", true)
    local tr = k:toggle(bb, W - G - k:px(52), y, on)
    k:text(bb, _("No guessing"), "normal", G, y + tr.h - k:px(6))
    self:target({ x = 0, y = y - G, w = W, h = tr.h + 2 * G }, function()
        G_reader_settings:saveSetting("minesweeper_logical", not on)
    end)
    y = y + tr.h + 2 * G

    -- Sizes fill the rest: each tile is that board's own hidden cells, its name on a paper label.
    local best = setting("best", {})
    local sh = k:px(Kit.SHADOW)
    local cw = math.floor((W - 3 * G) / 2)
    local ch = math.floor((self.dimen.h - y - 2 * G - 2 * sh) / 2)
    for i, size in ipairs(Logic.SIZES) do
        local cx = G + ((i - 1) % 2) * (cw + G)
        local cy = y + math.floor((i - 1) / 2) * (ch + sh + G)
        local r = k:raised(bb, cx, cy, cw, ch)
        local in_w, in_h = cw - 2 * k.line, ch - 2 * k.line
        local cell = math.floor(math.min(in_w / size.cols, in_h / size.rows))
        local gap = math.max(1, math.floor(cell * 0.07))
        local hatch = self:hatchTile(cell - 2 * gap)
        local ox = cx + k.line + math.floor((in_w - cell * size.cols) / 2)
        local oy = cy + k.line + math.floor((in_h - cell * size.rows) / 2)
        for row = 0, size.rows - 1 do
            for col = 0, size.cols - 1 do
                bb:blitFrom(hatch, ox + col * cell + gap, oy + row * cell + gap, 0, 0, cell - 2 * gap, cell - 2 * gap)
            end
        end
        local b = best[size.key .. "_" .. diff]
        local sub = b and (_("Best") .. " " .. clock(b)) or (size.cols .. "×" .. size.rows)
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

-- One hatched tile (45° lines on white), built once per cell size and blitted for every hidden cell:
-- per-row hatching for a whole board was hundreds of thousands of paintRect calls.
function MinesPage:hatchTile(side)
    self.hatches = self.hatches or {}
    if self.hatches[side] then return self.hatches[side] end
    local tile = Blitbuffer.new(side, side, Blitbuffer.TYPE_BB8)
    tile:fill(WHITE)
    local w = self.kit.line
    local step = math.max(3 * w, math.floor(side * 0.32 + 0.5))
    for y = 0, side - 1 do
        for x = (step - y % step) % step, side - 1, step do
            tile:paintRect(x, y, math.min(w, side - x), 1, BLACK)
        end
    end
    self.hatches[side] = tile
    return tile
end

function MinesPage:paintBoard(bb)
    local k, g, L = self.kit, self.game, self.layout
    local cell = L.cell
    local gap = math.max(2, math.floor(cell * 0.07))
    local side = cell - 2 * gap
    local lost = g.boom ~= nil
    local hatch = self:hatchTile(side)
    local role = cell >= k:px(34) and "title" or (cell >= k:px(24) and "subtitle" or "normal")
    local digit_drop = math.floor(k:px(Kit.SIZES[role]) * 0.36)
    local is = math.floor(cell * 0.7)
    local io = math.floor((cell - is) / 2)

    -- Dots along every grid line; tiles cover them, so they show in the gaps and the open area.
    local dot = k.line
    local step = cell / 5
    for r = 0, g.rows do
        local y = math.floor(L.gy + r * cell - dot / 2)
        for n = 0, g.cols * 5 do
            bb:paintRect(math.floor(L.gx + n * step - dot / 2), y, dot, dot, BLACK)
        end
    end
    for c = 0, g.cols do
        local x = math.floor(L.gx + c * cell - dot / 2)
        for n = 0, g.rows * 5 do
            bb:paintRect(x, math.floor(L.gy + n * step - dot / 2), dot, dot, BLACK)
        end
    end

    for i = 1, g.rows * g.cols do
        local b = self:cellBox(i)
        local s = Logic.cell(g, i)
        local is_mine = g.bomb and g.bomb[i]
        if s == "o" and i == g.boom then
            -- Icons carry alpha, so the exploded mine is drawn black on white, then inverted.
            k:icon(bb, "bomb", b.x + io, b.y + io, is)
            bb:invertRect(b.x + gap, b.y + gap, side, side)
        elseif s == "o" then
            local n = Logic.count(g, i)
            if n > 0 then k:text(bb, tostring(n), role, b.x + math.floor(cell / 2), b.y + math.floor(cell / 2) + digit_drop, "middle") end
        elseif lost and is_mine and s ~= "f" then
            k:icon(bb, "bomb", b.x + io, b.y + io, is)
        elseif s == "f" then
            k:icon(bb, "flag-filled", b.x + io, b.y + io, is)
            if lost and not is_mine then k:icon(bb, "x", b.x + gap, b.y + gap, side) end
        else
            bb:blitFrom(hatch, b.x + gap, b.y + gap, 0, 0, side, side)
            if i == g.hint then
                local o, ins = math.floor(side * 0.3), math.floor(side * 0.4)
                bb:paintRect(b.x + gap + o - k.line, b.y + gap + o - k.line, side - 2 * o + 2 * k.line, side - 2 * o + 2 * k.line, WHITE)
                bb:paintRect(b.x + gap + ins, b.y + gap + ins, side - 2 * ins, side - 2 * ins, BLACK)
            end
        end
    end
    self:target({ x = L.gx, y = L.gy, w = cell * g.cols, h = cell * g.rows },
        function(x, y) self:act(x, y, self.flagging) end,
        -- Hold always marks or unmarks, whatever the mode says.
        function(x, y) self:act(x, y, true) end)
end

function MinesPage:paintWin(bb)
    local k, g = self.kit, self.game
    local W, H = self.dimen.w, self.dimen.h
    local G = k:px(Kit.G)
    local top = k:px(Kit.TOPBAR)
    -- Confetti: paper scraps, seeded by the board so a repaint draws the same ones.
    local rnd = Logic.rng(g.seed or 1)
    for _ = 1, 60 do
        local s = k:px(3 + rnd(5))
        bb:paintRect(rnd(W), top + rnd(H - top), s * (1 + rnd(2)), s, BLACK)
    end

    local bh = k:px(Kit.BUTTON + 16)
    local ss = k:px(32)
    local pw = W - 4 * G
    local ph = 2 * G + ss + G + k:px(Kit.SIZES.title) + G + k:px(Kit.SIZES.subtitle) + G
        + k:px(Kit.SIZES.small) + 2 * G + bh + k:px(Kit.SHADOW) + 2 * G
    local px, py = 2 * G, math.floor((H - ph) / 2)
    bb:paintRect(px - G, py - G, pw + 2 * G, ph + 2 * G, WHITE)
    k:box(bb, px, py, pw, ph)
    local mid = math.floor(W / 2)

    local y = py + 2 * G
    local stars = Logic.stars(g)
    local sx = mid - math.floor((3 * ss + 2 * G) / 2)
    for i = 1, 3 do
        k:icon(bb, i <= stars and "star-filled" or "star", sx + (i - 1) * (ss + G), y, ss)
    end
    y = y + ss + G + k:px(Kit.SIZES.title)
    k:text(bb, _("Cleared") .. "  " .. clock(g.elapsed or 0), "title", mid, y, "middle")
    y = y + G + k:px(Kit.SIZES.subtitle)
    k:text(bb, Logic.diff(g.diff).name .. " · " .. Logic.size(g.size).name, "subtitle", mid, y, "middle")
    y = y + G + k:px(Kit.SIZES.small)
    if g.record then k:text(bb, _("New best!"), "small", mid, y, "middle") end
    y = y + 2 * G

    local bw = math.floor((pw - 3 * G) / 2)
    local r1 = k:button(bb, px + G, y, bw, bh, _("Play again"))
    self:target(r1, function() self:newGame(g.size) end)
    local r2 = k:button(bb, px + 2 * G + bw, y, bw, bh, _("Menu"))
    self:target(r2, function() self:goHome() end)
end

-- State ----------------------------------------------------------------------------------------------

function MinesPage:tick()
    if not self.started then return end
    local now = os.time()
    self.game.elapsed = (self.game.elapsed or 0) + now - self.started
    self.started = now
end

function MinesPage:save()
    if not self.game then return end
    self:tick()
    G_reader_settings:saveSetting(SAVE_KEY, self.game)
    if not self.flush_due then
        self.flush_due = function() self.flush_due = nil; G_reader_settings:flush() end
        UIManager:scheduleIn(0.3, self.flush_due)
    end
end

function MinesPage:startGame()
    self.mode = "game"
    self.layout = self:gameLayout()
    self:resumeClock()
end

function MinesPage:resumeClock()
    local g = self.game
    self.started = (g.bomb and not g.done and not g.boom) and os.time() or nil
end

function MinesPage:newGame(size_key)
    self.game = Logic.new(size_key, setting("diff", "normal"), os.time())
    self.flagging = false
    self:save()
    self:startGame()
end

function MinesPage:goHome()
    self:save()
    self.started = nil
    self.mode = "home"
end

function MinesPage:finish()
    local g = self.game
    self:tick()
    self.started = nil
    if g.done then
        local key = g.size .. "_" .. g.diff
        local best = setting("best", {})
        if not best[key] or g.elapsed < best[key] then
            best[key] = g.elapsed
            g.record = true
            G_reader_settings:saveSetting("minesweeper_best", best)
        end
        G_reader_settings:saveSetting("minesweeper_wins", setting("wins", 0) + 1)
        G_reader_settings:saveSetting("minesweeper_streak", setting("streak", 0) + 1)
        G_reader_settings:saveSetting("minesweeper_defused", setting("defused", 0) + g.mines)
    else
        G_reader_settings:saveSetting("minesweeper_streak", 0)
    end
end

-- Applies a move; the tap's repaint then refreshes only what changed.
function MinesPage:move(changed, force)
    local g = self.game
    if #changed == 0 and not force then return end
    if g.hint and Logic.cell(g, g.hint) ~= "h" then g.hint = nil end
    if g.done or g.boom then
        if self.started then self:finish() end
    elseif not self.started and g.bomb then
        self:resumeClock()
    end
    self:save()
end

function MinesPage:hint()
    local g = self.game
    local i = Logic.hint(g)
    if not i then return end
    g.hints = g.hints + 1
    g.hint = i
    self:move({ i })
end

function MinesPage:act(x, y, flagging)
    local g = self.game
    if g.done then return end
    local i = self:cellAt(x, y)
    if not i then return end
    local s = Logic.cell(g, i)
    if s == "o" then
        self:move(Logic.chord(g, i))
    elseif flagging then
        self:move(Logic.flag(g, i))
    elseif s == "h" then
        self:move(Logic.dig(g, i, setting("logical", true)))
    end
end

function MinesPage:onAction(i)
    if self.mode ~= "game" then return end
    local g = self.game
    if g.boom then
        if i == 1 then self:newGame(g.size) else self:move(Logic.undo(g), true) end
    elseif i == 1 then
        self.flagging = not self.flagging
    else
        self:hint()
    end
end

function MinesPage:onBack()
    if self.mode == "game" then self:goHome() else self:close() end
end

function MinesPage:onFlushSettings()
    self:save()
end

function MinesPage:onCloseWidget()
    self:save()
    for _, tile in pairs(self.hatches or {}) do tile:free() end
    self.hatches = nil
    Page.onCloseWidget(self)
end

local Minesweeper = WidgetContainer:extend{
    name = "minesweeper",
}

function Minesweeper:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the page up by flag, not by a module field: `ink reload` swaps the module.
function Minesweeper:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_minesweeper then return w.widget end
    end
    local page = MinesPage:new{ kit = Kit.new(DIR .. "icons") }
    UIManager:show(page, "ui")
    return page
end

function Minesweeper:addToMainMenu(menu_items)
    menu_items.minesweeper = {
        text = _("Minesweeper"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return Minesweeper
