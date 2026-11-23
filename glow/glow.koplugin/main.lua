-- Glow: the front light's colour walks your own ramp (white → yellow → orange → red), and the light
-- follows the room. KOReader's brightness and warmth sliders keep working: warmth is the ramp position.
-- Sensor reads only on events: the first touch after 30 s quiet, and on wake. Nothing runs at idle.
-- A change you make by hand becomes the preset of the nearest scene (dark, lamp, sun), then auto holds 10 min.
-- Turning the light off by hand stops auto until you turn it on again.
-- Hidden on readers without the red, green and white strings; auto hidden without the light sensor.

local Device = require("device")
local MenuSorter = require("ui/menusorter")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local time = require("ui/time")
local _ = require("gettext")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
-- While a plugin loads, package.path holds only its own folder, so the shared kit is added by hand.
local PLUGINS = DIR:match("^(.*/)[^/]+/$")
if not package.path:find("paperkit.koplugin", 1, true) then
    package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
end
local Logic = dofile(DIR .. "logic.lua")

local SENSOR = "/sys/bus/i2c/devices/0-005a/psals_data"
local QUIET_S = 30
local MANUAL_HOLD_S = 10 * 60
-- Lets the touch's own repaint, or the wake-up light ramp, finish before the read.
local READ_DELAY_S = 1.5
local FADE_S = 3
local FADE_TICK_S = 0.05

local powerd = Device:hasFrontlight() and Device:getPowerDevice()
local fl = powerd and powerd.fl
if not (fl and fl.frontlight_red and fl.frontlight_green and fl.frontlight_white) then
    return { disabled = true }
end

local has_sensor = false
do
    local probe = io.open(SENSOR, "r")
    if probe then
        has_sensor = true
        probe:close()
    end
end

-- Originals are kept across hot reloads, so a reload wraps them again instead of wrapping our own wrappers.
local orig = rawget(_G, "GLOW_ORIGINALS")
if not orig then
    orig = {
        setNaturalBrightness = fl.setNaturalBrightness,
        setWarmth = powerd.setWarmth,
        updateResumeFrontlightState = powerd.updateResumeFrontlightState,
        handleInputEvent = UIManager.handleInputEvent,
        broadcastEvent = UIManager.broadcastEvent,
        mergeAndSort = MenuSorter.mergeAndSort,
    }
    rawset(_G, "GLOW_ORIGINALS", orig)
end
if orig.stop then orig.stop() end

local config
local function cfg()
    if not config then config = G_reader_settings:readSetting("glow") or Logic.defaults() end
    return config
end
local function save() G_reader_settings:saveSetting("glow", cfg()) end
local function autoOn() return has_sensor and cfg().auto ~= false end

local function round(x) return math.floor(x + 0.5) end

-- Each write is ~6 ms, so only strings that changed are written.
local written = {}
local function setString(path, v)
    local old = written[path]
    if old == v then return end
    if old == nil or (old > 0) ~= (v > 0) then
        ffiUtil.writeToSysfs(v > 0 and 31 or 0, path .. "/bl_power")
    end
    ffiUtil.writeToSysfs(v, path .. "/brightness")
    written[path] = v
end

local function show(b, t)
    local r, g, w = Logic.channels(cfg(), b, t)
    setString(fl.frontlight_red, r)
    setString(fl.frontlight_green, g)
    setString(fl.frontlight_white, w)
end

local fade
local function stopFade()
    if not fade then return end
    UIManager:unschedule(fade.tick)
    fade = nil
end
orig.stop = stopFade

-- Every KOReader light path (sliders, gestures, on/off ramps, suspend) ends here; warmth is native 0..100.
fl.setNaturalBrightness = function(self, b, w)
    stopFade()
    self.current_brightness = b or self.current_brightness
    self.current_warmth = w or self.current_warmth
    show(self.current_brightness, self.current_warmth / powerd.fl_warmth_max)
end

local committing = false
-- Hands a finished fade to KOReader's own state, so its sliders and on/off toggle start from it.
-- The on/off switch is set directly: KOReader's turn-on and turn-off ramps would flash the light.
local function commit(b, w)
    committing = true
    fl.current_brightness, fl.current_warmth = b, w
    powerd:setWarmth(powerd:fromNativeWarmth(w))
    if b == 0 then
        if powerd:isFrontlightOn() then
            powerd.hw_intensity = 0
            powerd.is_fl_on = false
            powerd:stateChanged()
        end
    elseif powerd:isFrontlightOn() then
        powerd:setIntensity(b)
    else
        powerd.fl_intensity, powerd.hw_intensity = b, b
        powerd.is_fl_on = true
        powerd:stateChanged()
    end
    committing = false
    if orig.on_change then orig.on_change() end
