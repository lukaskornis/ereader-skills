-- The power LED tells you what the reader is doing in the background: it blinks while Wi-Fi connects,
-- stays on while a book downloads (Shelf's Send) or `ink push` copies a file, and flashes once for each
-- `ink eval` or `ink sh`. Afterwards it goes back to the charging state. Event-driven: nothing runs at idle.
-- Settings > Device > LED signals turns it off. Hidden on readers without a writable LED.
-- Installed as patches/2-led-signals.lua; after 2-ink-eval.lua, so its input hook sees the ink kicks first.
local Device = require("device")
local MenuSorter = require("ui/menusorter")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local _ = require("gettext")

-- KOReader finds the knob at init even where it won't drive the charging LED (the Aura ONE).
local ntx_knob, linux_knob = Device.ntx_lit_sysfs_knob, Device.charging_led_sysfs_knob
if not (ntx_knob or linux_knob) then return end

local MSC_RAW = 3
local EVAL_MAGIC, FLASH_MAGIC, HOLD_MAGIC, RELEASE_MAGIC = 0x494E4B, 0x494E4C, 0x494E48, 0x494E4F -- INK, INL, INH, INO
local FLASH_S = 0.12
local BLINK_ON_S, BLINK_OFF_S = 0.15, 0.85
-- Gives up on a stuck connect or a push whose release never came (ssh dropped).
local BLINK_MAX_S, HOLD_MAX_S = 60, 120

local function enabled() return G_reader_settings:nilOrTrue("led_signals") end

-- Same writes as Kobo:_NTXChargingLEDToggle (ch = channel, cur = current, dc = duty cycle).
local function setLed(on)
    if linux_knob then
        ffiUtil.writeToSysfs(on and "1" or "0", linux_knob)
        return
    end
    local f = io.open(ntx_knob, "w")
    if not f then return end
    f:setvbuf("no")
    local first = on and (Device.led_uses_channel_3 and 3 or 4) or 3
    local last = on and 4 or 5
    for ch = first, last do
        f:write("ch " .. ch)
        f:write("cur 1")
        f:write(on and "dc 63" or "dc 0")
    end
    f:close()
end

local function chargingLit()
    local powerd = Device.powerd
    return G_reader_settings:nilOrTrue("enable_charging_led") and powerd:isCharging() and not powerd:isCharged()
end

-- Highest wins: a hold (download, push) over a Wi-Fi blink over a one-off flash.
local holding, blinking, blink_on = false, false, false

local function settle()
    local lit = holding or (blinking and blink_on) or chargingLit()
    setLed(lit)
    -- Keeps KOReader's own toggle in step, so its next charging change isn't skipped as "already so".
    Device.charging_led_state = lit
end

local function stopBlink()
    if not blinking then return end
    blinking = false
    UIManager:unschedule(stopBlink)
    settle()
end

local function blinkStep()
    if not blinking then return end
    blink_on = not blink_on
    if not holding then setLed(blink_on) end
    UIManager:scheduleIn(blink_on and BLINK_ON_S or BLINK_OFF_S, blinkStep)
end

local function startBlink()
    if blinking or not enabled() then return end
    blinking, blink_on = true, false
    blinkStep()
    UIManager:scheduleIn(BLINK_MAX_S, stopBlink)
end

local function release()
    if not holding then return end
    holding = false
    UIManager:unschedule(release)
    settle()
end

local function hold()
    if not enabled() then return end
    holding = true
    setLed(true)
    UIManager:unschedule(release)
    UIManager:scheduleIn(HOLD_MAX_S, release)
end

local function flash()
    if holding or blinking or not enabled() then return end
    setLed(not chargingLit())
    UIManager:scheduleIn(FLASH_S, settle)
end

local input = Device.input
local handleMiscEv = input.handleMiscEv
input.handleMiscEv = function(this, ev)
    if ev.code == MSC_RAW then
        if ev.value == FLASH_MAGIC then flash() return end
        if ev.value == HOLD_MAGIC then hold() return end
        if ev.value == RELEASE_MAGIC then release() return end
        if ev.value == EVAL_MAGIC then flash() end
    end
    return handleMiscEv(this, ev)
end

-- NetworkConnecting covers interactive connects; resume restores Wi-Fi without it.
local NetworkMgr = require("ui/network/manager")
local restoreWifiAsync = NetworkMgr.restoreWifiAsync
if restoreWifiAsync then
    NetworkMgr.restoreWifiAsync = function(...)
        startBlink()
        return restoreWifiAsync(...)
    end
end
local abortWifiConnection = NetworkMgr._abortWifiConnection
if abortWifiConnection then
    NetworkMgr._abortWifiConnection = function(...)
        stopBlink()
        return abortWifiConnection(...)
    end
end

local Listener = { name = "led_signals" }
function Listener:onNetworkConnecting() startBlink() end
function Listener:onNetworkConnected() stopBlink() end
function Listener:onNetworkDisconnected() stopBlink() end
function Listener:onCharging() settle() end
function Listener:onNotCharging() settle() end
function Listener:onSuspend() stopBlink() release() end
-- Broadcasts reach widgets on the stack; a hidden zero-size widget would be painted. Hook the broadcast instead.
local broadcastEvent = UIManager.broadcastEvent
UIManager.broadcastEvent = function(this, event)
    local handler = Listener["on" .. event.handler:sub(3)]
    if handler then handler(Listener) end
    return broadcastEvent(this, event)
end

-- Shelf's Send: the LED stays on while the book downloads. bookdrop loads with the Shelf, after this patch.
local function wrapBookdrop(Bookdrop)
    local download = Bookdrop.download
    Bookdrop.download = function(...)
        hold()
        -- The download blocks the UI loop, so the light is written before it starts.
        local results = { pcall(download, ...) }
        release()
        if not results[1] then error(results[2], 0) end
        return unpack(results, 2)
    end
end
local require_orig = require
require = function(name) -- luacheck: ignore
    local module = require_orig(name)
    if name == "bookdrop" then
        require = require_orig -- luacheck: ignore
        wrapBookdrop(module)
    end
    return module
end

local led_item = {
    text = _("LED signals"),
    help_text = _("The power light blinks while Wi-Fi connects, stays on while a book arrives, and flashes on remote commands."),
    checked_func = enabled,
    callback = function()
        G_reader_settings:flipNilOrTrue("led_signals")
        stopBlink()
        release()
        settle()
    end,
}

-- The menu tables are rebuilt on every menu setup and MenuSorter consumes them, so the item goes in before each sort.
local mergeAndSort = MenuSorter.mergeAndSort
MenuSorter.mergeAndSort = function(self, name, items, order)
    local device = order.device
    if device then
        items.led_signals = led_item
        local listed = false
        for _i, id in ipairs(device) do
            if id == "led_signals" then listed = true end
        end
        if not listed then table.insert(device, "led_signals") end
    end
    return mergeAndSort(self, name, items, order)
end
