-- Keyboard: a paper screen for text input, the kit's replacement for KOReader's InputDialog.
-- Keyboard.ask{ title, icon, hint, text, enter, layer, allow_empty, multiline, choices, onSubmit(text, picked),
-- onCancel() } shows it: the top bar (back = cancel), the field, and big raised keys at the bottom (numbers line,
-- QWERTY with shift, symbols). multiline: the field wraps words, grows to the lines that fit, then scrolls, and the
-- bottom row gets a newline key. choices: rows of options ({ key, label, options = { {id, text} }, value }) in a
-- foldout over the keys behind the bar's adjustments icon or the picks line above the keys; onSubmit gets the
-- picked ids as { [key] = id }.
-- Each tap repaints through Kit.Input, so only the changed key labels and field pixels refresh, in A2 where black
-- and white. Layouts and editing live in paper/keys.lua.
local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Keys = require("paper.keys")
local Page = require("paper.page")

local Keyboard = Page:extend{
    title = "Search",
    hint = "",
    text = "",
    enter = "search", -- the enter key's icon
    layer = nil,      -- "symbols" to start on the symbols layer (addresses)
    allow_empty = false,
    multiline = false,
    choices = nil,
    onSubmit = nil,
    onCancel = nil,
}

function Keyboard.ask(opts)
    local kb = Keyboard:new(opts)
    UIManager:show(kb, "ui")
    return kb
end

-- Multi-line field text: normal size, like content.
local LINE_ROLE = "normal"

function Keyboard:init()
    if self.choices then
        self.menu = "adjustments"
        self.picked = {}
        for _, c in ipairs(self.choices) do self.picked[c.key] = c.value end
    end
    Page.init(self)
    self.keys = Keys.new(self.text, self.layer, self.multiline)
    if self.multiline then
        self.widths, self.widths_n = {}, 0
        self.onSwipe = function(page, arg, ges) return page:swipeLines(ges) or Kit.Input.onSwipe(page, arg, ges) end
    end
end

function Keyboard:onMenu()
    self.choices_open = not self.choices_open
end

function Keyboard:onBack()
    self:close()
    if self.onCancel then self.onCancel() end
end

function Keyboard:submit()
    local text = self.keys:text()
    if not self.allow_empty and not text:find("%S") then return end
    self:close()
    if self.onSubmit then self.onSubmit(text, self.picked) end
end

function Keyboard:paintBody(bb, top)
    local k = self.kit
    local G = k:px(Kit.G)
    local field_h = k:px(Kit.BUTTON)
    -- With choices, a line right above the keys shows the picks ("Opus · High · Short"); a tap on it opens them.
    local pick_h = self.choices and k:px(Kit.TOUCH) - G or 0
    local keys_top
    if self.multiline then
        -- Keys keep one place while the field grows: room for at least three lines decides their size once.
        local lh = k:lineHeight(LINE_ROLE)
        local pad = math.floor((field_h - lh) / 2)
        local rows = #self.keys:rows()
        local room = self.dimen.h - G - (top + G) - G - pick_h - (3 * lh + 2 * pad)
        local pitch = math.min(k:px(60), math.floor(room / rows))
        keys_top = self.dimen.h - G - rows * pitch
        local fit = math.max(1, math.floor((keys_top - pick_h - G - (top + G) - 2 * pad) / lh))
        self:paintLines(bb, G, top + G, self.dimen.w - 2 * G, pad, lh, fit)
        self:paintKeys(bb, keys_top)
    else
        self:paintField(bb, G, top + G, self.dimen.w - 2 * G, field_h)
        keys_top = self:paintKeys(bb, top + G + field_h + G + pick_h)
    end
    if self.choices then self:paintPicks(bb, keys_top, pick_h) end
    if self.choices_open then self:paintChoices(bb, keys_top) end
end