end

local function fadeTo(b1, w1)
    stopFade()
    local b0 = powerd:isFrontlightOn() and fl.current_brightness or 0
    local wmax = powerd.fl_warmth_max
    local t0, t1 = fl.current_warmth / wmax, w1 / wmax
    local start = time.now()
    fade = {}
    fade.tick = function()
        local k = time.to_s(time.now() - start) / FADE_S
        if k >= 1 then
            fade = nil
            show(b1, t1)
            commit(b1, w1)
            return
        end
        show(Logic.fade(b0, t0, b1, t1, k))
        UIManager:scheduleIn(FADE_TICK_S, fade.tick)
    end
    fade.tick()
end

local function readVis()
    local f = io.open(SENSOR, "r")
    if not f then return nil end
    local line = f:read("*l")
    f:close()
    return (Logic.parseSensor(line))
end

local function sampleVis()
    local a, b, c = readVis(), readVis(), readVis()
    if not (a and b and c) then return nil end
    return Logic.median3(a, b, c)
end

local held_until = 0
-- Survives a restart, so a light we turned off isn't mistaken for one you turned off.
local auto_off = G_reader_settings:isTrue("glow_auto_off")
local user_off = not powerd:isFrontlightOn() and not auto_off
local last_check = 0
local scheduled = false

local function setAutoOff(off)
    auto_off = off
    G_reader_settings:saveSetting("glow_auto_off", off or nil)
end

local function check()
    scheduled = false
    if not autoOn() or user_off or time.now() < held_until then return end
    local vis = sampleVis()
    if not vis then return end
    local tb, tt = Logic.target(cfg(), vis)
    local wmax = powerd.fl_warmth_max
    local b, w = round(tb), round(tt * wmax)
    local cur_b = powerd:isFrontlightOn() and fl.current_brightness or 0
    local nb, nt = Logic.decide(cur_b, fl.current_warmth / wmax, b, w / wmax)
    if not nb then return end
    setAutoOff(nb == 0)
    fadeTo(nb, round(nt * wmax))
end

local function scheduleCheck()
    if scheduled then return end
    scheduled = true
    UIManager:scheduleIn(READ_DELAY_S, check)
end
UIManager:unschedule(orig.check or check)
orig.check = check

-- A light set by hand becomes the preset of the scene nearest the room light.
local function learnFromHand()
    stopFade()
    setAutoOff(false)
    user_off = not powerd:isFrontlightOn()
    if user_off or not autoOn() then return end
    local vis = sampleVis()
    if not vis then return end
    Logic.learn(cfg(), vis, fl.current_brightness, fl.current_warmth / powerd.fl_warmth_max)
    save()
    held_until = time.now() + time.s(MANUAL_HOLD_S)
end

-- Interactive brightness changes (light dialog, gestures, swipes) end with this call; ours never do.
powerd.updateResumeFrontlightState = function(this, ...)
    orig.updateResumeFrontlightState(this, ...)
    learnFromHand()
end

-- Warmth changes don't call updateResumeFrontlightState, so they are caught here.
powerd.setWarmth = function(this, ...)
    local changed = orig.setWarmth(this, ...)
    if changed and not committing then learnFromHand() end
    return changed
end

UIManager.handleInputEvent = function(this, ev)
    local now = time.now()
    if now - last_check >= time.s(QUIET_S) then
        last_check = now
        scheduleCheck()
    end
    return orig.handleInputEvent(this, ev)
end

UIManager.broadcastEvent = function(this, event)
    if event.handler == "onResume" then
        -- An auto-off light comes back on at wake (KOReader restores fl_was_on); the check turns it off again.
        last_check = time.now()
        scheduleCheck()
    end
    return orig.broadcastEvent(this, event)
end

local api
local Panel = dofile(DIR .. "panel.lua")
local function openPanel()
    UIManager:show(Panel:new{ api = api })
end


