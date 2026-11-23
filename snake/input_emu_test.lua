-- Golden tape for Snake's input path, on the emulator in virtual time: `./emu test snake`.
-- Strokes and taps go through the page's own gesture handlers; ticks come from the virtual scheduleIn.
local UIManager = require("ui/uimanager")
local Logic = dofile(EMU_HERE .. "/snake/snake.koplugin/logic.lua")
local FM = require("apps/filemanager/filemanager").instance

local KEYS = { "snake_game", "snake_speed", "snake_wrap", "snake_level", "snake_best", "snake_games", "snake_apples" }
local saved = {}
for _, k in ipairs(KEYS) do saved[k] = G_reader_settings:readSetting(k) end
G_reader_settings:saveSetting("snake_speed", 3)
G_reader_settings:saveSetting("snake_wrap", true)
G_reader_settings:saveSetting("snake_level", 1)
G_reader_settings:delSetting("snake_game")

for i = #UIManager._window_stack, 1, -1 do
    local w = UIManager._window_stack[i].widget
    if w.is_snake then UIManager:close(w) end
end
local page = FM.snake:open()
local advance, restore = dofile(EMU_HERE .. "/replay.lua").clock(function() end)
local L = page.layout
page.game = Logic.new{ cols = L.cols, rows = L.rows, seed = 1, wrap = true }

local out, ok = {}, true
local function check(name, cond, got)
    table.insert(out, (cond and "ok   " or "FAIL ") .. name .. " (" .. tostring(got) .. ")")
    ok = ok and cond
end

local function head() return Logic.headCell(page.game) end
local function centre(i)
    local r = page:cellRect(i)
    return { x = r.x + math.floor(r.w / 2), y = r.y + math.floor(r.h / 2) }
end
-- A stroke: touch, pans through the offsets (pixels from the start), release.
local function stroke(at, ...)
    local start = { x = at.x, y = at.y }
    page:onTouch(nil, { pos = start })
    local offs = { ... }
    local last = start
    for k = 1, #offs, 2 do
        last = { x = start.x + offs[k], y = start.y + offs[k + 1] }
        page:onPan(nil, { pos = last, start_pos = start })
    end
    page:onPanRelease(nil, { pos = last })
end

local pcall_ok, err = pcall(function()
    local g = page.game
    local mm = page.kit:px(12)
    -- A stroke on the paused board plays and steers at once; the eyes repaint before the next tick.
    stroke({ x = 700, y = 1400 }, 0, -mm)
    check("stroke starts the game", page.running, page.running)
    check("up is queued", Logic.nextDir(g) == Logic.UP, Logic.nextDir(g))
    local h0 = head()
    advance(Logic.interval(3, 0) + 0.01)
    check("head moved up one cell", head() == Logic.neighbour(g, h0, Logic.UP), head())
    -- One L-shaped stroke queues two turns: left, then down.
    stroke({ x = 300, y = 300 }, -mm, 0, -mm, mm)
    check("bent stroke queues two turns", #g.queue == 2 and g.queue[1] == Logic.LEFT and g.queue[2] == Logic.DOWN,
        table.concat(g.queue, ","))
    advance(2 * Logic.interval(3, 0) + 0.01)
    check("both turns taken", g.dir == Logic.DOWN, g.dir)
    -- A reversal is ignored.
    stroke({ x = 700, y = 900 }, 0, -mm)
    check("reversal ignored", #g.queue == 0, #g.queue)
    -- A tap to the right of the head while moving down turns right.
    local c = centre(head())
    page:onTap(nil, { pos = { x = math.min(page.dimen.w - 10, c.x + 300), y = c.y } })
    check("tap right of the head turns right", Logic.nextDir(g) == Logic.RIGHT, Logic.nextDir(g))
    -- A jittery tap (a pan shorter than a direction) still counts as a tap.
    advance(Logic.interval(3, 0) + 0.01)
    c = centre(head())
    stroke({ x = c.x, y = c.y - 200 }, 2, 1)
    check("jittered tap above the head turns up", Logic.nextDir(g) == Logic.UP, Logic.nextDir(g))
    -- Ticks run alone and keep their refreshes small: a few cells, never the board.
    local ticks = page.perf.ticks
    advance(1.5)
    local p = page.perf
    check("ticks keep coming", p.ticks - ticks >= 4, p.ticks - ticks)
    check("a tick refreshes at most a few cells", p.area / p.ticks <= 6 * L.cell * L.cell,
        math.floor(p.area / p.ticks))
    -- The menu pauses; the game state survives a save round-trip.
    page:onMenu()
    check("menu pauses", not page.running and page.tick_due == nil, page.running)
    page.menu_open = false
    page:save()
    local back = Logic.deserialize(G_reader_settings:readSetting("snake_game"))
    check("saved game matches", back and Logic.headCell(back) == head() and back.eaten == g.eaten, back and back.eaten)
end)
restore()
UIManager:close(page)
for _, k in ipairs(KEYS) do
    if saved[k] == nil then G_reader_settings:delSetting(k) else G_reader_settings:saveSetting(k, saved[k]) end
end
if not pcall_ok then return "error: " .. tostring(err) end
return (ok and "PASS" or "FAIL") .. "\n" .. table.concat(out, "\n")
