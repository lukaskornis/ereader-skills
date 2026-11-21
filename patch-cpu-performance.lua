-- ink speed patch: full CPU clock while you use the reader, low clock when it sits idle.
-- On a touch or key the CPU goes to its top frequency (userspace governor, scaling_setspeed); one second
-- after the last input it drops to the lowest. Idle reading then costs no extra wakeups: no timer runs
-- until the next input. Page turns start at full clock, as with the old pinned performance governor
-- (~0.25 s faster than interactive, measured on the Aura ONE 2026-11-15). See ereader-skills/speed-kobo.md.
-- Toggle: Settings > Device > Full CPU speed on touch (setting cpu_performance, on by default). Off uses the
-- saving governor (interactive on Kobo, ondemand on Kindle). Without userspace it pins performance as before.
-- Device.setCPUSaving(on) lets the Shelf's power save take over the governor and give it back.
-- The launcher restores the old governor on exit; standby's resume calls Device:defaultCPUGovernor, which
-- is pointed here so the policy survives it.
local Device = require("device")
local MenuSorter = require("ui/menusorter")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local _ = require("gettext")

local CPUFREQ = "/sys/devices/system/cpu/cpu0/cpufreq/"
local IDLE_S = 1

local function readFile(path)
    local f = io.open(path)
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function writeFile(path, value)
    local f = io.open(path, "w")
    if not f then return end
    f:write(value)
    f:close()
end

local available = readFile(CPUFREQ .. "scaling_available_governors") or ""
if not available:find("performance", 1, true) then return end
local saving_governor = available:find("interactive", 1, true) and "interactive" or "ondemand"

local full_khz, low_khz
for khz in (readFile(CPUFREQ .. "scaling_available_frequencies") or ""):gmatch("%d+") do
    khz = tonumber(khz)
    if not full_khz or khz > full_khz then full_khz = khz end
    if not low_khz or khz < low_khz then low_khz = khz end
end
local can_boost = available:find("userspace", 1, true) and full_khz and low_khz and full_khz > low_khz

local boosting = false
local high = false
local last_input = 0
local power_saving = false

local function setSpeed(khz)
    writeFile(CPUFREQ .. "scaling_setspeed", tostring(khz))
end

local dropTick
dropTick = function()
    local idle = time.to_s(time.now() - last_input)
    if idle < IDLE_S then
        UIManager:scheduleIn(IDLE_S - idle, dropTick)
        return
    end
    high = false
    setSpeed(low_khz)
end

local function raise()
    last_input = time.now()
    if high then return end
    high = true
    setSpeed(full_khz)
    UIManager:scheduleIn(IDLE_S, dropTick)
end

local function onInput()
    if boosting then raise() end
end

local function applyGovernor()
    UIManager:unschedule(dropTick)
    high = false
    boosting = false
    if power_saving or not G_reader_settings:nilOrTrue("cpu_performance") then
        writeFile(CPUFREQ .. "scaling_governor", saving_governor)
        return
    end
    if not can_boost then
        writeFile(CPUFREQ .. "scaling_governor", "performance")
        return
    end
    writeFile(CPUFREQ .. "scaling_governor", "userspace")
    boosting = true
    raise()
end
applyGovernor()

UIManager.event_hook:register("InputEvent", onInput)
Device.defaultCPUGovernor = function() applyGovernor() end
Device.setCPUSaving = function(_, on)
    power_saving = on
    applyGovernor()
end

local cpu_performance_item = {
    text = _("Full CPU speed on touch"),
    help_text = _("Full clock while you use the reader, low clock a second after. Off: the saving governor."),
    checked_func = function() return G_reader_settings:nilOrTrue("cpu_performance") end,
    callback = function()
        G_reader_settings:flipNilOrTrue("cpu_performance")
        applyGovernor()
    end,
}

-- The menu tables are rebuilt with dofile on every menu setup, and MenuSorter consumes them,
-- so the item is added just before each sort.
local original_merge_and_sort = MenuSorter.mergeAndSort
MenuSorter.mergeAndSort = function(self, name, items, order)
    local device = order.device
    if device then
        items.cpu_performance = cpu_performance_item
        local listed = false
        local position = #device + 1
        for i, id in ipairs(device) do
            if id == "cpu_performance" then listed = true end
            if id == "autostandby" then position = i end
        end
        if not listed then table.insert(device, position, "cpu_performance") end
    end
    return original_merge_and_sort(self, name, items, order)
end
