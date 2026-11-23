-- Real refresh durations on this panel: toggles a strip at the bottom and times each waveform to completion,
-- including the first A2 after a 1.5 s idle (panel power-up). Stores them for `ink replay --count`.
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local time = require("ui/time")
local x, w, h = 100, 600, 60
local y = Screen:getHeight() - 2 * h
local c = 0
local function run(method)
    c = 1 - c
    Screen.bb:paintRect(x, y, w, h, c == 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
    local t = time.now()
    Screen[method](Screen, x, y, w, h)
    Screen:refreshWaitForLast()
    return time.to_ms(time.now() - t)
end
ffiutil.usleep(1500000)
local wake = run("refreshA2")
local ms = { a2 = 0, ui = 0, flash = 0, wake = wake }
for _ = 1, 3 do ms.a2 = math.max(ms.a2, run("refreshA2")) end
for _ = 1, 2 do ms.ui = math.max(ms.ui, run("refreshUI")) end
for _ = 1, 2 do ms.flash = math.max(ms.flash, run("refreshFlashUI")) end
_G.INK_WAVEFORM_MS = ms
UIManager:setDirty("all", "full")
return string.format("a2 %d ms, ui %d ms, flash %d ms, a2 after idle %d ms", ms.a2, ms.ui, ms.flash, ms.wake)
