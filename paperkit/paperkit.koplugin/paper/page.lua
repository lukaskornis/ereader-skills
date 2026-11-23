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
    edge_swipes = true, -- false on pages whose main input is strokes or swipes (games, the keyboard)
}

-- Up or down along a side edge runs what the reader's Gestures plugin has there (frontlight on the left, warmth on
-- the right by default), as in a book; a full-screen page would swallow those swipes before the reader sees them.
-- The dispatched events go to the top widget only, so the page lends them to the reader's UI while they run.
function Page.edgeSwipe(window, ges)
    if ges.ges ~= "swipe" or (ges.direction ~= "north" and ges.direction ~= "south") then return false end
    local ui = require("apps/reader/readerui").instance or require("apps/filemanager/filemanager").instance
    local data = ui and ui.gestures and ui.gestures.data
    local gestures = data and (data.gesture_reader or data.gesture_fm)
    if not gestures then return false end
    local w = Screen:getWidth()
    local left = G_defaults:readSetting("DSWIPE_ZONE_LEFT_EDGE")
    local right = G_defaults:readSetting("DSWIPE_ZONE_RIGHT_EDGE")
    local side = ges.pos.x < w * (left.x + left.w) and "left" or ges.pos.x >= w * right.x and "right"
    if not side then return false end
    local actions = gestures["one_finger_swipe_" .. side .. "_edge_" .. (ges.direction == "north" and "up" or "down")]
    if not actions then return false end
    window.active_widgets = { ui }
    require("dispatcher"):execute(actions, { gesture = ges })
    window.active_widgets = nil
    return true
end

function Page:onGesture(ev)
    if self.edge_swipes and Page.edgeSwipe(self, ev) then return true end
    return InputContainer.onGesture(self, ev)
end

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

-- Card rows, top to bottom; an app (Shelf) may append its own before painting:
--   { text, role, color }                          a line of text
--   { text, role, toggle = on, tap = fn }          a label with a slide toggle; the whole row taps
--   { text, role, chevron = true, tap = fn }       a label with a chevron; opens something
--   { bar = frac, icon = name, set = fn(frac) }    a ticked bar (icon before it); tap or drag sets it
--   { switch = items, chosen = i, pick = fn(i) }   a kit switch, for states that exclude each other
--   { buttons = { { label, tap }, ... } }          accent buttons sharing the row
-- Handlers only change state; the page repaints after them (async ones call self:refresh() when done).
function Page:cardLines()
    local name = self.card
    if name == "clock" then
        local twelve = G_reader_settings:isTrue("twelve_hour_clock")
        return { { os.date(twelve and "%I:%M %p" or "%H:%M"):gsub("^0", ""), "title" },
            { os.date("%A %d %B"):gsub(" 0", " "), "subtitle" }, uptime() and { uptime(), "small" } or nil }
    elseif name == "wifi" then
        local on = NetworkMgr:isWifiOn()
        local state = "Off"
        if on then
            local net = NetworkMgr:isConnected() and NetworkMgr:getCurrentNetwork()
            state = net and net.ssid or "Not connected"
        end
        local done = function() self:refresh() end
        local lines = { { "Wi-Fi", "subtitle", toggle = on,
            tap = Device:hasWifiToggle() and function() Page.toggleWifi(done) end or nil }, { state, "normal" } }
        if Device:hasWifiToggle() then
            lines[#lines + 1] = { "Networks", "normal", chevron = true, tap = function()
                self:toggleCard("wifi")
                Page.showNetworks(done)
            end }
        end
        return lines
    elseif name == "light" then
        local pd = Device:getPowerDevice()
        local lines = { { bar = pd:frontlightIntensity() / pd.fl_max, icon = "sun", set = function(f)
            local v = math.floor(f * pd.fl_max + 0.5)
            if v <= pd.fl_min then pd:turnOffFrontlight() return end
            pd:setIntensity(v)
            if pd:isFrontlightOff() then pd:turnOnFrontlight() end
        end } }
        if Device:hasNaturalLight() then
            lines[2] = { bar = pd:frontlightWarmth() / 100, icon = "temperature",
                set = function(f) pd:setWarmth(math.floor(f * 100 + 0.5)) end }
        end
        return lines
    end
    local pd = Device:getPowerDevice()
    local charging = pd:isCharging()
    local capacity = pd:getCapacity()
    local state = charging and "Charging" or (capacity >= 100 and "Full" or "On battery")
    return { { capacity .. "%", "title" }, { state, "subtitle" }, { bar = capacity / 100 } }
end

local TOGGLE_H, CONTROL_H = 26, 36

local function rowHeight(k, l)
    if l.bar then return k:px(Kit.BAR_H) end
    if l.toggle ~= nil then return k:px(TOGGLE_H) end
    if l.switch then return k:px(CONTROL_H + Kit.SHADOW) end
    if l.buttons or l.chevron then return k:px(CONTROL_H) end
    return k:lineHeight(l[2])
end

