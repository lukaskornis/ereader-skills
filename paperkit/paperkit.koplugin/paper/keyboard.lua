-- Keyboard: a paper screen for text input, the kit's replacement for KOReader's InputDialog.
-- Keyboard.ask{ title, icon, hint, text, enter, layer, allow_empty, multiline, choices, onSubmit(text, picked),
-- onCancel() } shows it: the top bar (back = cancel), the field, and big raised keys at the bottom (numbers line,
-- QWERTY with shift, symbols). multiline: the field wraps words, grows to the lines that fit, then scrolls, and the
-- bottom row gets a newline key. choices: rows of options ({ key, label, options = { {id, text} }, value }) in a
-- foldout over the keys behind the bar's adjustments icon or the picks line above the keys; onSubmit gets the
-- picked ids as { [key] = id }. Swipe typing on the letters: a touch that leaves its key draws a trail and types
-- the decoded word (paper/swipe.lua), with the other candidates in a strip on the keys.
-- Each tap repaints through Kit.Input, so only the changed key labels and field pixels refresh, in A2 where black
-- and white. Layouts and editing live in paper/keys.lua.
local GestureRange = require("ui/gesturerange")
local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Keys = require("paper.keys")
local Page = require("paper.page")
local Pen = require("paper.pen")
local Swipe = require("paper.swipe")

