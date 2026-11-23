--[[
Snake: one paper-kit Page. The board fills the screen under the live top bar (the snake mark, the score as title).
Swipe anywhere to steer (absolute direction, read from the first few millimetres of the stroke, several turns in one
stroke); a tap turns towards the tapped side of the head. Ticks come from UIManager:scheduleIn; each one paints only
the cells that changed straight into the screen and refreshes them as small A2 rects. The menu at the far right
folds out stats, speed, walls or wrap, the level and a new game.
]]
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local time = require("ui/time")
local _ = require("gettext")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
-- While a plugin loads, package.path holds only its own folder, so the shared kit is added by hand.
local PLUGINS = DIR:match("^(.*/)[^/]+/$")
if not package.path:find("paperkit.koplugin", 1, true) then
    package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
end
local Kit = require("paper.kit")
local Page = require("paper.page")
local Logic = dofile(DIR .. "logic.lua")

local BLACK, WHITE = Kit.BLACK, Kit.WHITE
local SAVE_KEY = "snake_game"
-- Cell side in kit units (about 6 mm): big enough to read at a glance and to aim a tap at.
local CELL = 24
-- Finger travel that counts as a direction, in kit units (about 2 mm); KOReader's pan threshold drops to it in play.
local STEP = 8

local function setting(key, default)
    local v = G_reader_settings:readSetting("snake_" .. key)
    if v == nil then return default end
    return v
end

local function union(a, b)
    if not a then return b end
    local x, y = math.min(a.x, b.x), math.min(a.y, b.y)
    return { x = x, y = y, w = math.max(a.x + a.w, b.x + b.w) - x, h = math.max(a.y + a.h, b.y + b.h) - y }
end

local DIRS = { north = Logic.UP, east = Logic.RIGHT, south = Logic.DOWN, west = Logic.LEFT }

local SnakePage = Page:extend{
    edge_swipes = false, -- strokes or swipes are this page's input
    is_snake = true,
    icon = "snake",
    menu = "dots-vertical",
    title = "0",
}

function SnakePage:init()
    Page.init(self)
    -- Raw gestures: the kit's handlers stay underneath for the bar, menu and cards.
    for _, name in ipairs{ "Touch", "Pan", "HoldPan", "PanRelease", "HoldRelease", "Swipe", "Tap", "Hold" } do
        self["on" .. name] = SnakePage["ges" .. name]
    end
    self.layout = self:computeLayout()
    local L = self.layout
    local saved = Logic.deserialize(G_reader_settings:readSetting(SAVE_KEY))
    if saved and saved.cols == L.cols and saved.rows == L.rows and not saved.over then
        self.game = saved
    else
        self:newGame()
    end
    self.perf = { ticks = 0, tick_ms = 0, tick_max = 0, area = 0, inputs = 0, input_ms = 0, input_max = 0 }
end

-- Layout ---------------------------------------------------------------------------------------------

function SnakePage:computeLayout()
    local k = self.kit
    local G, top = k:px(Kit.G), k:px(Kit.TOPBAR)
    local W, H = self.dimen.w, self.dimen.h
    local cell = k:px(CELL)
    local cols = math.floor((W - 2 * G) / cell)
    local rows = math.floor((H - top - 2 * G) / cell)
    local bw, bh = cols * cell, rows * cell
    return {
        cell = cell, cols = cols, rows = rows, bw = bw, bh = bh, top = top,
        bx = math.floor((W - bw) / 2), by = top + G + math.floor((H - top - 2 * G - bh) / 2),
        gap = math.max(k.line, math.floor(cell * 0.13)),
    }
end

function SnakePage:cellRect(i)
    local L = self.layout
    local x, y = Logic.xy(self.game, i)
    return { x = L.bx + (x - 1) * L.cell, y = L.by + (y - 1) * L.cell, w = L.cell, h = L.cell }
end

-- Painting -------------------------------------------------------------------------------------------

function SnakePage:paintTo(bb, x, y)
    self.title = tostring(self.game.eaten)
    Page.paintTo(self, bb, x, y)
end

