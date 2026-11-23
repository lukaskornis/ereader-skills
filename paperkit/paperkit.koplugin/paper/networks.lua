--[[--
Networks: the Wi-Fi network list (KOReader's NetworkSetting replaced), opened from the Wi-Fi card's Networks row.
A header line says what the list is doing, with a Scan accent button at its right; then one row per network name:
signal bars, name, a check on the connected one or "Saved" on a known one, a lock when secured. Connected first,
then strongest (paper/netlist.lua). A tap joins: open and saved networks at once, an unknown secured one asks for its
password on the paper keyboard (dots, an eye shows it). The joining row alone shows the progress; the result is a
toast. A hold on a saved row puts a trash button in that row; it asks "Forget" in the same row.
The device work goes through a backend, `Networks.backend` (scan, connect, forget, on): KOReader's NetworkMgr on a
reader, `Networks.fake(list)` on the emulator (its Wi-Fi is always off).
--]]--

local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local Kit = require("paper.kit")
local Keyboard = require("paper.keyboard")
local NetList = require("paper.netlist")
local Page = require("paper.page")
local Toast = require("paper.toast")

-- KOReader's connect and scan calls block and show their own InfoMessages ("Authenticating…", "Obtaining IP
-- address…"). quiet runs fn with those swallowed and their text handed to on_text, so the row shows it instead.
local function quiet(on_text, fn, ...)
    local show, close = UIManager.show, UIManager.close
    local swallowed = {}
    UIManager.show = function(um, w, ...)
        if getmetatable(w) == InfoMessage then
            swallowed[w] = true
            if on_text and w.text then on_text(w.text) end
            return
        end
        return show(um, w, ...)
    end
    UIManager.close = function(um, w, ...)
        if swallowed[w] then return end
        return close(um, w, ...)
    end
    local res = { pcall(fn, ...) }
    UIManager.show, UIManager.close = show, close
    if not res[1] then
        logger.warn("Networks:", res[2])
        return false, tostring(res[2])
    end
    return unpack(res, 2)
end

-- The reader: KOReader's own scan, join and forget (ui/network/manager.lua, wpa_supplicant.lua), as its list does.
local Device = {}

function Device.on() return NetworkMgr:isWifiOn() end

function Device.scan(on_done)
    UIManager:forceRePaint()
    local list, err = quiet(nil, NetworkMgr.getNetworkList, NetworkMgr)
    -- A first scan right after Wi-Fi comes up can be empty; KOReader rescans once too.
    if list and #list == 0 then list, err = quiet(nil, NetworkMgr.getNetworkList, NetworkMgr) end
    on_done(list, err)
end

-- password: newly typed (saved first, dropped again if it fails); nil joins with what is saved, or open.
function Device.connect(net, password, current, on_state, on_done, done)
    if password then
        net.password, net.psk = password, nil
        NetworkMgr:saveNetwork(net)
    elseif not net.password then
        net.password = ""
        NetworkMgr:saveNetwork(net)
    end
    UIManager:forceRePaint()
    if current then
        quiet(on_state, NetworkMgr.disconnectNetwork, NetworkMgr, current)
        NetworkMgr:releaseIP()
        current.connected = nil
    end
    local ok, msg = quiet(on_state, NetworkMgr.authenticateNetwork, NetworkMgr, net)
    if ok then
        on_state("Getting an address…")
        UIManager:forceRePaint()
        NetworkMgr:obtainIP()
        NetworkMgr.lease_ssid = net.ssid
        -- The connectivity check sends NetworkConnected once the address is up (the bar and Shelf follow it).
        if done then done() else NetworkMgr:scheduleConnectivityCheck() end
    elseif password then
        NetworkMgr:deleteNetwork(net)
        net.password, net.psk = nil, nil
    end
    on_done(ok, msg)
end

function Device.forget(net)
    if net.connected then
        quiet(nil, NetworkMgr.disconnectNetwork, NetworkMgr, net)
        NetworkMgr:releaseIP()
        NetworkMgr:queryNetworkState()
        UIManager:broadcastEvent(Event:new("NetworkDisconnected"))
    end
    NetworkMgr:deleteNetwork(net)
    net.password, net.psk, net.connected = nil, nil, nil
end

local Networks = Page:extend{
    title = "Networks",
    list = nil,  -- a scan already made (KOReader's turn-on path); else the page scans when shown
    done = nil,  -- KOReader's connect callback on the turn-on path
}

Networks.backend = Device

-- A backend for the emulator: list is scan results; passwords = { [ssid] = pw } are the right ones; delay (s)
-- stands in for the scan and the join. Saved passwords live in the fake only.
function Networks.fake(list, passwords, delay)
    delay = delay or 0.8
    local function copy()
        local t = {}
        for i, n in ipairs(list) do
            t[i] = {}
            for k, v in pairs(n) do t[i][k] = v end
        end
        return t
    end
    local fake = {}
    function fake.on() return true end
    function fake.scan(on_done) UIManager:scheduleIn(delay, function() on_done(copy()) end) end
    function fake.connect(net, password, current, on_state, on_done)
        UIManager:scheduleIn(delay / 2, function() on_state("Authenticating…") end)
        UIManager:scheduleIn(delay, function()
            local want = (passwords or {})[net.ssid]
            local ok = not want or (password or net.password) == want
            for _, n in ipairs(list) do
                if ok then n.connected = n.ssid == net.ssid or nil end
                if ok and n.ssid == net.ssid then n.password = password or n.password or "" end
            end
            if ok then net.password = password or net.password or "" else net.password = nil end
            if current and ok then current.connected = nil end
            on_done(ok, not ok and "Failed to authenticate" or nil)
        end)
    end
    function fake.forget(net)
        for _, n in ipairs(list) do
            if n.ssid == net.ssid then n.password, n.connected = nil, nil end
        end
        net.password, net.connected = nil, nil
    end
    return fake
end

function Networks.show(opts)
    local page = Networks:new(opts or {})
    UIManager:show(page, "ui")
    return page
end

function Networks:init()
    Page.init(self)
    self.page = 1
    self.rows = NetList.rows(self.list)
    self.onSwipe = function(_, _, ges)
        if ges.direction == "west" then self:turn(1) elseif ges.direction == "east" then self:turn(-1) end
        return true
    end
end

function Networks:onShow()
    Page.onShow(self)
    if not self.list then self:scan() end
end

function Networks:scan()
    local backend = Networks.backend
    if self.scanning or self.joining or not backend.on() then return end
    self.scanning, self.held = true, nil
    self:refresh()
    UIManager:nextTick(function()
        backend.scan(function(list, err)
            self.scanning = false
            if list then
                self.list, self.rows = list, NetList.rows(list)
            elseif err then
                Toast.show(err, { timeout = 3 })
            end
            self:refresh()
        end)
    end)
end

function Networks:current()
    for _, n in ipairs(self.rows) do
        if n.connected then return n end
    end
end

function Networks:tapRow(net)
    if self.joining then return end
    local action = NetList.action(net)
    if action == "connected" then
        Toast.show("Connected to " .. net.ssid, { timeout = 2 })
    elseif action == "unsupported" then
        Toast.show("WEP networks can't be joined.", { timeout = 3 })
    elseif action == "connect" then
        self:join(net)
    else
        self:askPassword(net)
    end
end

-- WPA needs 8 to 63 characters; a shorter one reopens the keyboard with what was typed.
function Networks:askPassword(net, text)
    Keyboard.ask{ title = net.ssid, icon = "lock", hint = "Password", text = text or "", enter = "check",
        secret = true, onSubmit = function(pw)
            if #pw < 8 then
                self:askPassword(net, pw)
                Toast.show("A Wi-Fi password has at least 8 characters.", { timeout = 3 })
                return
            end
            self:join(net, pw)
        end }
end

function Networks:join(net, password)
    self.joining, self.state = net, "Connecting…"
    self:refresh()
    local function onState(text)
        if self.joining ~= net then return end
        self.state = text:gsub("%.%.%.$", "…")
        self:refresh()
    end
    UIManager:nextTick(function()
        Networks.backend.connect(net, password, self:current(), onState, function(ok, msg)
            self.joining, self.state = nil, nil
            if ok then NetList.markConnected(self.rows, net.ssid) end
            self.rows = NetList.rows(self.rows)
            self.page = 1
            self:refresh()
            Toast.show(ok and "Connected to " .. net.ssid
                or "Couldn't join " .. net.ssid .. (msg and "\n" .. msg or ""), { timeout = 3 })
        end, self.done)
    end)
end

function Networks:forget(net)
    self.held, self.confirm = nil, false
    Networks.backend.forget(net)
    self.rows = NetList.rows(self.rows)
end

function Networks:turn(step)
    self.held = nil
    local pages = math.max(1, math.ceil(#self.rows / self:perPage()))
    local page = math.max(1, math.min(pages, self.page + step))
    if page == self.page then return end
    self.page = page
    self:refresh()
end

function Networks:rowH() return self.kit:px(Kit.BUTTON + Kit.G) end

-- Rows that fit between the header and the pager's room at the bottom.
function Networks:perPage()
    local k = self.kit
    local used = k:px(Kit.TOPBAR) + k:px(Kit.G + Kit.TOUCH + Kit.G) + k:px(Kit.TOUCH + Kit.G)
    return math.max(1, math.floor((self.dimen.h - used) / self:rowH()))
end

function Networks:paintBody(bb, top)
    local k = self.kit
    local G, W, th = k:px(Kit.G), self.dimen.w, k:px(Kit.TOUCH)
    local on = Networks.backend.on()
    local hy = top + G
    -- Header: what the list is doing on the left, Scan at the right; both in fixed places.
    local label = "Scan"
    local bw = k:textWidth(label, "subtitle") + k:px(26) + 2 * G
    local scan = k:accent(bb, W - G - bw, hy, bw, th, label, { icon = "refresh", disabled = self.scanning or not on })
    if on and not self.scanning then self:target(scan, function() self:scan() end) end
    local status
    if not on then status = "Wi-Fi is off"
    elseif self.scanning then status = "Scanning…"
    elseif #self.rows == 0 then status = "No networks found"
    else status = #self.rows == 1 and "1 network" or #self.rows .. " networks" end
    k:text(bb, k:fit(status, "normal", scan.x - 2 * G), "normal", G, hy + math.floor(th / 2 + k:px(Kit.SIZES.normal * 0.35)))
    if not on then return end

    local rh, per = self:rowH(), self:perPage()
    local list_top = hy + th + G
    local pages = math.max(1, math.ceil(#self.rows / per))
    self.page = math.min(self.page, pages)
    local first = (self.page - 1) * per
    local held_row
    for i = first + 1, math.min(#self.rows, first + per) do
        local net = self.rows[i]
        local y = list_top + (i - first - 1) * rh
        local row = { net = net, y = y }
        self:paintRow(bb, row, net == self.held)
        if net == self.held then held_row = row end
        bb:paintRect(G, y + rh - k.line, W - 2 * G, k.line, Kit.BLACK)
        local known = NetList.known(net) or net.connected
        self:target({ x = 0, y = y, w = W, h = rh }, function() self:tapRow(net) end,
            function() if known and not self.joining then self.held, self.confirm = net, false end end)
    end
    if pages > 1 then
        local py = self.dimen.h - G - th
        local prev, nxt = k:pager(bb, G, py, W - 2 * G, th, self.page .. " / " .. pages, self.page == 1, self.page == pages)
        if prev then self:target(prev, function() self:turn(-1) end) end
        if nxt then self:target(nxt, function() self:turn(1) end) end
    end
    if held_row then self:paintHeld(bb, held_row) else self.held = nil end
end

-- One row: bars, name, then fixed slots at the right: the state (check, "Saved", or the join's progress) and a lock.
-- A held row keeps its bars and name; paintHeld puts its buttons over the right side.
function Networks:paintRow(bb, row, held)
    local k = self.kit
    local G, W, rh = k:px(Kit.G), self.dimen.w, self:rowH()
    local net, y = row.net, row.y
    local ic, sm = k:px(24), k:px(20)
    local mid = y + math.floor((rh - k.line) / 2)
    row.base = mid + k:px(Kit.SIZES.subtitle * 0.35)
    k:icon(bb, NetList.icon(net.signal_quality), G, mid - math.floor(ic / 2), ic)
    local name_x = G + ic + k:px(8)
    row.name_x = name_x
    local right = W - G
    if held then return end
    if NetList.secured(net.flags) then k:icon(bb, "lock", right - sm, mid - math.floor(sm / 2), sm) end
    right = right - sm - G
    if self.joining == net then
        right = right - k:text(bb, self.state or "", "small", right, row.base, "end") - G
    elseif net.connected then
        k:icon(bb, "check", right - sm, mid - math.floor(sm / 2), sm)
        right = right - sm - G
    elseif NetList.known(net) then
        right = right - k:text(bb, "Saved", "small", right, row.base, "end") - G
    end
    k:text(bb, k:fit(net.ssid, "subtitle", right - name_x), "subtitle", name_x, row.base)
end

-- A held saved row: a trash button at its right; it asks in place (Forget, or x to keep). The name gives way,
-- nothing else moves, so only this row redraws. A tap elsewhere puts the row back.
function Networks:paintHeld(bb, row)
    local k = self.kit
    local G, W, rh = k:px(Kit.G), self.dimen.w, self:rowH()
    local net = self.held
    local side = k:px(Kit.TOUCH)
    local by = row.y + math.floor((rh - k.line - side) / 2)
    local close = function() self.held, self.confirm = nil, false end
    self:target({ x = 0, y = 0, w = W, h = self.dimen.h }, close, close)
    local noop = function() end
    self:target({ x = 0, y = row.y, w = W, h = rh }, noop, noop)
    local x = W - G - side
    local name_right
    if self.confirm then
        self:target(k:iconButton(bb, x, by, side, side, "x"), function() self.confirm = false end)
        local label = "Forget"
        local dw = k:textWidth(label, "subtitle") + k:px(26) + 2 * G
        local dx = x - G - dw
        self:target(k:accent(bb, dx, by, dw, side, label, { icon = "trash" }), function() self:forget(net) end)
        name_right = dx - G
    else
        self:target(k:iconButton(bb, x, by, side, side, "trash"), function() self.confirm = true end)
        name_right = x - G
    end
    k:text(bb, k:fit(net.ssid, "subtitle", name_right - row.name_x), "subtitle", row.name_x, row.base)
end

return Networks
