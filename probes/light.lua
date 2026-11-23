-- Front light: KOReader's state and the three strings as written.
local p = require("device"):getPowerDevice()
local fl = p.fl
if not fl then return "no front light" end
local function rd(x)
    if not x then return "-" end
    local f = io.open(x .. "/brightness")
    if not f then return "?" end
    local v = f:read("*l"); f:close(); return v
end
return string.format("on=%s b=%s w=%s rgw=%s %s %s", tostring(p:isFrontlightOn()), tostring(p:frontlightIntensity()),
    tostring(p:frontlightWarmth()), rd(fl.frontlight_red), rd(fl.frontlight_green), rd(fl.frontlight_white))
