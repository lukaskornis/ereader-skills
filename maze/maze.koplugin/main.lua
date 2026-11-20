--[[
Maze: one full-screen widget that paints itself with Blitbuffer. Two modes, "home" (continue, new maze by
size) and "game" (the maze, a win panel on top when solved).
The finger is a pen: Logic.follow walks the pen toward the finger, clamped by walls per axis, and keeps the
trail; retracing the trail rewinds it. New line is painted straight into the framebuffer (A2); on release the
frame is re-rendered and the touched box refreshed with DU. The game is saved after every stroke and on close.
]]
local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local Logic = dofile(DIR .. "logic.lua")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
-- Pure black and white everywhere: every frame is thresholded, so A2 shows it exactly.
local INK_THRESHOLD = 0xA0
local SAVE_KEY = "maze_game"
local SOLVED_KEY = "maze_solved"

local SCALE = Screen:scaleBySize(1000) / 1000
local faces = {}
-- Faces by pixel size; getFace scales by DPI, so undo that.
local function face(px, bold)
    px = math.floor(px)
    local key = (bold and "b" or "r") .. px
    if not faces[key] then
        faces[key] = Font:getFace(bold and "NotoSans-Bold.ttf" or "NotoSans-Regular.ttf", px / SCALE)
    end
    return faces[key]
end

local function textWidth(s, px, bold)
    return RenderText:sizeUtf8Text(0, Screen:getWidth() * 2, face(px, bold), s, true, false).x
end

-- Draws text with its capital letters centred on cy.
local function text(bb, s, x, cy, px, bold, color)
    RenderText:renderUtf8Text(bb, math.floor(x), math.floor(cy + px * 0.36), face(px, bold), s, true, false,
        color or BLACK)
end

local function textCentered(bb, s, cx, cy, px, bold, color)
    text(bb, s, cx - textWidth(s, px, bold) / 2, cy, px, bold, color)
end

local function solve(a, lo, hi)
    if a == 0 then
        if lo <= 0 and hi >= 0 then return -math.huge, math.huge end
        return math.huge, -math.huge
    end
    if a > 0 then return lo / a, hi / a end
    return hi / a, lo / a
end

-- A round-ended stroke from (x1, y1) to (x2, y2). Filled one row at a time from the stadium's span on that
-- row; paintCircle is per pixel and far slower.
local function capsule(bb, x1, y1, x2, y2, r, color)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    local ux, uy = 0, 0
    if len > 0 then ux, uy = dx / len, dy / len end
    local r2 = r * r
    for y = math.floor(math.min(y1, y2) - r), math.ceil(math.max(y1, y2) + r) do
        local yc = y + 0.5
        local lo, hi = math.huge, -math.huge
        local d1, d2 = yc - y1, yc - y2
        if d1 * d1 <= r2 then
            local h = math.sqrt(r2 - d1 * d1)
            lo, hi = math.min(lo, x1 - h), math.max(hi, x1 + h)
        end
        if d2 * d2 <= r2 then
            local h = math.sqrt(r2 - d2 * d2)
            lo, hi = math.min(lo, x2 - h), math.max(hi, x2 + h)
        end
        if len > 0 then
            local a1, b1 = solve(-uy, -r - d1 * ux, r - d1 * ux)
            local a2, b2 = solve(ux, -d1 * uy, len - d1 * uy)
            local a, b = math.max(a1, a2) + x1, math.min(b1, b2) + x1
            if a <= b then lo, hi = math.min(lo, a), math.max(hi, b) end
        end
        if lo <= hi then
            local xa = math.floor(lo + 0.5)
            bb:paintRect(xa, y, math.floor(hi + 0.5) - xa, 1, color)
        end
    end
end

-- Every pixel in the box to 0 or 255. Frames are always unrotated BB8, whatever the screen's type.
local function binarize(bb, box)
    local data = ffi.cast("uint8_t*", bb.data)
    local stride = tonumber(bb.stride)
    for y = box.y, box.y + box.h - 1 do
        local row = data + y * stride
        for x = box.x, box.x + box.w - 1 do
            row[x] = row[x] < INK_THRESHOLD and 0 or 255
        end
    end
