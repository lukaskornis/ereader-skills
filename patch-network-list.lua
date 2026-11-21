-- Kobo: the Wi-Fi network list opens at once. Stock reconnectOrShowNetworkMenu shows "Scanning for
-- networks…" and blocks the UI for up to 20 s (lj-wpaclient scanThenGetResults) before the list appears.
-- Here the list opens instantly with every known network (KOReader's settings/network.lua, wpa_supplicant's
-- configured networks, and its cached scan results), a scan runs in the background, and its results are
-- merged in as they arrive. Known networks not seen yet show no bars.
-- Interactive only: non-interactive callers (beforeWifiAction) keep the stock blocking path.
-- When not associated, the saved networks are handed to wpa_supplicant (which associates by itself) and the
-- connection is finished from the socket's events, so nothing waits on the UI thread either.
-- A long press with Wi-Fi off takes patch-fast-wifi's quick path and opens this list at the same time.
-- Holding a known network in the list offers Forget: KOReader's saved entry, wpa_supplicant's runtime entry and
-- the Nickel wpa_supplicant.conf block all go, so it does not come back on the next Wi-Fi on.
local Device = require("device")
if not Device:isKobo() or not Device:hasWifiToggle() then return end

local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local GestureRange = require("ui/gesturerange")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WpaClient = require("lj-wpaclient/wpaclient")
local bin_to_hex = require("ffi/sha2").bin_to_hex
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local TICK_S = 0.5
-- Polling stops this long after the list opened: a scan takes ~2 s here; a connection attempt up to 20 s.
local SCAN_S = 6
local LISTEN_S = 20
local FAST_WIFI_SCRIPT = "/tmp/fast-wifi.sh"
local NICKEL_CONFS = { "/mnt/onboard/.kobo/wpa_supplicant.conf", "/etc/wpa_supplicant/wpa_supplicant.conf" }

local stock_reconnect = NetworkMgr.reconnectOrShowNetworkMenu
local prev_turn_on = NetworkMgr.turnOnWifi
local open_list = nil

-- Same as the local in ui/network/wpa_supplicant.lua: wpa_supplicant prints non-ASCII SSID bytes as \xNN.
local function decodeSSID(ssid)
    local decoded = ssid:gsub("%f[\\]\\x(%x%x)", function(b)
        local c = string.char(tonumber(b, 16))
        return c == "\\" and "\\\\" or c
    end)
    return (decoded:gsub("\\\\", "\\"))
end

local function newClient()
    return WpaClient.new(NetworkMgr.wpa_supplicant.ctrl_interface)
end

local function guessFlags(nw)
    if nw.flags then return nw.flags end
    if nw.password and #nw.password == 0 then return "" end
    return "[WPA2-PSK]"
end

local function entryFor(state, ssid)
    local entry = state.by_ssid[ssid]
    if entry then return entry end
    entry = { ssid = ssid, signal_quality = 0 }
    state.by_ssid[ssid] = entry
    table.insert(state.list, entry)
    return entry
end

local function addSaved(state)
    for ssid, nw in pairs(NetworkMgr:getAllSavedNetworks().data) do
        local entry = entryFor(state, ssid)
        entry.password, entry.psk = nw.password, nw.psk
        entry.flags = entry.flags or guessFlags(nw)
    end
end

local function addConfigured(state, wcli)
    local configured = wcli:listNetworks()
    for _, nw in ipairs(configured or {}) do
        local ssid = nw.ssid and decodeSSID(nw.ssid)
        if ssid and ssid ~= "" then
            local entry = entryFor(state, ssid)
            entry.flags = entry.flags or "[WPA2-PSK]"
            entry.configured = true
        end
    end
    return configured or {}
end

local function addScanResults(state, wcli)
    local results = wcli:getScanResults()
    if not results then return 0 end
    for _, nw in ipairs(results) do
        local ssid = decodeSSID(nw.ssid)
        local quality = nw:getSignalQuality()
        local entry = entryFor(state, ssid)
        if not entry.seen or quality > entry.signal_quality then
            entry.signal_quality, entry.signal_level = quality, nw.signal_level
            entry.bssid, entry.frequency, entry.flags = nw.bssid, nw.frequency, nw.flags
        end
        entry.seen = true
    end
    return #results
end

local function setCurrent(state, ssid, id)
    for _, entry in ipairs(state.list) do entry.connected = nil end
    if not ssid then return end
    local entry = entryFor(state, ssid)
    entry.connected, entry.wpa_supplicant_id = true, id
end

local function startDhcp()
    if NetworkMgr:isConnected() then return end
    local f = io.open(FAST_WIFI_SCRIPT, "r")
    if f then
        f:close()
        os.execute("sh " .. FAST_WIFI_SCRIPT .. " dhcp >/dev/null 2>&1 &")
    else
        os.execute("./obtain-ip.sh >/dev/null 2>&1 &")
    end
end

