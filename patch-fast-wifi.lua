-- Kobo: turning Wi-Fi on no longer freezes the UI. Stock NetworkMgr:turnOnWifi runs enable-wifi.sh,
-- scans, authenticates and runs obtain-ip.sh on the UI thread. Here the radio comes up in the background,
-- KOReader's saved networks (settings/network.lua) are handed to wpa_supplicant without a scan, and a
-- 0.1 s poll waits for it to associate.
-- Faster still: Wi-Fi off keeps the DHCP lease, so the next on rebinds it in one round trip instead of a
-- fresh DISCOVER (which the router answers only after a ~3 s ping check); on 8189fs the radio comes up
-- without enable-wifi.sh's fixed sleeps, and wpa_supplicant starts with no network enabled, so no
-- full scan is running when the saved networks arrive.
-- Tried and dropped: caching the last channel (scan_freq). wext ignores it; association took 4.2 s either way.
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
local POLL_S = 0.1
local READY_FILE = "/tmp/fast-wifi.ready"
local SCRIPT = "/tmp/fast-wifi.sh"
local QUIET_CONF = "/tmp/fast-wifi.conf"
local DHCPCD = "/sbin/dhcpcd"
local INTERFACE = os.getenv("INTERFACE") or "eth0"
-- Only the module whose bring-up was timed on a device takes the trimmed path; others run enable-wifi.sh.
local TRIMMED = os.getenv("WIFI_MODULE") == "8189fs"

-- enable: enable-wifi.sh's default branch without its fixed sleeps (ifconfig up is retried instead; the
-- driver loads its firmware during up), starting wpa_supplicant with the conf given as $2.
-- dhcp: obtain-ip.sh without release-ip.sh, whose dhcpcd -k would delete the saved lease.
-- Both close inherited fds first, as the stock scripts do, so the daemons don't hold KOReader's sockets
-- and files (USBMS).
local SCRIPT_TEXT = [[
#!/bin/sh
self=$(readlink -f "$0")
for fd in /proc/$$/fd/*; do
    id=${fd##*/}
    { [ "$id" -gt 2 ] && [ -e "$fd" ] && [ ! -p "$fd" ]; } || continue
    path=$(readlink -f "$fd")
    if [ -S "$fd" ] || { [ "$path" != /dev/tty ] && [ "$path" != "$self" ] && [ "$fd" != "$path" ]; }; then
        eval "exec $id>&-"
    fi
done

enable() {
    KMOD_PATH="/drivers/${PLATFORM}/wifi"
    if ! grep -q "^sdio_wifi_pwr " /proc/modules; then
        if [ -e "${KMOD_PATH}/sdio_wifi_pwr.ko" ]; then
            if [ -n "${CPUFREQ_DVFS}" ]; then
                echo "userspace" >"/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
                echo "1" >"/sys/devices/platform/mxc_dvfs_core.0/enable"
            fi
            insmod "${KMOD_PATH}/sdio_wifi_pwr.ko"
        else
            ./luajit frontend/device/kobo/ntx_io.lua 208 1
        fi
    fi
    if ! grep -q "^${WIFI_MODULE} " /proc/modules; then
        if [ -e "${KMOD_PATH}/${WIFI_MODULE}.ko" ]; then
            insmod "${KMOD_PATH}/${WIFI_MODULE}.ko"
        else
            insmod "/drivers/${PLATFORM}/${WIFI_MODULE}.ko"
        fi
    fi
    i=0
    until ifconfig "${INTERFACE}" up 2>/dev/null; do
        i=$((i + 1))
        [ $i -ge 50 ] && return 1
        usleep 100000
    done
    pkill -0 wpa_supplicant && return 0
    extra=""
    [ -f "/mnt/onboard/.kobo/wpa_supplicant.conf" ] || extra="-s"
    i=0
    until wpa_supplicant -D wext ${extra} -i "${INTERFACE}" -c "$1" -C /var/run/wpa_supplicant -B; do
        i=$((i + 1))
        [ $i -ge 5 ] && return 1
        usleep 200000
    done
}

case "$1" in
    enable) enable "$2" ;;
    dhcp)
        dhcpcd -x "${INTERFACE}" >/dev/null 2>&1
        dhcpcd -d -t 30 -w "${INTERFACE}"
        ;;
esac
]]

local stock_turn_on = NetworkMgr.turnOnWifi
local stock_turn_off = NetworkMgr.turnOffWifi
-- Bumped by every attempt and by Wi-Fi off, so a stale poll stops instead of connecting.
local generation = 0

local function fileExists(path)
    local f = io.open(path, "r")
    if not f then return false end
    f:close()
    return true
end

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local function writeFile(path, text)
    local f, err = io.open(path, "w")
    if not f then error("cannot write " .. path .. ": " .. tostring(err)) end
    f:write(text)
    f:close()
end

local function withClient(fn)
    local wcli, err = WpaClient.new(NetworkMgr.wpa_supplicant.ctrl_interface)
    if not wcli then error("wpa_supplicant control socket: " .. tostring(err)) end
    local ok, res = pcall(fn, wcli)
    wcli:close()
    if not ok then error(res) end
    return res