end

local function setting(key, default)
    local v = G_reader_settings:readSetting(key)
    if v == nil then return default end
    return v
end

local function clock(seconds)
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

-- The walls of a maze with its top-left corner at (gx, gy), cell pixels wide, lines wt thick. Runs of wall
-- are painted as one rectangle.
local function paintWalls(bb, g, gx, gy, cell, wt)
    local half = wt / 2
    for r = 0, g.rows do
        local c = 0
        while c < g.cols do
            if Logic.vOpen(g, c, r) then
                c = c + 1
            else
                local start = c
                while c < g.cols and not Logic.vOpen(g, c, r) do c = c + 1 end
                bb:paintRect(math.floor(gx + start * cell - half), math.floor(gy + r * cell - half),
                    math.ceil((c - start) * cell + wt), math.ceil(wt), BLACK)
            end
        end
    end
    for c = 0, g.cols do
        local r = 0
        while r < g.rows do
            if Logic.hOpen(g, c, r) then
                r = r + 1
            else
                local start = r
                while r < g.rows and not Logic.hOpen(g, c, r) do r = r + 1 end
                bb:paintRect(math.floor(gx + c * cell - half), math.floor(gy + start * cell - half),
                    math.ceil(wt), math.ceil((r - start) * cell + wt), BLACK)
            end
        end
    end
end

-- Letter tiles, alternating solid and outlined.
local function paintTiles(bb, word, cx, cy, t)
    local gap = math.floor(t * 0.12)
    local x = math.floor(cx - (#word * t + (#word - 1) * gap) / 2)
    for i = 1, #word do
        local solid = i % 2 == 1
        if solid then
            bb:paintRoundedRect(x, math.floor(cy - t / 2), t, t, BLACK, math.floor(t * 0.18))
        else
            bb:paintBorder(x, math.floor(cy - t / 2), t, t, math.max(3, math.floor(t * 0.06)), BLACK, math.floor(t * 0.18))
        end
        textCentered(bb, word:sub(i, i), x + t / 2, cy, t * 0.62, true, solid and WHITE or BLACK)
        x = x + t + gap
    end
    return #word * t + (#word - 1) * gap
end

local function closeIcon(bb, cx, cy, size)
    local h = size / 2
    capsule(bb, cx - h, cy - h, cx + h, cy + h, math.max(2, size / 12), BLACK)
    capsule(bb, cx - h, cy + h, cx + h, cy - h, math.max(2, size / 12), BLACK)
end

local MazeWidget = InputContainer:extend{
    covers_fullscreen = true,
    is_maze = true,
}

function MazeWidget:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.game = Logic.restore(G_reader_settings:readSetting(SAVE_KEY))
    self.mode = "home"
    self.hits = {}
    self.gameHits = {}
    local all = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }
    local function zone(id, ges, handler)
        return { id = "maze_" .. id, ges = ges, screen_zone = all, handler = handler }
    end
    self:registerTouchZones({
        zone("touch", "touch", function(g) return self:onStrokeStart(g.pos) end),
        zone("pan", "pan", function(g) return self:onStrokeMove(g.pos) end),
        zone("hold_pan", "hold_pan", function(g) return self:onStrokeMove(g.pos) end),
        zone("pan_release", "pan_release", function(g) return self:onStrokeEnd(g.pos) end),
        zone("hold_release", "hold_release", function(g) return self:onStrokeEnd(g.pos) end),
        zone("swipe", "swipe", function(g) return self:onSwipe(g) end),
        zone("tap", "tap", function(g) return self:onTap(g.pos) end),
        zone("hold", "hold", function() return true end),
    })
end

-- Layout --------------------------------------------------------------------------------------------

-- The area the maze may fill, whatever maze it is.
function MazeWidget:area()
    local W, H = self.dimen.w, self.dimen.h
    local m = math.floor(math.min(W, H) * 0.035)
    local header = math.floor(math.min(W, H) * 0.11)
    return { m = m, header = header, x = m, y = header + m, w = W - 2 * m, h = H - header - 2 * m }
end

function MazeWidget:gameLayout()
    local a, g = self:area(), self.game
    local cell = math.max(4, math.floor(math.min(a.w / g.cols, a.h / g.rows)))
    local L = { m = a.m, header = a.header, cell = cell }
    L.gx = math.floor(a.x + (a.w - cell * g.cols) / 2)
    L.gy = math.floor(a.y + (a.h - cell * g.rows) / 2)
    L.wall = math.max(2, math.min(6, math.floor(cell * 0.07)))
    L.pen = math.max(3, math.min(9, math.floor(cell * 0.11)))
    return L
end

function MazeWidget:toCells(pos)
    local L = self.layout
    return (pos.x - L.gx) / L.cell, (pos.y - L.gy) / L.cell
end

function MazeWidget:hit(x, y, w, h, fn)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, fn = fn }
end

