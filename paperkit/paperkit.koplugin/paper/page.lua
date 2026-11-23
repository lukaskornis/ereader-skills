-- Page: the full-screen base every paper screen extends. Paints white, the live top bar, then paintBody.
-- The bar stays true without polling: the clock repaints at each minute boundary (one scheduled task),
-- Wi-Fi and battery repaint on KOReader's network and charging events. A tap on the clock, Wi-Fi or battery opens
-- its card (date and uptime; network and an on/off toggle; charge and state).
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
    if bar.menu then self:target(bar.menu, function() self:onMenu() end) end
    for i, r in ipairs(bar.actions) do self:target(r, function() self:onAction(i) end) end
    local bar_hits = #self.hits
    self:paintBody(bb, k:px(Kit.TOPBAR))
    -- While a card is open the body takes no input: any tap outside the card only closes it.
    if self.card then
        for i = #self.hits, bar_hits + 1, -1 do self.hits[i] = nil end
        self:paintCard(bb)
    end
    -- Indicators open their card from every page; added last so a card's own controls never shadow them.
    for _, name in ipairs{ "clock", "wifi", "battery" } do
        if bar[name] then self:target(bar[name], function() self:toggleCard(name) end) end
    end
end

-- Indicator cards: a tap on the bar's clock, Wi-Fi or battery drops a paper card under it with more context and
-- the related control; a tap outside closes it. Kit.Input's diff refreshes only the card's pixels.
function Page:toggleCard(name)
    self.card = self.card ~= name and name or nil
end

local function uptime()
    local f = io.open("/proc/uptime", "r")
    if not f then return nil end
    local s = f:read("*number")
    f:close()
    if not s then return nil end
    local d, h, m = math.floor(s / 86400), math.floor(s % 86400 / 3600), math.floor(s % 3600 / 60)
    if d > 0 then return string.format("Up %d d %d h", d, h) end
    return string.format("Up %d h %d min", h, m)
end

function Page:cardLines()
    local name = self.card
    if name == "clock" then
        local twelve = G_reader_settings:isTrue("twelve_hour_clock")
        return { { os.date(twelve and "%I:%M %p" or "%H:%M"):gsub("^0", ""), "title" },
            { os.date("%A %d %B"):gsub(" 0", " "), "subtitle" }, uptime() and { uptime(), "small" } or nil }
    elseif name == "wifi" then
        local state = "Off"
        if NetworkMgr:isWifiOn() then
            local net = NetworkMgr:isConnected() and NetworkMgr:getCurrentNetwork()
            state = net and net.ssid or "Not connected"
        end
        return { { "Wi-Fi", "subtitle", toggle = NetworkMgr:isWifiOn() }, { state, "normal" } }
    end
    local pd = Device:getPowerDevice()
    local charging = pd:isCharging()
    local capacity = pd:getCapacity()
    local state = charging and "Charging" or (capacity >= 100 and "Full" or "On battery")
    return { { capacity .. "%", "title" }, { state, "subtitle" }, { bar = capacity / 100 } }
end

function Page:paintCard(bb)
    local k = self.kit
    local G, W, H = k:px(Kit.G), self.dimen.w, self.dimen.h
    local w = math.min(W - 2 * G, k:px(200))
    local x, y = W - G - w, k:px(Kit.TOPBAR) - k.line
    local lines = self:cardLines()
    local h = G
    for _, l in ipairs(lines) do
        h = h + (l.bar and k:px(Kit.BAR_H) or l.toggle ~= nil and k:px(26) or k:lineHeight(l[2])) + G
    end
    local noop = function() end
    self:target({ x = 0, y = 0, w = W, h = H }, function() self.card = nil end, noop)
    self:target({ x = x, y = y, w = w, h = h }, noop, noop)
    bb:paintRect(x - G, y + k.line, w + G, h + G, Kit.WHITE)
    k:raised(bb, x, y, w, h)
    local cy = y + G
    for _, l in ipairs(lines) do
        if l.bar then
            k:bar(bb, x + G, cy, w - 2 * G, l.bar, 10)
            cy = cy + k:px(Kit.BAR_H) + G
        elseif l.toggle ~= nil then
            local th = k:px(26)
            k:text(bb, l[1], l[2], x + G, cy + th - k:px(6))
            local tr = k:toggle(bb, x + w - G - k:px(52), cy, l.toggle)
            if Device:hasWifiToggle() then
                self:target({ x = x, y = cy - math.floor(G / 2), w = w, h = tr.h + G }, function() self:toggleWifi() end)
            end
            cy = cy + th + G
        else
            local lh = k:lineHeight(l[2])
            k:text(bb, k:fit(l[1], l[2], w - 2 * G), l[2], x + G, cy + math.floor(lh * 0.78))
            cy = cy + lh + G
        end
    end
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
