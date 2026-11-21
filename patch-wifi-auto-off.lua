-- Wi-Fi turns itself off when unused, so the radio (about 80% of idle wakeups on the Aura ONE) is not left on
-- while reading. Builds on stock auto_disable_wifi (Network > "Disable Wi-Fi connection when inactive"):
-- - on by default (the menu still switches it off),
-- - checked every CHECK_S instead of 5 to 30 minutes, since turning Wi-Fi on again takes ~5 s (fast-wifi),
-- - never within the ink dev hour (guard's dev marker is fresh), so a dev session keeps its connection,
-- - the switch takes effect at once instead of asking for a restart.
-- Wi-Fi turned off by hand stays off: every toggleWifiOff caller is a user action (menu, gesture, Shelf), so it
-- always clears wifi_was_on (no restore on wake or start) and leaves guard/wifi-off, which stops the guard
-- keeper's dev-hour rescue. Any later connection removes the marker. The auto-off clears neither, so the
-- next wake still restores Wi-Fi.
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
if not Device:hasWifiToggle() or not NetworkMgr:getNetworkInterfaceName() then return end

local NetworkListener = require("ui/network/networklistener")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local CHECK_S = 120
-- Stock allows 12 packets per 5 minutes as idle noise (ARP, DHCP); same rate per check.
local NOISE_PACKETS = 5
local GUARD_DIR = lfs.currentdir():match("^(.*)/[^/]+$") .. "/guard"
local DEV_MARKER = GUARD_DIR .. "/dev"
local OFF_BY_HAND = GUARD_DIR .. "/wifi-off"
local DEV_WINDOW_S = 60 * 60

if G_reader_settings:readSetting("auto_disable_wifi") == nil then
    G_reader_settings:makeTrue("auto_disable_wifi")
end

local function devActive()
    local mtime = lfs.attributes(DEV_MARKER, "modification")
    return mtime ~= nil and os.time() - mtime < DEV_WINDOW_S
end

-- Replaces the stock check (stock unschedules it through this same field).
NetworkListener._scheduleActivityCheck = function()
    local tx_packets = NetworkListener:_getTxPackets()
    local last = NetworkListener._last_tx_packets
    if last and tx_packets and tx_packets - last <= NOISE_PACKETS and not devActive() then
        logger.info("wifi-auto-off: idle for", CHECK_S, "s, turning Wi-Fi off")
        -- onNetworkDisconnected unschedules and resets the stats.
        NetworkMgr:disableWifi()
        return
    end
    NetworkListener._last_tx_packets = tx_packets
    UIManager:scheduleIn(CHECK_S, NetworkListener._scheduleActivityCheck)
    NetworkListener._activity_check_scheduled = true
end

local stock_powersave_menu = NetworkMgr.getPowersaveMenuTable
NetworkMgr.getPowersaveMenuTable = function(self)
    local item = stock_powersave_menu(self)
    item.text = "Turn Wi-Fi off when unused"
    item.callback = function()
        G_reader_settings:flipNilOrFalse("auto_disable_wifi")
        NetworkListener:_unscheduleActivityCheck()
        if G_reader_settings:isTrue("auto_disable_wifi") and NetworkMgr:isWifiOn() then
            NetworkListener:_scheduleActivityCheck()
        end
    end
    return item
end

local stock_toggle_off = NetworkMgr.toggleWifiOff
NetworkMgr.toggleWifiOff = function(self, complete_callback)
    local f = io.open(OFF_BY_HAND, "w")
    if f then f:close() else logger.warn("wifi-auto-off: cannot write", OFF_BY_HAND) end
    return stock_toggle_off(self, complete_callback, true)
end

local stock_on_connected = NetworkListener.onNetworkConnected
NetworkListener.onNetworkConnected = function(...)
    os.remove(OFF_BY_HAND)
    return stock_on_connected(...)
end