-- Painting ------------------------------------------------------------------------------------------

-- The parts of the game page that never change during play: header, walls, start and goal. Kept thresholded.
function MazeWidget:buildPage()
    local W, H = self.dimen.w, self.dimen.h
    local g = self.game
    local L = self:gameLayout()
    self.layout = L
    if not self.page then self.page = Blitbuffer.new(W, H, Blitbuffer.TYPE_BB8) end
    local bb = self.page
    bb:fill(WHITE)
    self.gameHits = {}
    local hy = L.header / 2 + L.m * 0.2
    -- back chevron
    local cs = L.header * 0.26
    local cx = L.m + cs
    capsule(bb, cx + cs * 0.5, hy - cs, cx - cs * 0.5, hy, 3.5, BLACK)
    capsule(bb, cx - cs * 0.5, hy, cx + cs * 0.5, hy + cs, 3.5, BLACK)
    self.gameHits[#self.gameHits + 1] = { x = 0, y = 0, w = L.header * 1.3, h = L.header + L.m,
        fn = function() self:goHome() end }
    textCentered(bb, Logic.size(g.size).name .. "  ·  " .. g.cols .. " × " .. g.rows, W / 2, hy, L.header * 0.36, true)
    -- clear
    local bw, bh = math.floor(L.header * 1.5), math.floor(L.header * 0.62)
    local bx, by = W - L.m - bw, math.floor(hy - bh / 2)
    bb:paintBorder(bx, by, bw, bh, 3, BLACK, math.floor(bh / 2))
    textCentered(bb, _("Clear"), bx + bw / 2, hy, L.header * 0.3, true)
    self.gameHits[#self.gameHits + 1] = { x = bx - L.m, y = 0, w = bw + 2 * L.m, h = L.header + L.m,
        fn = function() self:clearPath() end }

    paintWalls(bb, g, L.gx, L.gy, L.cell, L.wall)
    -- start: ring; goal: bullseye
    local d = math.floor(L.cell * 0.56)
    local sx = math.floor(L.gx + 0.5 * L.cell - d / 2)
    local sy = math.floor(L.gy + 0.5 * L.cell - d / 2)
    bb:paintBorder(sx, sy, d, d, math.max(2, math.floor(L.cell * 0.05)), BLACK, math.floor(d / 2))
    local ex = math.floor(L.gx + (g.cols - 0.5) * L.cell - d / 2)
    local ey = math.floor(L.gy + (g.rows - 0.5) * L.cell - d / 2)
    bb:paintRoundedRect(ex, ey, d, d, BLACK, math.floor(d / 2))
    local di = math.floor(d * 0.4)
    bb:paintRoundedRect(ex + math.floor((d - di) / 2), ey + math.floor((d - di) / 2), di, di, WHITE, math.floor(di / 2))
    binarize(bb, self.dimen)
    self.pageValid = true
end

function MazeWidget:px(cx, cy)
    local L = self.layout
    return L.gx + cx * L.cell, L.gy + cy * L.cell
end

