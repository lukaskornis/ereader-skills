-- Trails on the simulated panel (panel.lua): replays Lukas's slow colour-bar drag in virtual time and checks the
-- panel matches the framebuffer once it settles. Guards the lift UI pass that cleans A2 trails (his trail bug,
-- 2026-11-23). `./emu eval - < glow/panel_emu_test.lua`.
local UIManager = require("ui/uimanager")
local R = dofile(EMU_HERE .. "/replay.lua")
local FM = require("apps/filemanager/filemanager").instance
FM.glow.open()
local panel = UIManager._window_stack[#UIManager._window_stack].widget
assert(panel.name == "glow_panel", "panel not on top")
UIManager:forceRePaint()

local advance, restore = R.clock()
advance(1)
local sim = dofile(EMU_HERE .. "/panel.lua").attach()
-- bar-drag-spots: a drag whose touching frame boxes collided on the driver's 16 px rounding (white and black
-- spots in the fill, 2026-11-23).
local ok, err = pcall(function()
    for _, f in ipairs{ "colour-bar-slow", "bar-drag-spots" } do
        R.play(R.load(EMU_HERE .. "/glow/replays/" .. f .. ".jsonl"), advance)
        advance(2)
    end
end)
local residue = sim.residue()
local s = sim.stats
if PANEL_SHOT then sim.shot(PANEL_SHOT) end
sim.detach()
restore()
UIManager:close(panel)
if not ok then return "error: " .. tostring(err) end
local line = string.format("residue %d px (a2 %d, ui %d, flash %d, over live %d)", residue, s.a2, s.ui, s.flash, s.over)
return (residue < 200 and s.over == 0 and "PASS " or "FAIL ") .. line