-- The card's width and height for these rows on a screen W wide: 200 units, wider when a switch's or buttons' words need it.
function Page.cardSize(k, lines, W)
    local G = k:px(Kit.G)
    local h, w = G, k:px(200)
    for _, l in ipairs(lines) do
        h = h + rowHeight(k, l) + G
        if l.switch then
            local widest = 0
            for _, it in ipairs(l.switch) do
                if type(it) == "table" then widest = math.max(widest, k:textWidth(it.label, "subtitle")) end
            end
            w = math.max(w, 2 * G + #l.switch * (widest + G))
        elseif l.buttons then
            local widest = 0
            for _, b in ipairs(l.buttons) do widest = math.max(widest, k:textWidth(b[1], "subtitle")) end
            w = math.max(w, 2 * G + #l.buttons * (widest + 3 * G) - G)
        end
    end
    return math.min(W - 2 * G, w), h
end

-- Paints the raised card at x, y (w, h from cardSize) and returns its tap targets: { r, tap(x, y) } and, on bars,
-- drag(x). Every row's target spans the card's width and the gaps around it, so it is never under the touch size.
function Page.drawCard(k, bb, x, y, w, h, lines)
    local G = k:px(Kit.G)
    k:raised(bb, x, y, w, h)
    local hits = {}
    local cy = y + G
    for i, l in ipairs(lines) do
        local rh = rowHeight(k, l)
        local row = { x = x, y = cy - math.floor(G / 2), w = w, h = rh + G }
        if l.bar then
            local bx = x + G
            if l.icon then
                local ic = k:px(20)
                k:icon(bb, l.icon, bx, cy + math.floor((rh - ic) / 2), ic)
                bx = bx + ic + k:px(8)
            end
            local bw = x + w - G - bx
            k:bar(bb, bx, cy, bw, l.bar, 10)
            if l.set then
                local function frac(px) return math.max(0, math.min(1, (px - bx) / bw)) end
                hits[#hits + 1] = { id = "card" .. i, r = row, drag = function(px) l.set(frac(px)) end,
                    tap = function(px) l.set(frac(px)) end }
            end
        elseif l.switch then
            local rects = k:switch(bb, x + G, cy, w - 2 * G, k:px(CONTROL_H), l.switch, l.chosen)
            for j, r in ipairs(rects) do
                hits[#hits + 1] = { r = { x = r.x, y = row.y, w = r.w, h = row.h }, tap = function() l.pick(j) end }
            end
        elseif l.buttons then
            local n, gap = #l.buttons, G
            local bw = math.floor((w - 2 * G - (n - 1) * gap) / n)
            for j, b in ipairs(l.buttons) do
                local r = k:accent(bb, x + G + (j - 1) * (bw + gap), cy, bw, rh, b[1])
                hits[#hits + 1] = { r = { x = r.x, y = row.y, w = r.w, h = row.h }, tap = b[2] }
            end
        else
            local right = 0
            if l.toggle ~= nil then
                right = k:px(52) + G
                k:toggle(bb, x + w - G - k:px(52), cy, l.toggle)
            elseif l.chevron then
                local ic = k:px(20)
                right = ic + G
                k:icon(bb, "chevron-right", x + w - G - ic, cy + math.floor((rh - ic) / 2), ic)
            end
            local lh = k:lineHeight(l[2])
            local base = l.toggle ~= nil and cy + rh - k:px(6) or cy + math.floor((rh - lh) / 2 + lh * 0.78)
            k:text(bb, k:fit(l[1], l[2], w - 2 * G - right), l[2], x + G, base, nil, l.color)
            if l.tap then hits[#hits + 1] = { r = row, tap = l.tap } end
        end
        cy = cy + rh + G
    end
    return hits
end

function Page:paintCard(bb)
    local k = self.kit
    local G, W, H = k:px(Kit.G), self.dimen.w, self.dimen.h
    local lines = self:cardLines()
    local w, h = Page.cardSize(k, lines, W)
    local x, y = W - G - w, k:px(Kit.TOPBAR) - k.line
    local noop = function() end
    self:target({ x = 0, y = 0, w = W, h = H }, function() self.card = nil end, noop)
    self:target({ x = x, y = y, w = w, h = h }, noop, noop)
    bb:paintRect(x - G, y + k.line, w + G, h + G, Kit.WHITE)
    for _, t in ipairs(Page.drawCard(k, bb, x, y, w, h, lines)) do table.insert(self.hits, t) end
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

function Page.toggleWifi(done)
    if not Device:hasWifiToggle() then return end
    if NetworkMgr:isWifiOn() then NetworkMgr:disableWifi(done, true) else NetworkMgr:enableWifi(done, true) end
end

-- The paper Networks page (paper/networks.lua). When Wi-Fi is off, KOReader turns it on, scans and joins a saved
-- network, then shows its network list with that scan: for that one call its list module is the paper page.
function Page.showNetworks(done)
    local Networks = require("paper.networks")
    if NetworkMgr:isWifiOn() then
        Networks.show()
        return
    end
    local MODULE = "ui/widget/networksetting"
    local stock = package.loaded[MODULE]
    package.loaded[MODULE] = { new = function(_, o)
        return Networks:new{ list = o.network_list, done = o.connect_callback }
    end }
    NetworkMgr.wifi_toggle_long_press = true
    local ok, err = pcall(NetworkMgr.toggleWifiOn, NetworkMgr, done, true, true)
    package.loaded[MODULE] = stock
    if not ok then error(err) end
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
