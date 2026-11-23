-- Page: the full-screen base every paper screen extends. Paints white, the live top bar, then paintBody.
-- The bar stays true without polling: the clock repaints at each minute boundary (one scheduled task),
-- Wi-Fi and battery repaint on KOReader's network and charging events, and a tap on Wi-Fi toggles it.
-- A subclass sets title (icon, a mark before it; actions, icon names for the bar), overrides paintBody(bb, top) and adds its
-- tap targets there with target(); onBack closes by default, onAction(i) gets the bar's action taps.
local Device = require("device")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Screen = Device.screen

local Page = InputContainer:extend{
    covers_fullscreen = true,
    title = "",
    icon = nil,
    actions = nil,
    menu = nil,
    kit = nil,
}

function Page:init()
    self.kit = self.kit or Kit.new()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    Kit.Input.mix(self, self.kit)
    self.ges_events = Kit.Input.events(self.dimen)
    self.hits = {}
end

function Page:target(r, tap, hold)
    table.insert(self.hits, { r = r, tap = tap, hold = hold })
end

function Page:paintBody(bb, top) end

function Page:paintTo(bb, x, y)
    self.hits = {}
    local k = self.kit
    bb:paintRect(0, 0, self.dimen.w, self.dimen.h, k.WHITE)
    local bar = k:topBar(bb, self.title, self.actions, { icon = self.icon, menu = self.menu })
    self.bar = bar
    self:target(bar.back, function() self:onBack() end)
    self:target(bar.wifi, function() self:toggleWifi() end)
    if bar.menu then self:target(bar.menu, function() self:onMenu() end) end
    for i, r in ipairs(bar.actions) do self:target(r, function() self:onAction(i) end) end
    self:paintBody(bb, k:px(Kit.TOPBAR))
end

-- An action menu over the page (a hold's more options, a confirm): a raised panel G in from the sides, its top at y,
-- with a title line and one row of text buttons { {label, fn} }. Paint it last; a tap outside calls on_outside.
-- Returns the panel's height, so a caller can place it above a row instead (actionsHeight first).
function Page:actionsHeight()
    local k = self.kit
    return 2 * k:px(Kit.G) + 2 * k:px(Kit.BUTTON) + k:px(Kit.SHADOW)
end

function Page:paintActions(bb, y, title, buttons, on_outside)
    local k = self.kit
    local G, bh, W = k:px(Kit.G), k:px(Kit.BUTTON), self.dimen.w
    local x, w, h = G, W - 2 * G, self:actionsHeight()
    local noop = function() end
    self:target({ x = 0, y = 0, w = W, h = self.dimen.h }, on_outside, noop)
    self:target({ x = x, y = y, w = w, h = h }, noop, noop)
    bb:paintRect(0, y - G, W, h + 2 * G, Kit.WHITE)
    k:raised(bb, x, y, w, h)
    local inner = w - 2 * G
    k:text(bb, k:fit(title, "subtitle", inner), "subtitle", x + G, y + G + math.floor(bh / 2 + k:px(Kit.SIZES.subtitle * 0.35)))
    local n = #buttons
    local bw = math.floor((inner - (n - 1) * G) / n)
    for i, b in ipairs(buttons) do
        self:target(k:button(bb, x + G + (i - 1) * (bw + G), y + G + bh, bw, bh, b[1]), b[2])
    end
    return h
end

function Page:onBack() self:close() end
function Page:onAction(i) end
function Page:onMenu() end

function Page:close()
    self.closed = true
    UIManager:close(self, "ui")
end

-- Repaints only what changed, and only while this page is on top; a page below gets painted when uncovered.
function Page:refresh()
    if self.closed then return end
    local stack = UIManager._window_stack
    if stack[#stack] and stack[#stack].widget ~= self then return end
    self:inputRefresh()
end

function Page:toggleWifi()
    if not Device:hasWifiToggle() then return end
    local done = function() self:refresh() end
    if NetworkMgr:isWifiOn() then NetworkMgr:disableWifi(done, true) else NetworkMgr:enableWifi(done, true) end
end

function Page:scheduleClock()
    if self.clock_due then UIManager:unschedule(self.clock_due) end
    self.clock_due = function()
        self.clock_due = nil
        self:refresh()
        self:scheduleClock()
    end
    UIManager:scheduleIn(60 - os.time() % 60, self.clock_due)
end

function Page:onShow()
    self:scheduleClock()
    UIManager:setDirty(self, "ui")
end

function Page:onResume()
    self:scheduleClock()
    self:refresh()
end

function Page:onSuspend()
    if self.clock_due then UIManager:unschedule(self.clock_due); self.clock_due = nil end
end

function Page:onNetworkConnected() self:refresh() end
function Page:onNetworkDisconnected() self:refresh() end
function Page:onCharging() self:refresh() end
function Page:onNotCharging() self:refresh() end

function Page:onCloseWidget()
    self.closed = true
    if self.clock_due then UIManager:unschedule(self.clock_due); self.clock_due = nil end
    self:inputStop()
end

return Page