function SnakePage:paintBody(bb, top)
    local g, L, k = self.game, self.layout, self.kit
    -- The frame: a solid wall, or dotted where the snake wraps round.
    local f = 2 * k.line
    if g.wrap then
        k:dotted(bb, L.bx - k.line, L.by - k.line, L.bw + 2 * k.line, L.bh + 2 * k.line)
    else
        bb:paintBorder(L.bx - f, L.by - f, L.bw + 2 * f, L.bh + 2 * f, f, BLACK)
    end
    bb:paintRect(L.bx, L.by, L.bw, L.bh, WHITE)
    for i in pairs(g.walls) do self:paintCell(bb, i) end
    for n = g.tail, g.head do self:paintCell(bb, g.body[n]) end
    if g.food then self:paintCell(bb, g.food) end
    if g.over then
        self:paintOver(bb)
    elseif self.menu_open then
        self:paintMenu(bb, top)
    elseif not self.running then
        self:paintPlay(bb)
    end
end

-- Walls are hatched at fixed screen phase, so neighbouring wall cells join into one bar.
function SnakePage:hatchTile()
    local L, l = self.layout, self.kit.line
    local step = math.floor(2.5 * l)
    if self.hatch then return self.hatch, step end
    local w, h = L.cell + step, L.cell
    local tile = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    tile:fill(WHITE)
    for py = 0, h - 1 do
        for px = 0, w - 1 do
            if (px + py) % step < l then tile:setPixel(px, py, BLACK) end
        end
    end
    self.hatch = tile
    return tile, step
end

-- Paints one cell from the game state: wall, body, head, food or blank. Returns its rect.
function SnakePage:paintCell(bb, i)
    local g, L, k = self.game, self.layout, self.kit
    local r = self:cellRect(i)
    local c, p = L.cell, L.gap
    bb:paintRect(r.x, r.y, c, c, WHITE)
    if g.walls[i] then
        local tile, step = self:hatchTile()
        bb:blitFrom(tile, r.x, r.y, (r.x + r.y) % step, 0, c, c)
        local l = k.line
        local cx, cy = Logic.xy(g, i)
        local function wall(dx, dy)
            local x, y = cx + dx, cy + dy
            if x < 1 or y < 1 or x > g.cols or y > g.rows then return false end
            return g.walls[Logic.cell(g, x, y)]
        end
        if not wall(0, -1) then bb:paintRect(r.x, r.y, c, l, BLACK) end
        if not wall(0, 1) then bb:paintRect(r.x, r.y + c - l, c, l, BLACK) end
        if not wall(-1, 0) then bb:paintRect(r.x, r.y, l, c, BLACK) end
        if not wall(1, 0) then bb:paintRect(r.x + c - l, r.y, l, c, BLACK) end
    elseif g.occ[i] then
        -- A solid square inset by the gap, bridged to the segments before and after it.
        local x, y, w, h = r.x + p, r.y + p, c - 2 * p, c - 2 * p
        local prev, nxt = Logic.links(g, i)
        for _, other in ipairs{ prev or false, nxt or false } do
            local d = other and Logic.dirTo(g, i, other)
            if d == Logic.UP then y, h = r.y, h + p
            elseif d == Logic.DOWN then h = h + p
            elseif d == Logic.LEFT then x, w = r.x, w + p
            elseif d == Logic.RIGHT then w = w + p end
        end
        bb:paintRect(x, y, w, h, BLACK)
        if i == Logic.headCell(g) then self:paintEyes(bb, r) end
    elseif i == g.food then
        -- An apple: two overlapping rounds (the dip at the top), a stem and a leaf to its right.
        local rad = math.floor(c * 0.24)
        local cx, cy = r.x + math.floor(c / 2), r.y + math.floor(c * 0.58)
        local off = math.floor(rad * 0.45)
        bb:paintCircle(cx - off, cy, rad, BLACK)
        bb:paintCircle(cx + off, cy, rad, BLACK)
        local l = k.line
        local stem_top = cy - rad - math.floor(c * 0.14)
        bb:paintRect(cx - math.floor(l / 2), stem_top, l, cy - rad - stem_top + l, BLACK)
        bb:paintRect(cx + l, stem_top, math.floor(c * 0.16), l * 2, BLACK)
    end
    return r
end

