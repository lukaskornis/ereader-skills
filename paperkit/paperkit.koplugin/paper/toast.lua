-- Toast.show(text, opts): a raised paper card dropped from under the top bar, centred (KOReader's InfoMessage and
-- small ButtonDialogs replaced). Text wraps in normal size; "\n" breaks a line (blank lines drop). opts:
--   timeout   seconds until it closes by itself
--   sticky    stays through input (progress that ends in a result); otherwise any input closes it and still goes
--             through to the screen below (a KOReader toast)
--   buttons   { { label, fn }, ... }: accent buttons in a row under the text; the card is then modal: a button
--             closes it and runs fn, a tap outside only closes it (onClose runs either way)
-- t:set(text, timeout) repaints it in place (Shelf's send progress); t:close() closes it.
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Page = require("paper.page")
local Screen = Device.screen

local Toast = InputContainer:extend{
    text = "",
    timeout = nil,
    sticky = false,
    buttons = nil,
    onClose = nil,
}

function Toast.show(text, opts)
    opts = opts or {}
    local t = Toast:new{ text = text, timeout = opts.timeout, sticky = opts.sticky, buttons = opts.buttons,
        onClose = opts.onClose }
    UIManager:show(t, "ui")
    return t
end

-- Words greedily into lines no wider than w; a word wider than w keeps its own line (drawCard cuts it).
function Toast.wrap(k, text, w)
    local lines = {}
    for para in (text .. "\n"):gmatch("(.-)\n") do
        local line = ""
        for word in para:gmatch("%S+") do
            local try = line == "" and word or line .. " " .. word
            if line ~= "" and k:textWidth(try, "normal") > w then
                lines[#lines + 1] = line
                line = word
            else
                line = try
            end
        end
        if line ~= "" then lines[#lines + 1] = line end
    end
    return lines
end

function Toast:init()
    self.kit = Kit.new()
    self.toast = not self.buttons
    self.modal = self.buttons ~= nil
    self:layout()
    if self.buttons then
        local whole = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = whole } } }
    end
end

function Toast:layout()
    local k = self.kit
    local G, W = k:px(Kit.G), Screen:getWidth()
    self.lines = {}
    local widest = 0
    for _, line in ipairs(Toast.wrap(k, self.text, W - 4 * G)) do
        self.lines[#self.lines + 1] = { line, "normal" }
        widest = math.max(widest, k:textWidth(line, "normal"))
    end
    if self.buttons then
        local row = {}
        for i, b in ipairs(self.buttons) do
            row[i] = { b[1], function() self:close() b[2]() end }
            widest = math.max(widest, #self.buttons * (k:textWidth(b[1], "subtitle") + 3 * G))
        end
        self.lines[#self.lines + 1] = { buttons = row }
    end
    local _, h = Page.cardSize(k, self.lines, W)
    local w = math.min(W - 2 * G, math.max(k:px(Kit.TOUCH) * 3, widest + 2 * G))
    local old = self.dimen
    self.card = { x = math.floor((W - w) / 2), y = k:px(Kit.TOPBAR) - k.line, w = w, h = h }
    -- A white margin of G at the sides and below keeps the screen's content off the card.
    self.dimen = Geom:new{ x = self.card.x - G, y = self.card.y + k.line, w = w + 2 * G, h = h + G - k.line }
    return old
end

function Toast:paintTo(bb)
    local c = self.card
    bb:paintRect(self.dimen.x, self.dimen.y, self.dimen.w, self.dimen.h, Kit.WHITE)
    self.hits = Page.drawCard(self.kit, bb, c.x, c.y, c.w, c.h, self.lines)
end

function Toast:set(text, timeout)
    if self.closed then return end
    self.text = text
    local old = self:layout()
    self:schedule(timeout)
    if old and (old.w > self.dimen.w or old.h > self.dimen.h) then
        -- Shrank: the screen below repaints the uncovered strip.
        UIManager:setDirty("all", "ui", old)
    else
        UIManager:setDirty(self, "ui", self.dimen)
    end
end

function Toast:schedule(timeout)
    if self.due then UIManager:unschedule(self.due); self.due = nil end
    if not timeout then return end
    self.due = function() self.due = nil self:close() end
    UIManager:scheduleIn(timeout, self.due)
end

function Toast:onShow()
    self:schedule(self.timeout)
    UIManager:setDirty(self, "ui", self.dimen)
    return true
end

function Toast:close()
    if self.closed then return end
    self.closed = true
    UIManager:close(self, "ui", self.dimen)
end

function Toast:onCloseWidget()
    self.closed = true
    if self.due then UIManager:unschedule(self.due); self.due = nil end
    if self.onClose then self.onClose() end
end

function Toast:onTap(_, ges)
    for _, t in ipairs(self.hits or {}) do
        if t.tap and Kit.hit(t.r, ges.pos.x, ges.pos.y) then
            t.tap(ges.pos.x, ges.pos.y)
            return true
        end
    end
    if not Kit.hit(self.card, ges.pos.x, ges.pos.y) then self:close() end
    return true
end

-- A toast goes away on any input and lets the input through to the screen below.
function Toast:onGesture(ev)
    if self.toast then
        if not self.sticky then self:close() end
        return false
    end
    return InputContainer.onGesture(self, ev)
end

return Toast
