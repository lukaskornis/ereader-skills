--[[
Pen: a live ink trail under the finger for a Page (Kit.Input mixed in). Each move paints a round-ended segment
straight into the screen and sends the batch's box as one A2 refresh on the next tick, so drawing never waits
for a repaint. The trail is not part of the page: the next Kit.Input repaint diffs it away (refreshing only
those pixels), so a page wipes its ink just by refreshing.

    local Pen = require("paper.pen")
    local pen = Pen.new(page, radius)
    pen:line(x1, y1, x2, y2)   -- while the finger moves
    pen:stop()                 -- drop a pending batch (before the page repaints)
]]
local Device = require("device")
local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Screen = Device.screen

local Pen = {}
Pen.__index = Pen

-- x' range where a * x' lies in [lo, hi]; a == 0 means all or nothing.
local function solve(a, lo, hi)
    if a == 0 then
        if lo <= 0 and hi >= 0 then return -math.huge, math.huge end
        return math.huge, -math.huge
    end
    if a > 0 then return lo / a, hi / a end
    return hi / a, lo / a
end

-- A round-ended segment, filled one row at a time from the stadium's span on that row (per-pixel circles
-- were far too slow on the reader).
function Pen.capsule(bb, x1, y1, x2, y2, r, color)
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

function Pen.new(page, r)
    assert(page and page.inputSend, "Pen needs a page with Kit.Input")
    return setmetatable({ page = page, r = r }, Pen)
end

local function onTop(page)
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget == page
end

function Pen:line(x1, y1, x2, y2)
    local page = self.page
    if page.closed or not onTop(page) then return end
    local r = self.r
    Pen.capsule(Screen.bb, x1, y1, x2, y2, r, Kit.BLACK)
    local pad = r + 2
    local box = { x = math.floor(math.min(x1, x2)) - pad, y = math.floor(math.min(y1, y2)) - pad }
    box.w = math.ceil(math.abs(x2 - x1)) + 2 * pad
    box.h = math.ceil(math.abs(y2 - y1)) + 2 * pad
    local d = self.dirty
    if d then
        local x, y = math.min(d.x, box.x), math.min(d.y, box.y)
        box = { x = x, y = y, w = math.max(d.x + d.w, box.x + box.w) - x, h = math.max(d.y + d.h, box.y + box.h) - y }
    end
    self.dirty = box
    if self.due then return end
    self.due = function()
        self.due = nil
        local b = self.dirty
        self.dirty = nil
        if not b or page.closed then return end
        local x, y = math.max(0, b.x), math.max(0, b.y)
        local w, h = math.min(page.dimen.w, b.x + b.w) - x, math.min(page.dimen.h, b.y + b.h) - y
        if w > 0 and h > 0 then page:inputSend({ x = x, y = y, w = w, h = h }, "a2") end
    end
    UIManager:nextTick(self.due)
end

function Pen:stop()
    if self.due then UIManager:unschedule(self.due) end
    self.due, self.dirty = nil, nil
end

return Pen
