-- Kobo: turning Wi-Fi on no longer freezes the UI. Stock NetworkMgr:turnOnWifi runs enable-wifi.sh,
-- scans, authenticates and runs obtain-ip.sh on the UI thread. Here enable-wifi.sh and obtain-ip.sh
-- run in the background, KOReader's saved networks (settings/network.lua) are handed to wpa_supplicant
-- without a scan, and a 0.25 s poll waits for it to associate.
-- Never a lockout: if nothing is associated within FALLBACK_S, or any step errors, the stock
-- turnOnWifi runs (scan, every saved network, the network list when interactive). A long press
-- (show the list) and Wi-Fi already on also go to stock.
local Device = require("device")
if not Device:isKobo() or not Device:hasWifiToggle() then return end

local BD = require("ui/bidi")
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

local FALLBACK_S = 15
local ENABLE_CAP_S = 45
local POLL_S = 0.25
local READY_FILE = "/tmp/fast-wifi.ready"

local stock_turn_on = NetworkMgr.turnOnWifi
local stock_turn_off = NetworkMgr.turnOffWifi
-- Bumped by every attempt and by Wi-Fi off, so a stale poll stops instead of connecting.
local generation = 0

local function withClient(fn)
    local wcli, err = WpaClient.new(NetworkMgr.wpa_supplicant.ctrl_interface)
    if not wcli then error("wpa_supplicant control socket: " .. tostring(err)) end
    local ok, res = pcall(fn, wcli)
    wcli:close()
    if not ok then error(res) end
    return res
end

-- Saved networks without a psk would need a 4096-round PBKDF2 on the UI thread; stock handles those.
local function addSavedNetworks(wcli)
    local added = 0
    for ssid, nw in pairs(NetworkMgr:getAllSavedNetworks().data) do
        local open = nw.password and #nw.password == 0
        if open or nw.psk then
            local id = wcli:addNetwork()
            if not id or id == "FAIL" then error("ADD_NETWORK failed") end
            local ok = wcli:setNetwork(id, "ssid", bin_to_hex(ssid))
            if open then
                ok = ok and wcli:setNetwork(id, "key_mgmt", "NONE")
            else
                ok = ok and wcli:setNetwork(id, "psk", nw.psk)
            end
            if not ok or ok == "FAIL" then error("SET_NETWORK failed for " .. ssid) end
            wcli:enableNetworkByID(id)
            added = added + 1
        end
    end
    return added
end

local function fileExists(path)
    local f = io.open(path, "r")
    if not f then return false end
    f:close()
    return true
end

local function fallBack(mgr, attempt, why)
    logger.warn("fast-wifi: falling back to stock turnOnWifi:", why)
    local ok = stock_turn_on(mgr, attempt.callback, attempt.interactive)
    -- enableWifi already returned, so a stock failure must abort here as it would have there.
    if ok == false and mgr.pending_connection then
        mgr:_abortWifiConnection()
    end
end

local function onAssociated(mgr, attempt)
    local nw = mgr:getCurrentNetwork()
    local ssid = nw and nw.ssid
    logger.info("fast-wifi: associated with", ssid, "after", time.to_s(time.now() - attempt.start), "s")
    os.execute("./obtain-ip.sh &")
    mgr.lease_ssid = ssid
    UIManager:show(InfoMessage:new{
        tag = "NetworkMgr",
        text = T(_("Connected to network %1"), BD.wrap(util.fixUtf8(ssid or "?", "�"))),
        timeout = 3,
    })
    -- Schedules the stock connectivity check, which waits for the address and sends NetworkConnected.
    if attempt.callback then attempt.callback() end
end

local step
step = function(mgr, attempt)
    if attempt.generation ~= generation then return end
    local ok, err = pcall(function()
        if not attempt.networks_added then
            if fileExists(READY_FILE) then
                local added = withClient(addSavedNetworks)
                attempt.networks_added = true
                logger.info("fast-wifi: radio up after", time.to_s(time.now() - attempt.start), "s, added", added, "saved networks")
            end
        else
            local state = withClient(function(wcli) return wcli:getStatus() end)
            if state and state.wpa_state == "COMPLETED" then
                attempt.done = true
            end
        end
    end)
    if not ok then return fallBack(mgr, attempt, err) end
    if attempt.done then return onAssociated(mgr, attempt) end
    local elapsed = time.to_s(time.now() - attempt.start)
    -- Stock runs enable-wifi.sh again; racing ours can start two wpa_supplicants, so it waits for ours.
    if elapsed >= FALLBACK_S and (attempt.networks_added or elapsed >= ENABLE_CAP_S) then
        return fallBack(mgr, attempt, "not associated within " .. FALLBACK_S .. " s")
    end
    UIManager:scheduleIn(POLL_S, step, mgr, attempt)
end

NetworkMgr.turnOnWifi = function(self, complete_callback, interactive)
    if self.wifi_toggle_long_press or self:isWifiOn() then
        return stock_turn_on(self, complete_callback, interactive)
    end
    generation = generation + 1
    local attempt = {
        generation = generation,
        callback = complete_callback,
        interactive = interactive,
        start = time.now(),
    }
    logger.info("fast-wifi: enabling Wi-Fi in the background")
    os.remove(READY_FILE)
    os.execute("(./enable-wifi.sh; echo $? > " .. READY_FILE .. ") &")
    UIManager:scheduleIn(POLL_S, step, self, attempt)
    -- nil: not known yet; enableWifi keeps pending_connection until the connectivity check ends it.
    return nil
end

NetworkMgr.turnOffWifi = function(self, complete_callback)
    generation = generation + 1
    UIManager:unschedule(step)
    return stock_turn_off(self, complete_callback)
end
