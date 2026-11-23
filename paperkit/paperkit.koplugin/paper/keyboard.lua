-- Keyboard: a paper screen for one line of input, the kit's replacement for KOReader's InputDialog.
-- Keyboard.ask{ title, icon, hint, text, enter, allow_empty, onSubmit(text), onCancel() } shows it: the top bar
-- (back = cancel), the field, and big raised keys at the bottom (numbers line, QWERTY with shift, symbols).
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
    allow_empty = false,
    onSubmit = nil,
    onCancel = nil,
}

function Keyboard.ask(opts)
    local kb = Keyboard:new(opts)
    UIManager:show(kb, "ui")
    return kb
end

function Keyboard:init()
    Page.init(self)
    self.keys = Keys.new(self.text)
end

function Keyboard:onBack()
    self:close()
    if self.onCancel then self.onCancel() end
end

function Keyboard:submit()
    local text = self.keys:text()
    if not self.allow_empty and not text:find("%S") then return end
    self:close()
    if self.onSubmit then self.onSubmit(text) end
end

function Keyboard:paintBody(bb, top)
    local k = self.kit
    local G = k:px(Kit.G)
    local field_h = k:px(Kit.BUTTON)
    self:paintField(bb, G, top + G, self.dimen.w - 2 * G, field_h)
    self:paintKeys(bb, top + G + field_h + G)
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

-- Keys fill the space under the field up to a comfortable height and sit at the bottom, under the thumbs.
-- Another page can draw them too: Keyboard.paintKeys(page, bb, top) with page.keys, page:onKey and
-- page.paintKey = Keyboard.paintKey.
function Keyboard:paintKeys(bb, top)
    local k, keys = self.kit, self.keys
    local G, shadow, gap = k:px(Kit.G), k:px(Kit.SHADOW), k:px(Kit.SHADOW)
    local W, H = self.dimen.w, self.dimen.h
    local rows = keys:rows()
    local pitch = math.min(k:px(60), math.floor((H - G - top) / #rows))
    local key_h = pitch - shadow - gap
    local unit = (W - 2 * G + gap) / Keys.ROW_UNITS
    local y = H - G - #rows * pitch + gap
    for _, row in ipairs(rows) do
        for _, key in ipairs(row) do
            local x = G + math.floor(key.at * unit + 0.5)
            local w = math.floor((key.at + key.w) * unit + 0.5) - gap - (x - G)
            self:paintKey(bb, key, x, y, w, key_h)
            local hit = { x = x - math.floor(gap / 2), y = y - math.floor(gap / 2), w = w + gap, h = pitch }
            self:target(hit, function() self:onKey(key, false) end, function() self:onKey(key, true) end)
        end
        y = y + pitch
    end
end

local ICONS = { back = "backspace" }
function Keyboard:paintKey(bb, key, x, y, w, h)
    local k, keys = self.kit, self.keys
    k:raised(bb, x, y, w, h)
    local kind, mid = key.kind, x + math.floor(w / 2)
    local function label(str, role)
        k:text(bb, str, role, mid, y + math.floor(h / 2 + k:px(Kit.SIZES[role] * 0.35)), "middle")
    end
    local icon = ICONS[kind]
    if kind == "char" then
        label(keys:label(key.ch), "title")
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