-- What stock does before scanning: every saved network goes to wpa_supplicant, which picks one in range.
-- Networks it already has are only enabled, so repeated calls add no duplicates.
local function enableSaved(wcli, configured)
    local have = {}
    for _, nw in ipairs(configured) do
        if nw.ssid then
            have[decodeSSID(nw.ssid)] = true
            wcli:enableNetworkByID(nw.id)
        end
    end
    for ssid, nw in pairs(NetworkMgr:getAllSavedNetworks().data) do
        -- Without a psk a 4096-round PBKDF2 would run on the UI thread; tapping the network does that.
        local usable = nw.psk or (nw.password and #nw.password == 0)
        if usable and not have[ssid] then
            local id = wcli:addNetwork()
            if id and id ~= "FAIL" then
                wcli:setNetwork(id, "ssid", bin_to_hex(ssid))
                if nw.psk then
                    wcli:setNetwork(id, "psk", nw.psk)
                else
                    wcli:setNetwork(id, "key_mgmt", "NONE")
                end
                wcli:enableNetworkByID(id)
            end
        end
    end
end

local function repaint(state)
    local w = state.widget
    -- init re-runs its "already connected" shortcut when connect_callback is set; we finish connections here.
    local cb = w.connect_callback
    w.connect_callback = nil
    w.network_list = state.list
    w:init()
    w.connect_callback = cb
    UIManager:setDirty(w, "ui", w.popup.dimen)
end

local function onConnected(state, ssid)
    if not state.owns_connection then return end
    logger.info("network-list: associated with", ssid, "after", time.to_s(time.now() - state.start), "s")
    state.owns_connection = false
    startDhcp()
    NetworkMgr.lease_ssid = ssid
    if state.callback then state.callback() end
    UIManager:show(InfoMessage:new{
        tag = "NetworkMgr",
        text = T(_("Connected to network %1"), BD.wrap(util.fixUtf8(ssid, "�"))),
        timeout = 3,
    })
    if not state.long_press and G_reader_settings:nilOrTrue("auto_dismiss_wifi_scan") then
        UIManager:close(state.widget)
    end
end

local function stopListening(state)
    UIManager:unschedule(state.tick)
end

-- Lets the Shelf animate its Wi-Fi icon while the list looks for networks.
local function setScanning(active)
    UIManager:broadcastEvent(Event:new("NetworkScanning", active))
end

-- Fingerprint of what the list shows, so the panel is only redrawn when something visible changed.
local function signature(state)
    local parts = {}
    for _, e in ipairs(state.list) do
        parts[#parts + 1] = e.ssid .. (e.seen and math.floor(e.signal_quality / 25) or "-") .. (e.connected and "*" or "")
    end
    return table.concat(parts, "|")
end

-- One short-lived client per tick: lj-wpaclient binds one reply socket per process, so a long-lived
-- (event) client is unbound by any other wpa call, e.g. patch-fast-wifi's poll or getCurrentNetwork.
-- wpa_supplicant may not be up yet (long press with Wi-Fi off): retried next tick.
local function listen(state)
    local wcli = newClient()
    if not wcli then return false end
    local ok, err = pcall(function()
        local before = signature(state)
        if not state.scan_requested then
            local configured = addConfigured(state, wcli)
            if state.owns_connection then enableSaved(wcli, configured) end
            wcli:doScan()
            state.scan_requested = true
        end
        addScanResults(state, wcli)
        local status = wcli:getStatus() or {}
        local ssid = status.wpa_state == "COMPLETED" and status.ssid and decodeSSID(status.ssid)
        setCurrent(state, ssid, status.id)
        state.changed = signature(state) ~= before
        if state.changed then
            logger.info("network-list: list changed after", time.to_s(time.now() - state.start), "s")
        end
        if ssid then onConnected(state, ssid) end
    end)
    wcli:close()
    if not ok then error(err) end
    return state.changed
end

-- Drops every network={} block whose ssid is the given one, quoted or hex; written through a temp file.
local function removeFromConf(path, ssid)
    local f = io.open(path, "r")
    if not f then return end
    local text = f:read("*a")
    f:close()
    local quoted, hex = "\"" .. ssid .. "\"", bin_to_hex(ssid):lower()
    local out, block, removed = {}, nil, 0
    for line in text:gmatch("([^\n]*)\n?") do
        if line:match("^%s*network={") then
            block = { line }
        elseif block then
            table.insert(block, line)
            local value = line:match("^%s*ssid=(.*)$")
            if value and (value == quoted or value:lower() == hex) then block.match = true end
            if line:match("^%s*}") then
                if block.match then
                    removed = removed + 1
                else
                    for _, l in ipairs(block) do table.insert(out, l) end
                end
                block = nil
            end
        else
            table.insert(out, line)
        end
    end
    if removed == 0 then return end
    local tmp = path .. ".tmp"
    local w = io.open(tmp, "w")
    if not w then return end
    w:write((table.concat(out, "\n"):gsub("\n+$", "")) .. "\n")
    w:close()
    os.rename(tmp, path)
    logger.info("network-list: forgot", ssid, "in", path)
end

local function forget(item, state)
    local ssid = item.info.ssid
    if item.info.connected then item:disconnect() end
    NetworkMgr:deleteNetwork(item.info)
    for _, path in ipairs(NICKEL_CONFS) do removeFromConf(path, ssid) end
    local wcli = newClient()
    if wcli then
        pcall(function()
            for _, nw in ipairs(wcli:listNetworks() or {}) do
                if nw.ssid and decodeSSID(nw.ssid) == ssid then wcli:removeNetwork(nw.id) end
            end
        end)
        wcli:close()
    end
    for i, entry in ipairs(state.list) do
        if entry.ssid == ssid then table.remove(state.list, i) break end
    end
    state.by_ssid[ssid] = nil
    repaint(state)
end

-- NetworkItem is local to networksetting.lua; NetworkSetting:init holds it as an upvalue.
local function networkItemClass(NetworkSetting)
    for i = 1, math.huge do
        local name, value = debug.getupvalue(NetworkSetting.init, i)
        if not name then return nil end
        if name == "NetworkItem" then return value end
    end
end

local function addForgetOnHold(NetworkSetting)
    local NetworkItem = networkItemClass(NetworkSetting)
    if not NetworkItem or NetworkItem.onHoldForget then return end
    local stock_init = NetworkItem.init
    NetworkItem.init = function(item)
        stock_init(item)
        local info = item.info
        if info.password or info.psk or info.configured then
            item.ges_events.HoldForget = { GestureRange:new{ ges = "hold", range = item.dimen } }
        end
    end
    NetworkItem.onHoldForget = function(item)
        if not open_list then return true end
        local state = open_list
        UIManager:show(ConfirmBox:new{
            text = T(_("Forget %1?"), BD.wrap(item.display_ssid)),
            ok_text = _("Forget"),
            ok_callback = function() forget(item, state) end,
        })
        return true
    end
end

local function showList(mgr, opts)
    if open_list then
        -- A second caller (fast-wifi's fallback to stock) reuses the open list and may take over connecting.
        if opts.owns_connection then
            open_list.owns_connection, open_list.callback = true, opts.callback
            stopListening(open_list)
            UIManager:scheduleIn(TICK_S, open_list.tick)
        end
        return
    end
    local state = {
        list = {}, by_ssid = {},
        start = time.now(),
        long_press = opts.long_press,
        owns_connection = opts.owns_connection,
        callback = opts.callback,
    }
    addSaved(state)
    local curr = mgr:getCurrentNetwork()
    if curr then setCurrent(state, curr.ssid, curr.id) end
    local NetworkSetting = require("ui/widget/networksetting")
    addForgetOnHold(NetworkSetting)
    local widget = NetworkSetting:new{ network_list = state.list }
    widget.connect_callback = opts.callback
    state.widget = widget
    local stock_close = widget.onCloseWidget
    widget.onCloseWidget = function(w)
        stopListening(state)
        setScanning(false)
        if open_list == state then open_list = nil end
        return stock_close(w)
    end
    state.tick = function()
        local ok, changed = pcall(listen, state)
        if not ok then
            logger.warn("network-list: socket error:", changed)
            changed = false
        end
        if changed then repaint(state) end
        local limit = state.owns_connection and LISTEN_S or SCAN_S
        if time.to_s(time.now() - state.start) >= limit then
            stopListening(state)
            return setScanning(false)
        end
        UIManager:scheduleIn(TICK_S, state.tick)
    end
    open_list = state
    UIManager:show(widget)
    setScanning(true)
    UIManager:nextTick(state.tick)
end

NetworkMgr.reconnectOrShowNetworkMenu = function(self, complete_callback, interactive)
    if not interactive then
        return stock_reconnect(self, complete_callback, interactive)
    end
    local long_press = self.wifi_toggle_long_press
    self.wifi_toggle_long_press = nil
    local curr = self:getCurrentNetwork()
    if curr then
        startDhcp()
        self.lease_ssid = curr.ssid
        if complete_callback then complete_callback() end
        if long_press then
            showList(self, { long_press = true })
        else
            UIManager:show(InfoMessage:new{
                tag = "NetworkMgr",
                text = T(_("Connected to network %1"), BD.wrap(util.fixUtf8(curr.ssid, "�"))),
                timeout = 3,
            })
        end
        return true
    end
    showList(self, { long_press = long_press, owns_connection = true, callback = complete_callback })
    -- nil: not known yet, as stock returns when it leaves the list up; closing the list ends the attempt.
    return nil
end

NetworkMgr.turnOnWifi = function(self, complete_callback, interactive)
    if not (self.wifi_toggle_long_press and interactive and not self:isWifiOn()) then
        return prev_turn_on(self, complete_callback, interactive)
    end
    -- Without the flag patch-fast-wifi takes its quick path (saved networks, no scan) instead of stock.
    self.wifi_toggle_long_press = nil
    local result = prev_turn_on(self, complete_callback, interactive)
    showList(self, { long_press = true })
    return result
end