local function setAuto(on)
    cfg().auto = on
    save()
    held_until = 0
    if autoOn() then
        scheduleCheck()
    elseif auto_off then
        setAutoOff(false)
        powerd:turnOnFrontlight()
    end
end

local function setRedder(on)
    cfg().redder = on
    save()
    if powerd:isFrontlightOn() then fl:setNaturalBrightness(nil, nil) end
end

-- What the panel reads and calls. Its changes go through powerd like KOReader's own light dialog,
-- so they are learned the same way.
local last_vis
local previewing = false
local function currentB() return powerd:isFrontlightOn() and round(fl.current_brightness) or 0 end
local function currentW() return round(powerd:frontlightWarmth()) end

api = {}
-- Called after a fade lands, so an open panel repaints.
function api.watch(fn) orig.on_change = fn end
function api.readVis()
    last_vis = sampleVis()
    return last_vis
end
function api.state()
    local c = cfg()
    return { b = currentB(), w = currentW(), auto = autoOn(), redder = c.redder, scenes = c.scenes,
        stops = c.stops, stop_names = Logic.STOP_NAMES,
        nearest = last_vis and Logic.nearestScene(c, last_vis) }
end
function api.nearestStop(t) return round(t * (#cfg().stops - 1)) + 1 end
function api.setBrightness(b)
    if b == 0 then
        powerd:turnOffFrontlight()
    elseif powerd:isFrontlightOn() then
        powerd:setIntensity(b)
    else
        powerd.fl_intensity = b
        powerd:turnOnFrontlight()
    end
    powerd:updateResumeFrontlightState()
end
function api.setWarmth(w) powerd:setWarmth(w) end
function api.teach(scene)
    local vis = sampleVis()
    if not vis then return end
    last_vis = vis
    Logic.teach(cfg(), scene, vis)
    save()
    held_until, user_off = 0, false
    local tb, tt = Logic.target(cfg(), vis)
    local wmax = powerd.fl_warmth_max
    setAutoOff(round(tb) == 0)
    fadeTo(round(tb), round(tt * wmax))
end
function api.storeScene(scene)
    local s = cfg().scenes[scene]
    s.b, s.t = currentB(), currentW() / powerd.fl_warmth_max
    save()
end
api.setAuto = setAuto
api.setRedder = setRedder
-- The light shows one stop at a readable brightness while it is edited.
function api.previewStop(i)
    stopFade()
    previewing = true
    local preview = { stops = { cfg().stops[i] }, redder = false }
    local r, g, w = Logic.channels(preview, math.max(currentB(), 20), 0)
    setString(fl.frontlight_red, r)
    setString(fl.frontlight_green, g)
    setString(fl.frontlight_white, w)
end
function api.endPreview()
    if not previewing then return end
    previewing = false
    if powerd:isFrontlightOn() then fl:setNaturalBrightness(nil, nil) else show(0, 0) end
end
function api.setStop(i, key, v)
    cfg().stops[i][key] = v
    save()
    api.previewStop(i)
end
function api.resetStops()
    cfg().stops = Logic.defaults().stops
    save()
end

local glow_menu = {
    text = _("Glow"),
    sub_item_table = {
        { text = _("Open Glow"), callback = openPanel, separator = true },
        {
            text = _("Follow the room"),
            help_text = _("The front light follows the room light. It learns from each change you make, and waits 10 minutes after one."),
            enabled_func = function() return has_sensor end,
            checked_func = autoOn,
            callback = function() setAuto(not autoOn()) end,
        },
        {
            text = _("Redder when dim"),
            help_text = _("The dimmer the light, the further its colour slides toward red."),
            checked_func = function() return cfg().redder end,
            callback = function() setRedder(not cfg().redder) end,
        },
    },
}

-- The menu tables are rebuilt on every menu setup and MenuSorter consumes them, so the item goes in before each sort.
MenuSorter.mergeAndSort = function(self, name, items, order)
    local device = order.device
    if device then
        items.glow = glow_menu
        local listed = false
        for _i, id in ipairs(device) do
            if id == "glow" then listed = true end
        end
        if not listed then table.insert(device, "glow") end
    end
    return orig.mergeAndSort(self, name, items, order)
end

-- The light KOReader set at start used its own colour formula.
if powerd:isFrontlightOn() then fl:setNaturalBrightness(nil, nil) end

return WidgetContainer:extend{
    name = "glow",
    open = function() openPanel() end,
}
