-- Emulator stand-in for a Kobo's natural light, so Glow runs on the Mac. Installed by `emu` as
-- patches/2-emu-light.lua; never put it on a reader. The R/G/W channels are files under /tmp/emu-light/,
-- read them to check what the light would show.
local Device = require("device")

local DIR = "/tmp/emu-light"
local fl = {}
for _, c in ipairs{ "red", "green", "white" } do
    os.execute("mkdir -p " .. DIR .. "/" .. c)
    fl["frontlight_" .. c] = DIR .. "/" .. c
end
fl.current_brightness, fl.current_warmth = 50, 50
function fl:setNaturalBrightness(b, w)
    self.current_brightness = b or self.current_brightness
    self.current_warmth = w or self.current_warmth
end

local powerd = Device:getPowerDevice()
powerd.fl = fl
powerd.fl_min, powerd.fl_max, powerd.fl_warmth_min, powerd.fl_warmth_max = 0, 100, 0, 100
powerd.fl_intensity, powerd.hw_intensity, powerd.is_fl_on = 50, 50, true
function powerd:setIntensityHW(intensity)
    self.hw_intensity = intensity
    self.fl:setNaturalBrightness(intensity, nil)
end
function powerd:setWarmthHW(warmth) self.fl:setNaturalBrightness(nil, warmth) end
function powerd:frontlightIntensityHW() return self.hw_intensity end
Device.hasFrontlight = function() return true end
Device.hasNaturalLight = function() return true end
