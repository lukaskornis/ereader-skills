-- Ambient light sensor: visible and IR raw counts (~256 = no light).
local f = io.open("/sys/bus/i2c/devices/0-005a/psals_data")
if not f then return "no sensor" end
local line = f:read("*l"); f:close()
return line