end

local function stockConfPath()
    if fileExists("/mnt/onboard/.kobo/wpa_supplicant.conf") then
        return "/mnt/onboard/.kobo/wpa_supplicant.conf"
    end
    return "/etc/wpa_supplicant/wpa_supplicant.conf"
end

-- A network the conf leaves enabled makes wpa_supplicant scan every channel at start, so the copy it starts
-- with has every network disabled. Returns the ids (file order) of the ones to enable later.
local function writeQuietConf()
    local text = readFile(stockConfPath())
    if not text then error("cannot read " .. stockConfPath()) end
    local out, enabled, id, block = {}, {}, -1, nil
    for line in text:gmatch("([^\n]*)\n?") do
        if line:match("^%s*network={") then
            id = id + 1
            block = { id = id, on = true }
        elseif block and line:match("^%s*}") then
            if block.on then table.insert(enabled, block) end
            table.insert(out, "\tdisabled=1")
            block = nil
        elseif block then
            if line:match("^%s*disabled=1") then block.on = false end
        end
        table.insert(out, line)
    end
    writeFile(QUIET_CONF, table.concat(out, "\n"))
    return enabled
end

-- Saved networks without a psk would need a 4096-round PBKDF2 on the UI thread; stock handles those.
local function usable(nw)
    return nw and (nw.psk or (nw.password and #nw.password == 0))
end

local function addNetwork(wcli, ssid, nw)
    local id = wcli:addNetwork()
    if not id or id == "FAIL" then error("ADD_NETWORK failed") end
    local ok = wcli:setNetwork(id, "ssid", bin_to_hex(ssid))
    if nw.psk then
        ok = ok and wcli:setNetwork(id, "psk", nw.psk)
    else
        ok = ok and wcli:setNetwork(id, "key_mgmt", "NONE")
    end
    if not ok or ok == "FAIL" then error("SET_NETWORK failed for " .. ssid) end
    wcli:enableNetworkByID(id)
    return id
end

local function addSavedNetworks(wcli, attempt)
    for _, conf_nw in ipairs(attempt.conf_enabled) do
        wcli:enableNetworkByID(conf_nw.id)
    end
    local added = 0
    for ssid, nw in pairs(NetworkMgr:getAllSavedNetworks().data) do
        if usable(nw) then
            addNetwork(wcli, ssid, nw)
            added = added + 1
        end
    end
    attempt.networks_added = true
    return added
end

local function fallBack(mgr, attempt, why)
    logger.warn("fast-wifi: falling back to stock turnOnWifi:", why)
    -- Stock only adds KOReader's networks, so the conf networks the quiet conf disabled are enabled here.
    if not attempt.networks_added and #attempt.conf_enabled > 0 then
        pcall(withClient, function(wcli)
            for _, conf_nw in ipairs(attempt.conf_enabled) do wcli:enableNetworkByID(conf_nw.id) end
        end)
    end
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
    if fileExists(DHCPCD) then
        os.execute("sh " .. SCRIPT .. " dhcp >/dev/null 2>&1 &")
    else
        os.execute("./obtain-ip.sh &")
    end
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
            local rc = readFile(READY_FILE)
            if not rc then return end
            if not rc:match("^0") then error("Wi-Fi bring-up failed with " .. rc:gsub("%s", "")) end
            local added = withClient(function(wcli) return addSavedNetworks(wcli, attempt) end)
            logger.info("fast-wifi: radio up after", time.to_s(time.now() - attempt.start), "s, added", added, "saved networks")
            return
        end
        local state = withClient(function(wcli) return wcli:getStatus() end)
        if state and state.wpa_state == "COMPLETED" then
            attempt.done = true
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
        conf_enabled = {},
    }
    os.remove(READY_FILE)
    local ok, err = pcall(function()
        writeFile(SCRIPT, SCRIPT_TEXT)
        if TRIMMED then attempt.conf_enabled = writeQuietConf() end
    end)
    if not ok then
        logger.warn("fast-wifi: stock turnOnWifi:", err)
        return stock_turn_on(self, complete_callback, interactive)
    end
    logger.info("fast-wifi: enabling Wi-Fi in the background")
    local enable = TRIMMED and ("sh " .. SCRIPT .. " enable " .. QUIET_CONF) or "./enable-wifi.sh"
    os.execute("(" .. enable .. "; echo $? > " .. READY_FILE .. ") &")
    UIManager:scheduleIn(POLL_S, step, self, attempt)
    -- nil: not known yet; enableWifi keeps pending_connection until the connectivity check ends it.
    return nil
end

NetworkMgr.turnOffWifi = function(self, complete_callback)
    generation = generation + 1
    UIManager:unschedule(step)
    -- Stop dhcpcd without a release: stock's dhcpcd -k deletes the lease, and the next on would wait for a
    -- fresh one.
    if fileExists(DHCPCD) then os.execute(DHCPCD .. " -x " .. INTERFACE .. " >/dev/null 2>&1") end
    return stock_turn_off(self, complete_callback)
end