-- Two white eyes at the front, looking where the snake goes next (a queued turn shows at once); crossed when dead.
function SnakePage:paintEyes(bb, r)
    local g, c = self.game, self.layout.cell
    local e = math.max(self.kit.line, math.floor(c * 0.14))
    local d = Logic.nextDir(g)
    local dx, dy = Logic.DX[d], Logic.DY[d]
    local mx, my = r.x + math.floor(c / 2), r.y + math.floor(c / 2)
    local fwd, side = math.floor(c * 0.16), math.floor(c * 0.17)
    for _, s in ipairs{ -1, 1 } do
        local ex = mx + dx * fwd + (dy ~= 0 and s * side or 0)
        local ey = my + dy * fwd + (dx ~= 0 and s * side or 0)
        if g.over and not g.won then
            -- A small x per eye.
            for t = -e, e do
                bb:paintRect(ex + t, ey + t, self.kit.line, self.kit.line, WHITE)
                bb:paintRect(ex + t, ey - t, self.kit.line, self.kit.line, WHITE)
            end
        else
            bb:paintRect(ex - math.floor(e / 2), ey - math.floor(e / 2), e, e, WHITE)
        end
    end
end

-- Stat icon and number on one baseline.
function SnakePage:stat(bb, icon, value, x, base)
    local k = self.kit
    local s = k:px(20)
    k:icon(bb, icon, x, base - s + k:px(3), s)
    k:text(bb, tostring(value), "subtitle", x + s + k:px(6), base)
end

function SnakePage:bestKey()
    return self.game.level .. ":" .. (self.game.wrap and "wrap" or "walls")
end

function SnakePage:stats(bb, x, base, w)
    local slot = math.floor(w / 3)
    self:stat(bb, "star", setting("best", {})[self:bestKey()] or 0, x, base)
    self:stat(bb, "apple", setting("apples", 0), x + slot, base)
    self:stat(bb, "history", setting("games", 0), x + 2 * slot, base)
end

-- Paused: one raised button in the middle of the board; a tap anywhere on the board plays.
function SnakePage:paintPlay(bb)
    local k, L = self.kit, self.layout
    local w, h = k:px(150), k:px(Kit.BUTTON)
    -- Below the middle row, where the snake starts, so it stays in view.
    local x, y = math.floor((self.dimen.w - w) / 2), L.by + math.floor(L.bh * 0.72)
    bb:paintRect(x - k.line, y - k.line, w + 2 * k.line, h + k:px(Kit.SHADOW) + 2 * k.line, WHITE)
    k:button(bb, x, y, w, h, self.game.steps == 0 and _("Play") or _("Resume"))
    self:target({ x = L.bx, y = L.by, w = L.bw, h = L.bh }, function() self:start() end)
end

function SnakePage:modeName()
    return Logic.LEVELS[self.game.level].name .. " · " .. (self.game.wrap and _("Wrap") or _("Walls"))
end

function SnakePage:paintOver(bb)
    local k, g, L = self.kit, self.game, self.layout
    local W, G = self.dimen.w, k:px(Kit.G)
    local top = L.top
    -- The board stays readable but takes no input.
    self:target({ x = 0, y = top, w = W, h = self.dimen.h - top }, function() end, function() end)
    local bh = k:px(Kit.BUTTON)
    local pw = W - 4 * G
    local ph = 2 * G + k:px(Kit.SIZES.title) + G + k:px(Kit.SIZES.subtitle) + 2 * G + k:px(20) + 2 * G + bh
        + k:px(Kit.SHADOW) + 2 * G
    local px, py = 2 * G, math.floor((self.dimen.h - ph) / 2)
    bb:paintRect(px - G, py - G, pw + 2 * G, ph + 2 * G, WHITE)
    k:box(bb, px, py, pw, ph)
    local mid = math.floor(W / 2)
    local y = py + 2 * G + k:px(Kit.SIZES.title)
    -- The score with the apple, centred as one group.
    local s = k:px(24)
    local label = tostring(g.eaten)
    local tw = s + k:px(6) + k:textWidth(label, "title")
    k:icon(bb, "apple", mid - math.floor(tw / 2), y - s + k:px(3), s)
    k:text(bb, label, "title", mid - math.floor(tw / 2) + s + k:px(6), y)
    y = y + G + k:px(Kit.SIZES.subtitle)
    local sub = g.won and _("Board full!") or self:modeName()
    if self.record then sub = sub .. " · " .. _("New best!") end
    k:text(bb, sub, "subtitle", mid, y, "middle")
    y = y + 2 * G + k:px(20)
    self:stats(bb, px + G, y, pw - 2 * G)
    y = y + 2 * G
    local r = k:button(bb, px + G, y, pw - 2 * G, bh, _("Play again"))
    self:target(r, function() self:newGame() self:start() end)
