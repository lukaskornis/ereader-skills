-- Window stack, top last: names only.
local UIManager = require("ui/uimanager")
local out = {}
for _, w in ipairs(UIManager._window_stack) do out[#out + 1] = w.widget.name or "?" end
return table.concat(out, " > ")
