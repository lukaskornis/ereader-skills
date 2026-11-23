-- Paints the top window off screen into /tmp/ink-render.png: no refresh, the owner's screen is untouched.
local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local top = UIManager._window_stack[#UIManager._window_stack]
if not top then return "error: no window" end
local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Screen.bb:getType())
bb:fill(Blitbuffer.COLOR_WHITE)
top.widget:paintTo(bb, 0, 0)
bb:writePNG("/tmp/ink-render.png")
bb:free()
return (top.widget.name or "?")