end

function SnakePage:labels(list)
    local items = {}
    for i, v in ipairs(list) do items[i] = { label = v } end
    return items
end

-- The foldout under the bar: stats, speed, walls or wrap, level, new game. A tap outside closes it.
function SnakePage:paintMenu(bb, top)
    local k, g = self.kit, self.game
    local G, W = k:px(Kit.G), self.dimen.w
    local sh, bh, row = k:px(Kit.SHADOW), k:px(Kit.BUTTON), k:px(Kit.BUTTON)
    local x, y, w = G, top + G, W - 2 * G
    local inner = w - 2 * G
    local h = 2 * G + k:px(20) + 2 * G + 2 * (row + sh + G) + 2 * row + sh + G + bh + sh + 2 * G
    local noop = function() end
    self:target({ x = 0, y = 0, w = W, h = self.dimen.h }, function() self.menu_open = false end, noop)
    self:target({ x = x, y = y, w = w, h = h }, noop, noop)
    bb:paintRect(x - G, y - G, w + 2 * G, h + 2 * G, WHITE)
    k:raised(bb, x, y, w, h)
    local base = y + 2 * G + k:px(20)
    self:stats(bb, x + G, base, inner)
    local sy = base + 2 * G
    -- Speed 1 to 5: changes the running game too.
    local speeds = {}
    for n = 1, #Logic.SPEEDS do speeds[n] = tostring(n) end
    for i, r in ipairs(k:switch(bb, x + G, sy, inner, row, self:labels(speeds), setting("speed", 3))) do
        self:target(r, function() G_reader_settings:saveSetting("snake_speed", i) end)
    end
    sy = sy + row + sh + G
    for i, r in ipairs(k:switch(bb, x + G, sy, inner, row, self:labels{ _("Walls"), _("Wrap") }, g.wrap and 2 or 1)) do
        self:target(r, function()
            if (i == 2) == g.wrap then return end
            G_reader_settings:saveSetting("snake_wrap", i == 2)
            self:newGame()
        end)
    end
    sy = sy + row + sh + G
    local names = {}
    for i, lv in ipairs(Logic.LEVELS) do names[i] = lv.name end
    for i, r in ipairs(k:switch(bb, x + G, sy, inner, row, self:labels(names), g.level, 4)) do
        self:target(r, function()
            if i == g.level then return end
            G_reader_settings:saveSetting("snake_level", i)
            self:newGame()
        end)
    end
    sy = sy + 2 * row + sh + G
    local r = k:button(bb, x + G, sy, inner, bh, _("New game"))
    self:target(r, function() self:newGame() end)
end

-- Ticks ----------------------------------------------------------------------------------------------

