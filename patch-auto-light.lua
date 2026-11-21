-- Auto light: the front light follows the room light, read from the ambient light sensor.
-- Reads only on events: the first touch after 30 s quiet, and on wake. Nothing runs at idle.
-- Each time you set the light yourself it learns that level for that room light, and holds off 10 min.
-- Turning the light off by hand stops it until you turn the light on again.
-- Settings > Device > Auto light turns it off. Hidden on readers without the sensor or a front light.
-- Installed as patches/2-auto-light.lua.

local Logic = {}

-- Raw visible-light counts (Si1145 on the Aura ONE) → front light 0-100. Dark keeps a dim light,
-- a lamp-lit room more, daylight none. Learned points replace these as you adjust.
Logic.DEFAULT_POINTS = { { 260, 6 }, { 1900, 21 }, { 6000, 10 }, { 15000, 0 } }
-- A learned point replaces any point whose light level is within this ratio.
Logic.MERGE_RATIO = 1.5
-- Smaller changes are skipped, so the light doesn't twitch between two close levels.
Logic.MIN_STEP = 3

function Logic.target(points, vis)
    local x = math.log(math.max(vis, 1))
    local first, last = points[1], points[#points]
    if x <= math.log(first[1]) then return first[2] end
    if x >= math.log(last[1]) then return last[2] end
    for i = 2, #points do
        local a, b = points[i - 1], points[i]
        local xa, xb = math.log(a[1]), math.log(b[1])
        if x <= xb then
            local t = (x - xa) / (xb - xa)
            return math.floor(a[2] + (b[2] - a[2]) * t + 0.5)
        end
    end
    return last[2]
end

function Logic.learn(points, vis, level)
    vis = math.max(vis, 1)
    local kept = {}
    for _, p in ipairs(points) do
        local ratio = p[1] > vis and p[1] / vis or vis / p[1]
        if ratio >= Logic.MERGE_RATIO then kept[#kept + 1] = p end
    end
    kept[#kept + 1] = { vis, level }
    table.sort(kept, function(a, b) return a[1] < b[1] end)
    return kept
end

-- The level to set now, or nil to leave the light as it is.
function Logic.decide(current, target)
    if target == current then return nil end
    if target == 0 or math.abs(target - current) >= Logic.MIN_STEP then return target end
    return nil
end

-- Median of three reads: one stray sample can't move the light.
function Logic.median3(a, b, c)
    if a > b then a, b = b, a end
    if b > c then b = c end
    return a > b and a or b
end

if rawget(_G, "AUTO_LIGHT_LOGIC_ONLY") then return Logic end

local Device = require("device")
local MenuSorter = require("ui/menusorter")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local _ = require("gettext")

local SENSOR = "/sys/bus/i2c/devices/0-005a/psals_data"
local QUIET_S = 30
local MANUAL_HOLD_S = 10 * 60
-- Lets the touch's own repaint, or the wake-up light ramp, finish before the read.
local READ_DELAY_S = 1.5

if not Device:hasFrontlight() then return end
local probe = io.open(SENSOR, "r")
if not probe then return end
probe:close()

local powerd = Device:getPowerDevice()

local function enabled() return G_reader_settings:nilOrTrue("auto_light") end

local function points()
    return G_reader_settings:readSetting("auto_light_points") or Logic.DEFAULT_POINTS
end

local function readVis()
    local f = io.open(SENSOR, "r")
    if not f then return nil end
    local line = f:read("*l")
    f:close()
    return line and tonumber(line:match("^(%d+)"))
end

local function sampleVis()
    local a, b, c = readVis(), readVis(), readVis()
    if not (a and b and c) then return nil end
    return Logic.median3(a, b, c)
end

local held_until = 0
-- Survives a restart, so a light we turned off isn't mistaken for one you turned off.
local auto_off = G_reader_settings:isTrue("auto_light_off")
local user_off = not powerd:isFrontlightOn() and not auto_off
local last_check = 0
local scheduled = false

local function setAutoOff(off)
    auto_off = off
    G_reader_settings:saveSetting("auto_light_off", off or nil)
end

local function check()
    scheduled = false
    if not enabled() or user_off or time.now() < held_until then return end
    local vis = sampleVis()
    if not vis then return end
    local current = powerd:frontlightIntensity()
    local level = Logic.decide(current, Logic.target(points(), vis))
    if not level then return end
    if level == 0 then
        powerd:turnOffFrontlight()
        setAutoOff(true)
        return
    end
    setAutoOff(false)
    powerd:setIntensity(level)
end

local function scheduleCheck()
    if scheduled then return end
    scheduled = true
    UIManager:scheduleIn(READ_DELAY_S, check)
end

-- Every interactive light change (front light dialog, gestures, swipes) ends with this call; ours never do.
local updateResumeFrontlightState = powerd.updateResumeFrontlightState
powerd.updateResumeFrontlightState = function(this, ...)
    updateResumeFrontlightState(this, ...)
    setAutoOff(false)
    user_off = not this:isFrontlightOn()
    if user_off or not enabled() then return end
    local vis = sampleVis()
    if not vis then return end
    G_reader_settings:saveSetting("auto_light_points", Logic.learn(points(), vis, this:frontlightIntensity()))
    held_until = time.now() + time.s(MANUAL_HOLD_S)
end

local handleInputEvent = UIManager.handleInputEvent
UIManager.handleInputEvent = function(this, ev)
    local now = time.now()
    if now - last_check >= time.s(QUIET_S) then
        last_check = now
        scheduleCheck()
    end
    return handleInputEvent(this, ev)
end

local broadcastEvent = UIManager.broadcastEvent
UIManager.broadcastEvent = function(this, event)
    if event.handler == "onResume" then
        -- An auto-off light comes back on at wake (KOReader restores fl_was_on); the check turns it off again.
        last_check = time.now()
        scheduleCheck()
    end
    return broadcastEvent(this, event)
end

local auto_light_item = {
    text = _("Auto light"),
    help_text = _("The front light follows the room light. It learns from each change you make, and waits 10 minutes after one."),
    checked_func = enabled,
    callback = function()
        G_reader_settings:flipNilOrTrue("auto_light")
        held_until = 0
        if enabled() then
            scheduleCheck()
        elseif auto_off then
            setAutoOff(false)
            powerd:turnOnFrontlight()
        end
    end,
}

-- The menu tables are rebuilt on every menu setup and MenuSorter consumes them, so the item goes in before each sort.
local mergeAndSort = MenuSorter.mergeAndSort
MenuSorter.mergeAndSort = function(self, name, items, order)
    local device = order.device
    if device then
        items.auto_light = auto_light_item
        local listed = false
        for _i, id in ipairs(device) do
            if id == "auto_light" then listed = true end
        end
        if not listed then table.insert(device, "auto_light") end
    end
    return mergeAndSort(self, name, items, order)
end