local Keyboard = Page:extend{
    edge_swipes = false, -- strokes or swipes are this page's input
    title = "Search",
    hint = "",
    text = "",
    enter = "search", -- the enter key's icon
    layer = nil,      -- "symbols" to start on the symbols layer (addresses)
    allow_empty = false,
    multiline = false,
    learn = false,    -- prose fields: submitted words join the personal swipe list (not codes or addresses)
    secret = false,   -- passwords: the field shows dots, an eye button beside it shows the text; no swipe typing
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
-- Personal swipe words, shared by every keyboard and app.
local SWIPE_KEY = "paper_swipe_words"
-- The word list loads in slices of this much CPU time with a pause between, so taps keep coming through; swipes
-- before it is done decode against the part loaded and the personal words.
local SWIPE_SLICE_S, SWIPE_PAUSE_S = 0.005, 0.02
local swipe_ready, decoder = false, nil
local SWIPE_EVENTS

function Keyboard:init()
    if self.choices then
        self.menu = "adjustments"
        self.picked = {}
        for _, c in ipairs(self.choices) do self.picked[c.key] = c.value end
    end
    Page.init(self)
    self.keys = Keys.new(self.text, self.layer, self.multiline)
    if self.multiline then self.widths, self.widths_n = {}, 0 end
    for name, fn in pairs(SWIPE_EVENTS) do self[name] = fn end
    self.ges_events.MultiSwipe = { GestureRange:new{ ges = "multiswipe", range = self.dimen } }
    self.pen = Pen.new(self, math.max(2, self.kit:px(1.5)))
    if not swipe_ready then
        swipe_ready = true
        Swipe.personal(G_reader_settings:readSetting(SWIPE_KEY) or {})
        local function step()
            if not Swipe.loadSome(SWIPE_SLICE_S) then UIManager:scheduleIn(SWIPE_PAUSE_S, step) end
        end
        UIManager:scheduleIn(SWIPE_PAUSE_S, step)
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
    if self.learn then self:learnWords(text) end
    self:close()
    if self.onSubmit then self.onSubmit(text, self.picked) end
end

function Keyboard:paintBody(bb, top)
    local k = self.kit
    local G = k:px(Kit.G)
    local field_h = k:px(Kit.BUTTON)
    -- With choices, a line right above the keys shows the picks ("Opus · High · Short"); a tap on it opens them.
    local pick_h = self.choices and k:px(Kit.TOUCH) - G or 0
    -- The swipe candidates' strip sits right on the keys; its room is kept so nothing moves when it shows.
    local strip_h = k:px(Kit.TOUCH)
    local keys_top
    if self.multiline then
        -- Keys keep one place while the field grows: room for at least three lines decides their size once.
        local lh = k:lineHeight(LINE_ROLE)
        local pad = math.floor((field_h - lh) / 2)
        local rows = #self.keys:rows()
        local room = self.dimen.h - G - (top + G) - G - pick_h - strip_h - (3 * lh + 2 * pad)
        local pitch = math.min(k:px(60), math.floor(room / rows))
        keys_top = self.dimen.h - G - rows * pitch
        local fit = math.max(1, math.floor((keys_top - strip_h - pick_h - G - (top + G) - 2 * pad) / lh))
        self:paintLines(bb, G, top + G, self.dimen.w - 2 * G, pad, lh, fit)
        self:paintKeys(bb, keys_top)
    else
        self:paintField(bb, G, top + G, self.dimen.w - 2 * G, field_h)
        keys_top = self:paintKeys(bb, top + G + field_h + G + pick_h + strip_h)
    end
    self:paintStrip(bb, keys_top - strip_h, strip_h)
    keys_top = keys_top - strip_h
    if self.choices then self:paintPicks(bb, keys_top, pick_h) end
    if self.choices_open then self:paintChoices(bb, keys_top) end
end

-- The swiped word's candidates in one row of flat cells on top of the keys, the typed one inverted; a tap
-- swaps it in. Only there while the swiped word is still open.
function Keyboard:paintStrip(bb, y, h)
    local s = self.keys.swiped
    if not s then return end
    local k = self.kit
    local G, line, W = k:px(Kit.G), k.line, self.dimen.w
    local n, inset = #s.words, k:px(4)
    local base = y + math.floor(h / 2 + k:px(Kit.SIZES.normal * 0.35))
    bb:paintRect(G, y, W - 2 * G, h, Kit.WHITE)
    for i, word in ipairs(s.words) do
        local x = G + math.floor((i - 1) * (W - 2 * G) / n + 0.5)
        local r = G + math.floor(i * (W - 2 * G) / n + 0.5)
        if i > 1 then bb:paintRect(x, y, line, h, Kit.BLACK) end
        local label = k:fit(Keys.cased(word, s.case), "normal", r - x - 2 * inset)
        k:text(bb, label, "normal", x + math.floor((r - x) / 2), base, "middle")
        if i == s.pick then bb:invertRect(x + line, y + line, r - x - 2 * line, h - line) end
        self:target({ x = x, y = y, w = r - x, h = h }, function() self.keys:pick(i) end)
    end
    bb:paintBorder(G, y, W - 2 * G, h + line, line, Kit.BLACK)
end

-- Words in a prose field's submitted text join the personal swipe list (they rank above the word list from then
-- on). Only alphabetic words (an inner apostrophe allowed): "ab12" or "192.168" teach nothing.
function Keyboard:learnWords(text)
    local learnt = false
    for token in text:gmatch("%S+") do
        local word = token:gsub("^%p+", ""):gsub("%p+$", "")
        if word:match("^%a+'?%a*$") then learnt = Swipe.learn(word:lower()) or learnt end
    end
    if learnt then G_reader_settings:saveSetting(SWIPE_KEY, Swipe.personal()) end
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
-- view. A tap puts the cursor at the nearest gap on the tapped line.
function Keyboard:paintLines(bb, x, y, w, pad, lh, max_lines)
    local k, keys = self.kit, self.keys
    local G = k:px(Kit.G)
    local size = Kit.SIZES[LINE_ROLE]
    local x0, fw = x + G, w - 2 * G
    local n = #keys.chars
    local side = k:px(Kit.BUTTON)
    w = w - side - G
    fw = fw - side - G
    local measure = function(str) return self:measure(str) end
    local lines = Keys.wrap(keys.chars, measure, fw)
    local cl = Keys.lineOf(lines, keys.cursor)
    local rows = math.max(1, math.min(#lines, max_lines))
    local first = Keys.scroll(self.first_line, cl, rows, #lines)
    self.first_line = first
    local h = rows * lh + 2 * pad
    k:box(bb, x, y, w, h)
    self:paintClear(bb, x + w + G, y, side)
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
    self:target({ x = x, y = y, w = w, h = h }, function(tx, ty)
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

-- Clear sits beside the field as a flat icon square (a bare icon is not a button), always in its place; dotted
-- (disabled) while the field is empty.
function Keyboard:paintClear(bb, x, y, side)
    local empty = #self.keys.chars == 0
    local r = self.kit:iconButton(bb, x, y, side, side, "x", false, empty)
    if not empty then self:target(r, function() self.keys:clear() end) end
end

-- The field shows the part of the text around the cursor that fits; a tap puts the cursor at the nearest gap.
function Keyboard:paintField(bb, x, y, w, h)
    local k, keys = self.kit, self.keys
    local G = k:px(Kit.G)
    local right = x + w
    w = w - h - G
    self:paintClear(bb, right - h, y, h)
    if self.secret then
        -- Show/hide sits left of clear: an eye while hidden, a struck eye while shown.
        w = w - h - G
        self:target(k:iconButton(bb, right - 2 * h - G, y, h, h, self.shown and "eye-off" or "eye"),
            function() self.shown = not self.shown end)
    end
    k:box(bb, x, y, w, h)
    local role = "subtitle"
    -- A hidden secret measures and draws a dot per character.
    local slice = Keys.slice
    if self.secret and not self.shown then
        slice = function(_, i, j) return string.rep("\226\128\162", math.max(0, j - i + 1)) end
    end
    local baseline = y + math.floor(h / 2 + k:px(Kit.SIZES[role] * 0.35))
    local x0, fw = x + G, w - 2 * G
    local n = #keys.chars
    local cur = keys.cursor
    local first, last = 1, cur
    while first <= cur and k:textWidth(slice(keys, first, cur), role) > fw do first = first + 1 end
    while last < n and k:textWidth(slice(keys, first, last + 1), role) <= fw do last = last + 1 end
    k:text(bb, slice(keys, first, last), role, x0, baseline)
    local cx = x0 + k:textWidth(slice(keys, first, cur), role)
    local ch = k:px(Kit.SIZES[role] * 1.1)
    bb:paintRect(cx, baseline - k:px(Kit.SIZES[role] * 0.85), k.line, ch, Kit.BLACK)
    if n == 0 and self.hint ~= "" then
        k:text(bb, k:fit(self.hint, "normal", fw - G), "normal", cx + G, baseline)
    end
    self:target({ x = x, y = y, w = w, h = h }, function(tx)
        local best, dist = first - 1, math.huge
        for i = first - 1, last do
            local d = math.abs(x0 + k:textWidth(slice(keys, first, i), role) - tx)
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
    -- Where the letters are, for swipes: key units from the grid's corner.
    self.key_grid = { x = G, y = y0, unit = unit, pitch = pitch, cells = {} }
    for _, row in ipairs(rows) do
        for i, key in ipairs(row) do
            local kx = G + math.floor(key.at * unit + 0.5)
            local kr = G + math.floor((key.at + key.w) * unit + 0.5)
            local x, right = i == 1 and G or kx, i == #row and W - G or kr
            -- The label stays over its column; only the cell stretches.
            bb:paintRect(x, y, right - x, pitch, Kit.WHITE)
            self:paintKey(bb, key, kx, y, kr - kx, pitch)
            if i > 1 then bb:paintRect(x, y, line, pitch, Kit.BLACK) end
            local cell = { x = x, y = y, w = right - x, h = pitch }
            self.key_grid.cells[#self.key_grid.cells + 1] = { r = cell, key = key }
            self:target(cell, function() self:onKey(key, false) end, function() self:onKey(key, true) end)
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

-- Swipe typing ---------------------------------------------------------------------------------------
-- A touch on a letter starts a trace; once the finger leaves that key it is a swipe and the trail shows
-- (paper/pen.lua, A2 straight to the screen). On lift the path is decoded (paper/swipe.lua) and the best word
-- typed; a trace that never left its key, or too short to read, is a tap on that key. Holds keep their meaning
-- until the finger has left the key.

function Keyboard:swipeKey(x, y)
    local grid = self.key_grid
    if not grid or self.secret or self.keys.layer ~= "letters" or self.choices_open or self.card then return end
    for _, c in ipairs(grid.cells) do
        if c.key.kind == "char" and Kit.hit(c.r, x, y) then return c end
    end
end

function Keyboard:traceMove(pos)
    local t = self.trace
    if not t or not pos then return t ~= nil end
    local p = t.pts
    local n = #p
    p[n + 1], p[n + 2] = pos.x, pos.y
    if not t.live and not Kit.hit(t.cell.r, pos.x, pos.y) then
        t.live = true
        for i = 3, n + 1, 2 do self.pen:line(p[i - 2], p[i - 1], p[i], p[i + 1]) end
    elseif t.live then
        self.pen:line(p[n - 1], p[n], pos.x, pos.y)
    end
    return true
end

function Keyboard:traceEnd(pos)
    local t = self.trace
    if not t then return false end
    self:traceMove(pos)
    self.trace = nil
    self.pen:stop()
    local words
    if t.live then
        local grid, pts = self.key_grid, {}
        for i = 1, #t.pts - 1, 2 do
            pts[i], pts[i + 1] = (t.pts[i] - grid.x) / grid.unit, (t.pts[i + 1] - grid.y) / grid.pitch
        end
        decoder = decoder or Swipe.new(self.keys:rows())
        local top = decoder:decode(pts, 3)
        if top then
            words = {}
            for i, w in ipairs(top) do words[i] = w.word end
        end
    end
    if words then
        self.keys:swipe(words)
    else
        self:onKey(t.cell.key, false)
    end
    -- The repaint diffs the trail away and refreshes the field and the strip.
    self:inputRefresh()
    return true
end

SWIPE_EVENTS = {}

function SWIPE_EVENTS:onTouch(arg, ges)
    self.trace = nil
    local cell = self:swipeKey(ges.pos.x, ges.pos.y)
    if cell then self.trace = { cell = cell, pts = { ges.pos.x, ges.pos.y } } end
    return Kit.Input.onTouch(self, arg, ges)
end

function SWIPE_EVENTS:onPan(arg, ges)
    if self:traceMove(ges.pos) then return true end
    return Kit.Input.onPan(self, arg, ges)
end

function SWIPE_EVENTS:onHoldPan(arg, ges)
    if self:traceMove(ges.pos) then return true end
    return Kit.Input.onHoldPan(self, arg, ges)
end

function SWIPE_EVENTS:onPanRelease(arg, ges)
    if self:traceEnd(ges.pos) then return true end
    return Kit.Input.onPanRelease(self, arg, ges)
end

function SWIPE_EVENTS:onHoldRelease(arg, ges)
    if self:traceEnd(ges.pos) then return true end
    return Kit.Input.onHoldRelease(self, arg, ges)
end

-- A fast swipe ends as a swipe (or a multiswipe when it turned): its pans already traced the path. Elsewhere
-- an up or down swipe on a multi-line field scrolls it.
function SWIPE_EVENTS:onSwipe(arg, ges)
    if self:traceEnd(ges.end_pos) then return true end
    if self.multiline and self:swipeLines(ges) then return true end
    return Kit.Input.onSwipe(self, arg, ges)
end

function SWIPE_EVENTS:onMultiSwipe(_, ges)
    self:traceEnd(ges.end_pos)
    return true
end

function SWIPE_EVENTS:onTap(arg, ges)
    self.trace = nil
    return Kit.Input.onTap(self, arg, ges)
end

-- A hold on a still finger types the key's alternate; once the finger has left the key it is a slow swipe.
function SWIPE_EVENTS:onHold(arg, ges)
    if self.trace and self.trace.live then return true end
    self.trace = nil
    return Kit.Input.onHold(self, arg, ges)
end

return Keyboard