-- The picks on one line over the keys, in fixed place so a change repaints only this line.
function Keyboard:paintPicks(bb, keys_top, h)
    local k = self.kit
    local G = k:px(Kit.G)
    local parts = {}
    for _, c in ipairs(self.choices) do
        for _, o in ipairs(c.options) do
            if o.id == self.picked[c.key] then table.insert(parts, o.text) end
        end
    end
    local base = keys_top - k:px(8)
    k:text(bb, k:fit(table.concat(parts, " · "), "normal", self.dimen.w - 2 * G), "normal", G, base)
    self:target({ x = 0, y = keys_top - h - G, w = self.dimen.w, h = h + G }, function() self:onMenu() end)
end

-- Word widths, cached: wrapping measures every word on every key.
function Keyboard:measure(str)
    local w = self.widths[str]
    if not w then
        if self.widths_n > 400 then self.widths, self.widths_n = {}, 0 end
        w = self.kit:textWidth(str, LINE_ROLE)
        self.widths[str] = w
        self.widths_n = self.widths_n + 1
    end
    return w
end

-- The multi-line field: wrapped lines, as many as the text needs up to max_lines, scrolled to keep the cursor in
-- view. A tap puts the cursor at the nearest gap on the tapped line; the x icon clears.
function Keyboard:paintLines(bb, x, y, w, pad, lh, max_lines)
    local k, keys = self.kit, self.keys
    local G = k:px(Kit.G)
    local size = Kit.SIZES[LINE_ROLE]
    local x0, fw = x + G, w - 2 * G
    local n = #keys.chars
    local s = k:px(20)
    if n > 0 then fw = fw - s - G end
    local measure = function(str) return self:measure(str) end
    local lines = Keys.wrap(keys.chars, measure, fw)
    local cl = Keys.lineOf(lines, keys.cursor)
    local rows = math.max(1, math.min(#lines, max_lines))
    local first = Keys.scroll(self.first_line, cl, rows, #lines)
    self.first_line = first
    local h = rows * lh + 2 * pad
    k:box(bb, x, y, w, h)
    if n > 0 then
        local clear = { x = x + w - G - s, y = y + pad + math.floor((lh - s) / 2), w = s, h = s }
        k:icon(bb, "x", clear.x, clear.y, s)
        self:target(Kit.grow(clear, k:px(Kit.BUTTON)), function() keys:clear() end)
    end
    local function baseline(r) return y + pad + r * lh + math.floor(lh / 2 + k:px(size * 0.35)) end
    local function at(l, pos) return x0 + measure(keys:slice(lines[l][1], pos)) end
    for r = 0, rows - 1 do
        local l = lines[first + r]
        if l[2] >= l[1] then k:text(bb, keys:slice(l[1], l[2]), LINE_ROLE, x0, baseline(r)) end
    end
    local cx, cy = at(cl, keys.cursor), baseline(cl - first)
    bb:paintRect(cx, cy - k:px(size * 0.85), k.line, k:px(size * 1.1), Kit.BLACK)
    if n == 0 and self.hint ~= "" then
        k:text(bb, k:fit(self.hint, LINE_ROLE, fw - G), LINE_ROLE, cx + G, cy)
    end
    self.field = { r = { x = x, y = y, w = w, h = h }, lines = lines, cursor_line = cl, rows = rows }
    self:target({ x = x, y = y, w = w - (n > 0 and s + 2 * G or 0), h = h }, function(tx, ty)
        local l = math.max(first, math.min(first + rows - 1, first + math.floor((ty - y - pad) / lh)))
        keys:moveTo(Keys.nearest(lines, l, tx, function(pos) return at(l, pos) end))
    end)
end

-- Up and down swipes on the field move the cursor a field's height of lines, which scrolls the text.
function Keyboard:swipeLines(ges)
    local f = self.field
    local dir = ges.direction
    if not (f and (dir == "north" or dir == "south") and Kit.hit(f.r, ges.pos.x, ges.pos.y)) then return false end
    local l = f.cursor_line + (dir == "north" and f.rows or -f.rows)
    l = math.max(1, math.min(#f.lines, l))
    self.keys:moveTo(f.lines[l][1] - 1)
    self:refresh()
    return true
end

-- The choices foldout over the keys, so the text stays in view: a label and a switch per choice, the
-- picked one inverted. It stays open while picking; a tap outside closes it.
function Keyboard:paintChoices(bb, keys_top)
    local k = self.kit
    local G, bh, W, H = k:px(Kit.G), k:px(Kit.BUTTON), self.dimen.w, self.dimen.h
    local row = bh + k:px(Kit.SHADOW) + G
    local x, w = G, W - 2 * G
    local h = #self.choices * row + G
    local y = keys_top
    local noop = function() end
    self:target({ x = 0, y = 0, w = W, h = H }, function() self.choices_open = false end, noop)
    self:target({ x = x, y = y, w = w, h = h }, noop, noop)
    bb:paintRect(0, keys_top, W, H - keys_top, Kit.WHITE)
    k:raised(bb, x, y, w, h)
    local x0 = x + G + k:px(72)
    for i, c in ipairs(self.choices) do
        local ry = y + G + (i - 1) * row
        k:text(bb, c.label, "subtitle", x + G, ry + math.floor(bh / 2 + k:px(Kit.SIZES.subtitle * 0.35)))
        -- The options exclude each other, so each choice is one kit switch.
        local items, chosen = {}, nil
        for j, o in ipairs(c.options) do
            items[j] = { label = o.text }
            if self.picked[c.key] == o.id then chosen = j end
        end
        for j, r in ipairs(k:switch(bb, x0, ry, x + w - G - x0, bh, items, chosen)) do
            self:target(r, function() self.picked[c.key] = c.options[j].id end)
        end
    end
    -- The picks line stays live above the panel; a tap on it closes, like the bar's icon.
    local pick_h = k:px(Kit.TOUCH) - G
    self:target({ x = 0, y = keys_top - pick_h - G, w = W, h = pick_h + G }, function() self.choices_open = false end)
end

-- The field shows the part of the text around the cursor that fits; a tap puts the cursor at the nearest gap.
function Keyboard:paintField(bb, x, y, w, h)
    local k, keys = self.kit, self.keys
    local G = k:px(Kit.G)
    k:box(bb, x, y, w, h)
    local role = "subtitle"
    local baseline = y + math.floor(h / 2 + k:px(Kit.SIZES[role] * 0.35))
    local x0, fw = x + G, w - 2 * G
    local n = #keys.chars
    if n > 0 then
        local s = k:px(20)
        local clear = { x = x + w - G - s, y = y + math.floor((h - s) / 2), w = s, h = s }
        k:icon(bb, "x", clear.x, clear.y, s)
        self:target(Kit.grow(clear, h), function() keys:clear() end)
        fw = fw - s - G
    end
    local cur = keys.cursor
    local first, last = 1, cur
    while first <= cur and k:textWidth(keys:slice(first, cur), role) > fw do first = first + 1 end
    while last < n and k:textWidth(keys:slice(first, last + 1), role) <= fw do last = last + 1 end
    k:text(bb, keys:slice(first, last), role, x0, baseline)
    local cx = x0 + k:textWidth(keys:slice(first, cur), role)
    local ch = k:px(Kit.SIZES[role] * 1.1)
    bb:paintRect(cx, baseline - k:px(Kit.SIZES[role] * 0.85), k.line, ch, Kit.BLACK)
    if n == 0 and self.hint ~= "" then
        k:text(bb, k:fit(self.hint, "normal", fw - G), "normal", cx + G, baseline)
    end
    self:target({ x = x, y = y, w = w - (n > 0 and h or 0), h = h }, function(tx)
        local best, dist = first - 1, math.huge
        for i = first - 1, last do
            local d = math.abs(x0 + k:textWidth(keys:slice(first, i), role) - tx)
            if d < dist then best, dist = i, d end
        end
        keys:moveTo(best)
    end, function() keys:clear() end)
end

-- A key tap (hold = true for a long press). Another page drawing these keys (Crossword) gives its own.
function Keyboard:onKey(key, hold)
    local keys = self.keys
    local result
    if hold then result = keys:hold(key) else result = keys:press(key) end
    if result == "enter" then self:submit() end
end

-- Keys fill the space under the field up to a comfortable height and sit at the bottom, under the thumbs. They are
-- flat cells of one grid, split by thin lines (no raised buttons, no gaps), so each cell is all hit area. A shorter
-- row's end keys stretch to the grid's edges. Another page can draw them too: Keyboard.paintKeys(page, bb, top)
-- with page.keys, page:onKey and page.paintKey = Keyboard.paintKey.
function Keyboard:paintKeys(bb, top)
    local k, keys = self.kit, self.keys
    local G, line = k:px(Kit.G), k.line
    local W, H = self.dimen.w, self.dimen.h
    local rows = keys:rows()
    local pitch = math.min(k:px(60), math.floor((H - G - top) / #rows))
    local unit = (W - 2 * G) / Keys.ROW_UNITS
    local y0 = H - G - #rows * pitch
    local y = y0
    for _, row in ipairs(rows) do
        for i, key in ipairs(row) do
            local kx = G + math.floor(key.at * unit + 0.5)
            local kr = G + math.floor((key.at + key.w) * unit + 0.5)
            local x, right = i == 1 and G or kx, i == #row and W - G or kr
            -- The label stays over its column; only the cell stretches.
            bb:paintRect(x, y, right - x, pitch, Kit.WHITE)
            self:paintKey(bb, key, kx, y, kr - kx, pitch)
            if i > 1 then bb:paintRect(x, y, line, pitch, Kit.BLACK) end
            self:target({ x = x, y = y, w = right - x, h = pitch },
                function() self:onKey(key, false) end, function() self:onKey(key, true) end)
        end
        if y > y0 then bb:paintRect(G, y, W - 2 * G, line, Kit.BLACK) end
        y = y + pitch
    end
    bb:paintBorder(G, y0, W - 2 * G, #rows * pitch, line, Kit.BLACK)
    return y0
end

-- One flat cell: its label or icon centred, a letter's hold alternate small in the top right; shift on inverts it.
local ICONS = { back = "backspace", newline = "corner-down-left" }
function Keyboard:paintKey(bb, key, x, y, w, h)
    local k, keys = self.kit, self.keys
    bb:paintRect(x, y, w, h, Kit.WHITE)
    local kind, mid = key.kind, x + math.floor(w / 2)
    local function label(str, role)
        k:text(bb, str, role, mid, y + math.floor(h / 2 + k:px(Kit.SIZES[role] * 0.35)), "middle")
    end
    local icon = ICONS[kind]
    if kind == "char" then
        label(keys:label(key.ch), "title")
        if key.alt then
            local inset = k:px(5)
            k:text(bb, key.alt, "small", x + w - inset, y + inset + k:px(Kit.SIZES.small * 0.8), "end")
        end
    elseif kind == "layer" then
        label(keys.layer == "letters" and "?123" or "ABC", "subtitle")
    elseif kind == "shift" then
        icon = keys.shift == "lock" and "arrow-big-up-lines" or "arrow-big-up"
    elseif kind == "enter" then
        icon = self.enter
    end
    if icon then
        local s = k:px(24)
        k:icon(bb, icon, mid - math.floor(s / 2), y + math.floor((h - s) / 2), s)
    end
    if kind == "shift" and keys.shift ~= "off" then
        bb:invertRect(x + k.line, y + k.line, w - 2 * k.line, h - 2 * k.line)
    end
end

return Keyboard