function SnakePage:onTop()
    local stack = UIManager._window_stack
    return not self.closed and stack[#stack] and stack[#stack].widget == self and not self.card
end

-- Paints the given cells straight into the screen and refreshes them as A2 rects; neighbours share one rect.
function SnakePage:paintCells(cells)
    local bb = Screen.bb
    local rects = {}
    for _, i in ipairs(cells) do
        local r = self:paintCell(bb, i)
        local merged = false
        for n, o in ipairs(rects) do
            -- Touching cells (a neighbour across a wrapped edge is far away and stays separate).
            if r.x <= o.x + o.w and o.x <= r.x + r.w and r.y <= o.y + o.h and o.y <= r.y + r.h then
                rects[n] = union(o, r)
                merged = true
                break
            end
        end
        if not merged then rects[#rects + 1] = r end
    end
    local area = 0
    for _, r in ipairs(rects) do
        self:inputSend(r, "a2")
        area = area + r.w * r.h
    end
    return area, #rects
end

function SnakePage:schedule()
    if self.tick_due then UIManager:unschedule(self.tick_due) end
    self.tick_due = function() self:tick() end
    UIManager:scheduleIn(Logic.interval(setting("speed", 3), self.game.eaten), self.tick_due)
end

function SnakePage:tick()
    self.tick_due = nil
    if not self.running then return end
    if not self:onTop() then return self:pause() end
    self:schedule()
    local t0 = time.now()
    local g = self.game
    local change = Logic.step(g)
    if change.over and not change.head then
        self:paintCells{ change.neck }
        return self:finish()
    end
    local cells = { change.head, change.neck }
    if change.vacated then cells[#cells + 1] = change.vacated end
    if change.tail and change.tail ~= change.neck then cells[#cells + 1] = change.tail end
    if change.food then cells[#cells + 1] = change.food end
    local area, n = self:paintCells(cells)
    local ms = time.to_ms(time.now() - t0)
    local p = self.perf
    p.ticks, p.tick_ms, p.area, p.rects = p.ticks + 1, p.tick_ms + ms, p.area + area, (p.rects or 0) + n
    p.tick_max = math.max(p.tick_max, ms)
    -- The score in the bar: only its rows are compared, so it refreshes alone.
    if change.ate then self:inputRefresh{ band = { x = 0, y = 0, w = self.dimen.w, h = self.layout.top } } end
    if change.over then self:finish() end
end

-- Lower KOReader's pan threshold while playing, so a stroke turns the snake after about 2 mm, not 6.
function SnakePage:setThreshold(low)
    local gd = Device.input and Device.input.gesture_detector
    if not gd then return end
    if low then
        if not self.pan_threshold then self.pan_threshold = rawget(gd, "PAN_THRESHOLD") or gd.PAN_THRESHOLD end
        gd.PAN_THRESHOLD = self.kit:px(STEP)
    elseif self.pan_threshold then
        gd.PAN_THRESHOLD = self.pan_threshold
        self.pan_threshold = nil
    end
end

function SnakePage:start()
    if self.running or self.closed then return end
    if self.game.over then self:newGame() end
    self.running, self.menu_open = true, false
    self:setThreshold(true)
    self:inputRefresh()
    self:schedule()
end

function SnakePage:pause()
    if self.tick_due then UIManager:unschedule(self.tick_due); self.tick_due = nil end
    self:setThreshold(false)
    if not self.running then return end
    self.running = false
    self:save()
    self:refresh()
end

function SnakePage:finish()
    local g = self.game
    self.running = false
    if self.tick_due then UIManager:unschedule(self.tick_due); self.tick_due = nil end
    self:setThreshold(false)
    G_reader_settings:saveSetting("snake_games", setting("games", 0) + 1)
    G_reader_settings:saveSetting("snake_apples", setting("apples", 0) + g.eaten)
    local best = setting("best", {})
    local key = self:bestKey()
    self.record = g.eaten > 0 and g.eaten > (best[key] or 0)
    if self.record then
        best[key] = g.eaten
        G_reader_settings:saveSetting("snake_best", best)
    end
    G_reader_settings:delSetting(SAVE_KEY)
    self:inputRefresh()
    G_reader_settings:flush()
end

function SnakePage:newGame()
    local L = self.layout
    self.game = Logic.new{ cols = L.cols, rows = L.rows, seed = os.time(), wrap = setting("wrap", false),
        level = setting("level", 1) }
    self.record, self.menu_open = false, false
    self:save()
end

function SnakePage:save()
    if not self.game or self.game.over then return end
    G_reader_settings:saveSetting(SAVE_KEY, Logic.serialize(self.game))
end

-- Input ----------------------------------------------------------------------------------------------

-- Board input counts while no menu, card or game-over card sits over it.
function SnakePage:boardInput(pos)
    return pos.y >= self.layout.top and not self.game.over and not self.menu_open and not self.card
end

-- Queues a turn; an accepted one repaints the head at once, so its eyes already look the new way.
function SnakePage:steer(d, ges)
    local t0 = time.now()
    -- A stroke on a paused board plays and steers in one go.
    if not self.running then self:start() end
    local before = Logic.nextDir(self.game)
    if not Logic.turn(self.game, d) then return false end
    if Logic.nextDir(self.game) ~= before then self:paintCells{ Logic.headCell(self.game) } end
    -- Handler cost, and the event's age (touch sample to head refresh sent) where the event carries its time.
    local p = self.perf
    local ms = time.to_ms(time.now() - t0)
    p.inputs, p.input_ms, p.input_max = p.inputs + 1, p.input_ms + ms, math.max(p.input_max, ms)
    if ges and ges.time then p.age_max = math.max(p.age_max or 0, time.to_ms(time.now() - ges.time)) end
    return true
end

-- A tap turns towards the tapped side of the head: above or below it while moving sideways, left or right of it
-- while moving up or down.
function SnakePage:steerToward(x, y, ges)
    local g = self.game
    local r = self:cellRect(Logic.headCell(g))
    local last = g.queue[#g.queue] or g.dir
    local d
    if last == Logic.LEFT or last == Logic.RIGHT then
        d = y < r.y + r.h / 2 and Logic.UP or Logic.DOWN
    else
        d = x < r.x + r.w / 2 and Logic.LEFT or Logic.RIGHT
    end
    self:steer(d, ges)
end

function SnakePage:gesTouch(arg, ges)
    if self:boardInput(ges.pos) and self.running then
        self.stroke = { x = ges.pos.x, y = ges.pos.y, turned = false }
        return true
    end
    self.stroke = nil
    return Kit.Input.onTouch(self, arg, ges)
end

-- Every STEP of travel along one axis is a direction; a stroke that bends queues the next turn.
function SnakePage:gesPan(arg, ges)
    local start = ges.start_pos or ges.pos
    if not self:boardInput(start) then return Kit.Input.onPan(self, arg, ges) end
    local s = self.stroke
    if not s or s.start_x ~= start.x or s.start_y ~= start.y then
        s = { x = start.x, y = start.y, start_x = start.x, start_y = start.y, turned = false }
        self.stroke = s
    end
    s.start_x, s.start_y = start.x, start.y
    local dx, dy = ges.pos.x - s.x, ges.pos.y - s.y
    local step = self.kit:px(STEP)
    if math.max(math.abs(dx), math.abs(dy)) < step then return true end
    local d
    if math.abs(dx) > math.abs(dy) then d = dx > 0 and Logic.RIGHT or Logic.LEFT
    else d = dy > 0 and Logic.DOWN or Logic.UP end
    s.x, s.y = ges.pos.x, ges.pos.y
    if d ~= s.dir then
        s.dir, s.turned = d, true
        self:steer(d, ges)
    end
    return true
end
SnakePage.gesHoldPan = SnakePage.gesPan

-- A stroke too short to have a direction is a tap.
function SnakePage:gesPanRelease(arg, ges)
    local s = self.stroke
    self.stroke = nil
    if s and self:boardInput(ges.pos) then
        if not s.turned then
            if self.running then self:steerToward(ges.pos.x, ges.pos.y, ges) else self:start() end
        end
        return true
    end
    return Kit.Input.onPanRelease(self, arg, ges)
end
SnakePage.gesHoldRelease = SnakePage.gesPanRelease

-- A flick fast enough to skip every pan event still steers by its direction.
function SnakePage:gesSwipe(arg, ges)
    local s = self.stroke
    self.stroke = nil
    if self:boardInput(ges.pos) then
        local d = DIRS[ges.direction]
        if not (s and s.turned) and d then self:steer(d, ges) end
        return true
    end
    return Kit.Input.onSwipe(self, arg, ges)
end

function SnakePage:gesTap(arg, ges)
    if self:boardInput(ges.pos) then
        if self.running then self:steerToward(ges.pos.x, ges.pos.y, ges) else self:start() end
        return true
    end
    return Kit.Input.onTap(self, arg, ges)
end

function SnakePage:gesHold(arg, ges)
    if self:boardInput(ges.pos) and self.running then return true end
    return Kit.Input.onHold(self, arg, ges)
end

-- Anything over the board pauses it -------------------------------------------------------------------

function SnakePage:onMenu()
    self:pause()
    self.menu_open = not self.menu_open
end

function SnakePage:toggleCard(name)
    self:pause()
    Page.toggleCard(self, name)
end

function SnakePage:onSuspend()
    self:pause()
    Page.onSuspend(self)
end

function SnakePage:onFlushSettings()
    self:save()
end

function SnakePage:onCloseWidget()
    self:pause()
    self:save()
    G_reader_settings:flush()
    if self.hatch then self.hatch:free(); self.hatch = nil end
    Page.onCloseWidget(self)
end

local Snake = WidgetContainer:extend{
    name = "snake",
}

function Snake:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the page up by flag, not by a module field: `ink reload` swaps the module.
function Snake:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_snake then return w.widget end
    end
    local page = SnakePage:new{ kit = Kit.new(DIR .. "icons") }
    UIManager:show(page, "ui")
    return page
end

function Snake:addToMainMenu(menu_items)
    menu_items.snake = {
        text = _("Snake"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return Snake