-- The whole trail with a dot where the pen is.
function MazeWidget:paintTrail(bb)
    local g, L = self.game, self.layout
    local p = g.p
    local x0, y0 = self:px(p[1], p[2])
    for i = 2, g.n do
        local x, y = self:px(p[2 * i - 1], p[2 * i])
        capsule(bb, x0, y0, x, y, L.pen, BLACK)
        x0, y0 = x, y
    end
    local hx, hy = self:px(g.hx, g.hy)
    capsule(bb, x0, y0, hx, hy, L.pen, BLACK)
    capsule(bb, hx, hy, hx, hy, L.pen * 1.6, BLACK)
end

-- The page is drawn off screen; callers threshold only the part they show.
function MazeWidget:renderFrame()
    local W, H = self.dimen.w, self.dimen.h
    if not self.frame then self.frame = Blitbuffer.new(W, H, Blitbuffer.TYPE_BB8) end
    local bb = self.frame
    self.hits = {}
    if self.mode == "game" then
        if not self.pageValid then self:buildPage() end
        bb:blitFrom(self.page, 0, 0, 0, 0, W, H)
        for _, h in ipairs(self.gameHits) do self.hits[#self.hits + 1] = h end
        self:paintTrail(bb)
        if self.game.done then
            self:paintWin(bb)
            binarize(bb, self.dimen)
        end
    else
        bb:fill(WHITE)
        self:paintHome(bb)
        binarize(bb, self.dimen)
    end
end

function MazeWidget:paintTo(bb, x, y)
    self:renderFrame()
    bb:blitFrom(self.frame, x, y, 0, 0, self.dimen.w, self.dimen.h)
end

function MazeWidget:previewMaze(size)
    self.previews = self.previews or {}
    if not self.previews[size.key] then self.previews[size.key] = Logic.generate(size.key, 1, 7, 1) end
    return self.previews[size.key]
end

function MazeWidget:paintHome(bb)
    local W, H = self.dimen.w, self.dimen.h
    local S = math.min(W, H)
    local m = math.floor(S * 0.05)
    local t = math.floor(math.min((S - 2 * m) / 6, H * 0.08))
    local y = m + t / 2
    paintTiles(bb, "MAZE", W / 2, y, t)
    y = y + t / 2 + m * 0.4
    local solved = setting(SOLVED_KEY, 0)
    if solved > 0 then
        textCentered(bb, solved .. " " .. _("solved"), W / 2, y + t * 0.25, t * 0.32, true)
        y = y + t * 0.55
    end
    closeIcon(bb, W - m, m, math.floor(t * 0.45))
    self:hit(W - m - t, 0, t + m, t + m, function() self:onClose() end)
    y = y + m * 0.6

    local g = self.game
    if g and not g.done then
        local ch = math.floor(t * 1.7)
        local pad = math.floor(ch * 0.14)
        bb:paintRoundedRect(m, y, W - 2 * m, ch, BLACK, 28)
        local boxH = ch - 2 * pad
        local cell = math.max(2, math.floor(boxH / g.rows))
        local tw, th = cell * g.cols, cell * g.rows
        bb:paintRoundedRect(m + pad - 6, y + pad - 6, tw + 12, th + 12, WHITE, 12)
        paintWalls(bb, g, m + pad, y + pad, cell, math.max(1, math.floor(cell * 0.2)))
        local tx = m + 2 * pad + tw + pad
        text(bb, _("Continue"), tx, y + ch * 0.32, t * 0.55, true, WHITE)
        text(bb, Logic.size(g.size).name .. "  ·  " .. clock(g.elapsed or 0), tx, y + ch * 0.7, t * 0.36, false, WHITE)
        self:hit(m, y, W - 2 * m, ch, function() self:startGame() end)
        y = y + ch + m * 0.6
    end

    text(bb, _("New maze"), m, y + t * 0.3, t * 0.42, true)
    y = y + t * 0.7
    local a = self:area()
    local gap = math.floor(m * 0.4)
    local rh = math.min(math.floor(t * 1.2), math.floor((H - y - m - 4 * gap) / #Logic.SIZES))
    for _, size in ipairs(Logic.SIZES) do
        bb:paintBorder(m, y, W - 2 * m, rh, 4, BLACK, math.floor(rh / 4))
        local sample = self:previewMaze(size)
        local icon = rh - 2 * math.floor(rh * 0.12)
        local cell = math.max(1, math.floor(icon / sample.rows))
        local ix = m + math.floor(rh * 0.12)
        paintWalls(bb, sample, ix, y + math.floor(rh * 0.12), icon / sample.cols, math.max(1, math.floor(icon / sample.cols * 0.22)))
        local rows = math.max(3, math.floor(size.cols * a.h / a.w + 0.5))
        text(bb, size.name, ix + icon + m * 0.6, y + rh / 2, t * 0.5, true)
        local dims = size.cols .. " × " .. rows
        text(bb, dims, W - m - math.floor(rh * 0.3) - textWidth(dims, t * 0.36, false), y + rh / 2, t * 0.36, false)
        self:hit(m, y, W - 2 * m, rh, function() self:newGame(size.key) end)
        y = y + rh + gap
    end
end

-- Win panel: confetti over the maze, a card with tiles, time and the buttons.
function MazeWidget:paintWin(bb)
    local W, H = self.dimen.w, self.dimen.h
    local g = self.game
    local rnd = Logic.rng(g.seed or 1)
    for _ = 1, 50 do
        local x, y, s = rnd(W), rnd(H), 6 + rnd(18)
        local kind = rnd(3)
        if kind == 1 then
            bb:paintCircle(x, y, s, BLACK)
        elseif kind == 2 then
            bb:paintRect(x, y, s * 2, s, BLACK)
        else
            bb:paintCircle(x, y, s, BLACK, 4)
        end
    end
    local S = math.min(W, H)
    local pw, ph = math.floor(S * 0.86), math.floor(S * 0.6)
    local px, py = math.floor((W - pw) / 2), math.floor((H - ph) / 2)
    bb:paintRoundedRect(px - 10, py - 10, pw + 20, ph + 20, WHITE, 44)
    bb:paintBorder(px, py, pw, ph, 8, BLACK, 36)
    local t = math.floor(pw / 8.5)
    local y = py + ph * 0.2
    paintTiles(bb, "SOLVED", W / 2, y, t)
    y = y + t * 1.1
    textCentered(bb, clock(g.elapsed or 0), W / 2, y, t * 0.85, true)
    y = y + t * 0.75
    textCentered(bb, Logic.size(g.size).name .. "  ·  " .. g.cols .. " × " .. g.rows, W / 2, y, t * 0.4, false)

    local bh = math.floor(t * 0.95)
    local bw = math.floor((pw - 3 * t * 0.5) / 2)
    local by = math.floor(py + ph - t * 0.5 - bh)
    local b1 = math.floor(px + t * 0.5)
    local b2 = b1 + bw + math.floor(t * 0.5)
    bb:paintRoundedRect(b1, by, bw, bh, BLACK, math.floor(bh / 2))
    textCentered(bb, _("Play again"), b1 + bw / 2, by + bh / 2, t * 0.4, true, WHITE)
    self:hit(b1, by, bw, bh, function() self:newGame(g.size) end)
    bb:paintBorder(b2, by, bw, bh, 5, BLACK, math.floor(bh / 2))
    textCentered(bb, _("Menu"), b2 + bw / 2, by + bh / 2, t * 0.4, true)
    self:hit(b2, by, bw, bh, function() self:goHome() end)
end

-- State ---------------------------------------------------------------------------------------------

function MazeWidget:tick()
    if not self.started then return end
    local now = os.time()
    self.game.elapsed = (self.game.elapsed or 0) + now - self.started
    self.started = now
end

function MazeWidget:save()
    if not self.game then return end
    self:tick()
    G_reader_settings:saveSetting(SAVE_KEY, Logic.pack(self.game))
end

function MazeWidget:startGame()
    self.mode = "game"
    self.pageValid = false
    self.started = not self.game.done and os.time() or nil
    UIManager:setDirty(self, "ui")
end

function MazeWidget:newGame(size_key)
    local a = self:area()
    self.game = Logic.generate(size_key, a.h / a.w, os.time())
    self:save()
    self:startGame()
end

function MazeWidget:clearPath()
    if self.game.done then return end
    Logic.clear(self.game)
    self:save()
    UIManager:setDirty(self, "ui")
end

function MazeWidget:goHome()
    self:save()
    self.started = nil
    self.mode = "home"
    self.stroke = nil
    UIManager:setDirty(self, "ui")
end

function MazeWidget:solved()
    self.stroke = nil
    self:tick()
    self.started = nil
    G_reader_settings:saveSetting(SOLVED_KEY, setting(SOLVED_KEY, 0) + 1)
    self:save()
    UIManager:setDirty(self, "ui")
    UIManager:scheduleIn(0.3, function() G_reader_settings:flush() end)
end

-- Strokes -------------------------------------------------------------------------------------------

function MazeWidget:strokeActive()
    return self.mode == "game" and self.game and not self.game.done
end

function MazeWidget:isOnTop()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget == self
end

-- Copies boxes of a fresh frame to the screen and refreshes each with DU.
function MazeWidget:showBoxes(boxes)
    if not self:isOnTop() then
        UIManager:setDirty(self, "ui")
        return
    end
    self:renderFrame()
    for _, box in ipairs(boxes) do
        box = box:intersect(self.dimen)
        if box.w > 0 and box.h > 0 then
            binarize(self.frame, box)
            Screen.bb:blitFrom(self.frame, box.x, box.y, box.x, box.y, box.w, box.h)
            Screen:refreshFast(box.x, box.y, box.w, box.h)
        end
    end
end

-- Pixel box around a cell-space box, padded by the pen.
function MazeWidget:cellBox(x1, y1, x2, y2)
    local L = self.layout
    local pad = L.pen * 2 + L.wall + 2
    local px1, py1 = self:px(x1, y1)
    local px2, py2 = self:px(x2, y2)
    return Geom:new{ x = math.floor(px1) - pad, y = math.floor(py1) - pad,
        w = math.ceil(px2 - px1) + 2 * pad, h = math.ceil(py2 - py1) + 2 * pad }
end

-- Puts the maze back into the box on the screen and draws the trail stretches that touch it.
function MazeWidget:repaintBox(box)
    box = box:intersect(self.dimen)
    if box.w <= 0 or box.h <= 0 then return end
    local g, L = self.game, self.layout
    local sb = Screen.bb
    sb:blitFrom(self.page, box.x, box.y, box.x, box.y, box.w, box.h)
    local p = g.p
    local pad = L.pen
    local x0, y0 = self:px(p[1], p[2])
    for i = 2, g.n + 1 do
        local x, y
        if i > g.n then x, y = self:px(g.hx, g.hy) else x, y = self:px(p[2 * i - 1], p[2 * i]) end
        if math.max(x0, x) + pad >= box.x and math.min(x0, x) - pad <= box.x + box.w
            and math.max(y0, y) + pad >= box.y and math.min(y0, y) - pad <= box.y + box.h then
            capsule(sb, x0, y0, x, y, L.pen, BLACK)
        end
        x0, y0 = x, y
    end
end

-- Paints what the last Logic call changed straight onto the screen buffer and queues one A2 refresh.
function MazeWidget:showChange(moved)
    local s, g, L = self.stroke, self.game, self.layout
    local r = g.r
    local box
    if r.erased then
        box = self:cellBox(r.ex1, r.ey1, r.ex2, r.ey2)
        self:repaintBox(box)
    end
    if r.erased or moved then
        local p = g.p
        local x0, y0 = self:px(p[2 * r.from - 1], p[2 * r.from])
        local minx, miny, maxx, maxy = x0, y0, x0, y0
        for i = r.from + 1, g.n + 1 do
            local x, y
            if i > g.n then x, y = self:px(g.hx, g.hy) else x, y = self:px(p[2 * i - 1], p[2 * i]) end
            capsule(Screen.bb, x0, y0, x, y, L.pen, BLACK)
            if x < minx then minx = x elseif x > maxx then maxx = x end
            if y < miny then miny = y elseif y > maxy then maxy = y end
            x0, y0 = x, y
        end
        local pad = L.pen + 2
        local seg = Geom:new{ x = math.floor(minx) - pad, y = math.floor(miny) - pad,
            w = math.ceil(maxx - minx) + 2 * pad, h = math.ceil(maxy - miny) + 2 * pad }
        box = box and box:combine(seg) or seg
    end
    if not box then return end
    s.box = s.box and s.box:combine(box) or box
    s.dirty = s.dirty and s.dirty:combine(box) or box
    if s.scheduled then return end
    s.scheduled = true
    UIManager:nextTick(function()
        s.scheduled = false
        local d = s.dirty
        s.dirty = nil
        if d and self.stroke == s then
            d = d:intersect(self.dimen)
            Screen:refreshA2(d.x, d.y, d.w, d.h)
        end
    end)
end

-- Wipes the live line of a stroke whose gesture ended without a release event.
function MazeWidget:dropStroke()
    local s = self.stroke
    if not s then return end
    self.stroke = nil
    if s.box then self:showBoxes({ s.box }) end
end

function MazeWidget:onStrokeStart(pos)
    if not self:strokeActive() then return false end
    self:dropStroke()
    if not self.pageValid then self:buildPage() end
    local g, L = self.game, self.layout
    local fx, fy = self:toCells(pos)
    local kind = Logic.begin(g, fx, fy, math.max(1.5, 80 / L.cell), math.max(0.5, 45 / L.cell))
    if not kind then return false end
    self.stroke = { hx = g.hx, hy = g.hy }
    if kind == "rewind" and self:isOnTop() then self:showChange(false) end
    return true
end

function MazeWidget:onStrokeMove(pos)
    local s = self.stroke
    if not s or not pos or not self:isOnTop() then return false end
    local g = self.game
    local fx, fy = self:toCells(pos)
    Logic.follow(g, fx, fy)
    local moved = g.hx ~= s.hx or g.hy ~= s.hy
    s.hx, s.hy = g.hx, g.hy
    self:showChange(moved)
    if g.done then self:solved() end
    return true
end

function MazeWidget:onStrokeEnd(pos)
    local s = self.stroke
    if not s then return false end
    if pos then self:onStrokeMove(pos) end
    if not self.stroke then return true end
    self.stroke = nil
    self:save()
    UIManager:scheduleIn(0.3, function() G_reader_settings:flush() end)
    if s.box then self:showBoxes({ s.box }) end
    return true
end

-- A fast stroke ends as a swipe, which reports where it started and ended.
function MazeWidget:onSwipe(ges)
    if not self:strokeActive() then return self.mode == "game" end
    if not self.stroke then self:onStrokeStart(ges.pos) end
    if not self.stroke then return true end
    return self:onStrokeEnd(ges.end_pos or ges.pos)
end

function MazeWidget:onTap(pos)
    self:dropStroke()
    for i = #self.hits, 1, -1 do
        local h = self.hits[i]
        if pos.x >= h.x and pos.x < h.x + h.w and pos.y >= h.y and pos.y < h.y + h.h then
            h.fn()
            return true
        end
    end
    return true
end

function MazeWidget:onFlushSettings()
    self:save()
end

function MazeWidget:onClose()
    UIManager:close(self, "ui")
    return true
end

function MazeWidget:onCloseWidget()
    self:save()
    if self.frame then
        self.frame:free()
        self.frame = nil
    end
    if self.page then
        self.page:free()
        self.page = nil
    end
end

local Maze = WidgetContainer:extend{
    name = "maze",
}

function Maze:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the page up by flag, not by a module field: `ink reload` swaps the module.
function Maze:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_maze then return w.widget end
    end
    local widget = MazeWidget:new{}
    UIManager:show(widget, "ui")
    return widget
end

function Maze:addToMainMenu(menu_items)
    menu_items.maze = {
        text = _("Maze"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

Maze.Widget = MazeWidget -- for off-screen checks
return Maze
