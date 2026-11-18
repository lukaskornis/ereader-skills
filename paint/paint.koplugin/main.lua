--[[
Paint: full-screen canvas drawn with fingers, several at once. While Paint is open it reads raw touch contacts
before KOReader's gesture detector: each contact that lands on the canvas is drawn per input frame as smooth
midpoint curves straight into the framebuffer and refreshed with A2, and the detector never sees it. Toolbar
touches pass through as normal gestures. Shortly after the last lift each stroke is redrawn anti-aliased into
the committed canvas and stored as an undo patch (before and after of its box only).
]]
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureDetector = require("device/gesturedetector")
local InputContainer = require("ui/widget/container/inputcontainer")
local ImageWidget = require("ui/widget/imagewidget")
local InfoMessage = require("ui/widget/infomessage")
local lfs = require("libs/libkoreader-lfs")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local time = require("ui/time")
local _ = require("gettext")
local ffi = require("ffi")
local Screen = Device.screen

local DIR = "/mnt/onboard/paint"
local CLEAN_DELAY = 0.35
local SIZES = { 3, 7, 16 }
local ERASER_SIZES = { 10, 24, 56 }
local GREYS = { 0x00, 0x55, 0x99, 0xCC }
local GRIDS = { "none", "lines", "checker", "dots", "hex" }
local GRID_ICONS = { none = "ban", lines = "border-all", checker = "checker", dots = "grid-dots", hex = "hexagon" }
local GRID_MIN, GRID_MAX, GRID_STEP = 8, 120, 4
local STRAIGHT_MIN = 14
-- Fill walls: pixels darker than this, so a stroke's light outer ring is filled over and its darker ring holds.
local FILL_WALL = 0x80
local UNDO_DEPTH = 50
local UNDO_BYTES = 48 * 1024 * 1024
local NO_GESTURES = {}
local ICON_DIR = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "icons/"
local STRIP = { "menu", "undo", "redo", "pen", "fill", "eraser" }
local STRIP_ICONS = { menu = "menu-2", undo = "arrow-back-up", redo = "arrow-forward-up", pen = "pencil",
    fill = "bucket", eraser = "eraser" }
local DEFAULTS = { size = 2, eraser = 2, grey = 1, fill_grey = 2, smooth = true, shapes = false, grid = "none",
    grid_size = 24, tool = "pen" }
local WHITE, BLACK = Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK

local PaintWidget = InputContainer:extend{
    covers_fullscreen = true,
    is_paint = true,
}

function PaintWidget:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.bar_h = Screen:scaleBySize(56)
    self.canvas_h = self.dimen.h - self.bar_h
    -- canvas = committed picture plus live ink; base = committed picture only.
    self.canvas = Blitbuffer.new(self.dimen.w, self.canvas_h, Blitbuffer.TYPE_BB8)
    self.canvas:fill(Blitbuffer.COLOR_WHITE)
    self.base = self.canvas:copy()
    self.face = Font:getFace("cfont", 26)
    self.label_face = Font:getFace("NotoSerif-Regular.ttf", 22)
    self.icon_px = math.floor(self.bar_h * 0.5)
    self.icons = {}
    self.cfg = {}
    local saved = G_reader_settings:readSetting("paint") or {}
    for k, v in pairs(DEFAULTS) do
        if saved[k] == nil then self.cfg[k] = v else self.cfg[k] = saved[k] end
    end
    self.pop = nil
    self.eaten = {}
    self.dirty = nil
    self.contacts = {}
    self.pending = {}
    self.undo = {}
    self.redo = {}
    self.undo_bytes = 0
    self.probe = { pos = { x = 0, y = 0 } }
    self.clean_cb = function() self:commitPending() end
    local full = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }
    local swallow = function() return true end
    -- Only toolbar contacts reach the gesture detector; the rest are caught so nothing below reacts.
    self:registerTouchZones({
        { id = "paint_touch", ges = "touch", screen_zone = full, handler = function(g) return self:onUiTouch(g) end },
        { id = "paint_tap", ges = "tap", screen_zone = full, handler = swallow },
        { id = "paint_hold", ges = "hold", screen_zone = full, handler = swallow },
        { id = "paint_pan", ges = "pan", screen_zone = full, handler = swallow },
        { id = "paint_swipe", ges = "swipe", screen_zone = full, handler = swallow },
        { id = "paint_two_tap", ges = "two_finger_tap", screen_zone = full, handler = swallow },
    })
    self:hookInput()
end

-- Wraps this detector instance's feedEvent; setting the field back to nil restores the class method.
function PaintWidget:hookInput()
    local pass = {}
    Device.input.gesture_detector.feedEvent = function(detector, tevs)
        for i = #pass, 1, -1 do pass[i] = nil end
        local drew = false
        for _, tev in ipairs(tevs) do
            if self:onContact(tev) then drew = true else pass[#pass + 1] = tev end
        end
        if drew then self:flush() end
        if #pass == 0 then return NO_GESTURES end
        return GestureDetector.feedEvent(detector, pass)
    end
end

function PaintWidget:unhookInput()
    Device.input.gesture_detector.feedEvent = nil
end

function PaintWidget:isTop()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget == self
end

-- Same rotation the detector applies to gesture positions.
function PaintWidget:toScreen(x, y)
    local probe = self.probe
    probe.pos.x, probe.pos.y = x, y
    Device.input.gesture_detector:translateCoordinates(probe, Screen:getTouchRotation())
    return probe.pos.x, probe.pos.y
end

_G.PAINT_LOG = _G.PAINT_LOG or {}

-- Log row: { ms, x, y, phase (1 down, 0 move, 2 lift), slot }.
local function logPoint(tev, x, y, phase)
    local log = _G.PAINT_LOG
    if #log < 20000 then log[#log + 1] = { time.to_ms(tev.timev), x, y, phase, tev.slot } end
end

-- Returns true when the contact belongs to the canvas (drawn here, hidden from the detector).
function PaintWidget:onContact(tev)
    local slot = tev.slot
    if self.eaten[slot] then
        if tev.id == -1 then self.eaten[slot] = nil end
        return true
    end
    local c = self.contacts[slot]
    if tev.id == -1 then
        if not c then return false end
        self:liftContact(slot, c)
        logPoint(tev, c.px, c.py, 2)
        return true
    end
    local x, y = self:toScreen(tev.x, tev.y)
    if c then
        self:moveContact(c, x, y)
        logPoint(tev, x, y, 0)
        return true
    end
    if y >= self.canvas_h or Device.input.gesture_detector:getContact(slot) or not self:isTop() then return false end
    if self.pop and self:inPop(x, y) then return false end
    -- A canvas touch while a popover is open only closes it; a fill-tool touch fills and is not inked.
    if self.pop or self.cfg.tool == "fill" then
        self.eaten[slot] = true
        if self.pop then self:closePop() else self:fillAt(x, y) end
        return true
    end
    self:startContact(slot, x, y)
    logPoint(tev, x, y, 1)
    return true
end

function PaintWidget:brush()
    if self.cfg.tool == "eraser" then return ERASER_SIZES[self.cfg.eraser] end
    return SIZES[self.cfg.size]
end

-- Filled disc of radius R as one rect per row; returns the rect it touched.
local function disc(bb, cx, cy, R, color, ox, oy)
    local w, h = bb:getWidth(), bb:getHeight()
    local reach = math.ceil(R)
    local x1, y1, x2, y2 = w, h, 0, 0
    for dy = -reach, reach do
        local py = cy + dy - oy
        local sq = R * R - dy * dy
        if py >= 0 and py < h and sq >= 0 then
            local half = math.floor(math.sqrt(sq) + 0.5)
            local px = math.max(0, cx - half - ox)
            local pw = math.min(w, cx + half + 1 - ox) - px
            if pw > 0 then
                bb:paintRect(px, py, pw, 1, color)
                x1, x2 = math.min(x1, px), math.max(x2, px + pw)
                y1, y2 = math.min(y1, py), math.max(y2, py + 1)
            end
        end
    end
    return x1 + ox, y1 + oy, x2 + ox, y2 + oy
end

local function grow(box, x1, y1, x2, y2)
    if x2 <= x1 then return box end
    if not box then return { x1 = x1, y1 = y1, x2 = x2, y2 = y2 } end
    box.x1, box.y1 = math.min(box.x1, x1), math.min(box.y1, y1)
    box.x2, box.y2 = math.max(box.x2, x2), math.max(box.y2, y2)
    return box
end

local function strokeColor(c)
    return c.erase and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
end

-- Live stamp into the canvas and the framebuffer; to_screen false only re-inks the canvas.
function PaintWidget:stamp(c, x, y, to_screen)
    local R = c.size / 2
    local color = strokeColor(c)
    local x1, y1, x2, y2 = disc(self.canvas, x, y, R, color, 0, 0)
    if x2 <= x1 or not to_screen then return end
    disc(Screen.bb, x, y, R, color, 0, 0)
    self.dirty = grow(self.dirty, x1, y1, x2, y2)
    c.box = grow(c.box, x1, y1, x2, y2)
end

-- Quadratic Bezier from (x0, y0) to (x1, y1) bent toward (cx, cy), stamped every quarter brush.
local function quad(x0, y0, cx, cy, x1, y1, step, fn)
    local len = math.sqrt((cx - x0) ^ 2 + (cy - y0) ^ 2) + math.sqrt((x1 - cx) ^ 2 + (y1 - cy) ^ 2)
    local n = math.max(1, math.floor(len / step))
    for i = 1, n do
        local t = i / n
        local a, b, d = (1 - t) * (1 - t), 2 * (1 - t) * t, t * t
        fn(math.floor(a * x0 + b * cx + d * x1 + 0.5), math.floor(a * y0 + b * cy + d * y1 + 0.5))
    end
end

function PaintWidget:startContact(slot, x, y)
    local c = { pts = { { x = x, y = y } }, px = x, py = y, mx = x, my = y, erase = self.cfg.tool == "eraser",
        smooth = self.cfg.smooth, size = self:brush(), grey = GREYS[self.cfg.grey] }
    c.step = math.max(1, math.floor(c.size / 4))
    c.ink = function(sx, sy) self:stamp(c, sx, sy, true) end
    self.contacts[slot] = c
    UIManager:unschedule(self.clean_cb)
    self:stamp(c, x, y, true)
end

-- Midpoint curves: each new raw point ends the curve at the midpoint of the last two, bent through the
-- previous raw point, so the live line is smooth and only half a segment behind the finger.
function PaintWidget:moveContact(c, x, y)
    if x == c.px and y == c.py then return end
    local mx, my = (c.px + x) / 2, (c.py + y) / 2
    quad(c.mx, c.my, c.px, c.py, mx, my, c.step, c.ink)
    c.mx, c.my, c.px, c.py = mx, my, x, y
    local p = c.pts[#c.pts]
    if math.abs(p.x - x) + math.abs(p.y - y) >= 2 then c.pts[#c.pts + 1] = { x = x, y = y } end
end

function PaintWidget:liftContact(slot, c)
    quad(c.mx, c.my, (c.mx + c.px) / 2, (c.my + c.py) / 2, c.px, c.py, c.step, c.ink)
    local last = c.pts[#c.pts]
    if last.x ~= c.px or last.y ~= c.py then c.pts[#c.pts + 1] = { x = c.px, y = c.py } end
    self.contacts[slot] = nil
    if c.box then self.pending[#self.pending + 1] = c end
end

function PaintWidget:flush()
    local d = self.dirty
    if d then
        self.dirty = nil
        Screen:refreshA2(d.x1, d.y1, d.x2 - d.x1, d.y2 - d.y1)
    end
    if next(self.contacts) == nil and #self.pending > 0 then
        UIManager:unschedule(self.clean_cb)
        UIManager:scheduleIn(CLEAN_DELAY, self.clean_cb)
    end
end

-- Douglas-Peucker: keeps only points that stick out more than eps from the chord.
local function simplify(p, a, b, eps, out)
    local ax, ay, bx, by = p[a].x, p[a].y, p[b].x, p[b].y
    local len = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
    local far, far_d = nil, eps
    for i = a + 1, b - 1 do
        local d = len > 0 and math.abs((bx - ax) * (ay - p[i].y) - (ax - p[i].x) * (by - ay)) / len
            or math.sqrt((p[i].x - ax) ^ 2 + (p[i].y - ay) ^ 2)
        if d > far_d then far, far_d = i, d end
    end
    if far then simplify(p, a, far, eps, out) simplify(p, far, b, eps, out)
    else out[#out + 1] = p[b] end
    return out
end

local function turnAngle(a, b, c)
    local v1x, v1y, v2x, v2y = b.x - a.x, b.y - a.y, c.x - b.x, c.y - b.y
    local d = math.atan2(v1x * v2y - v1y * v2x, v1x * v2x + v1y * v2y)
    return math.abs(d) * 180 / math.pi
end

-- Returns the points to draw and whether to join them with a smooth curve. A stroke that is one line within
-- 7% of its length becomes exactly one line (snapped to horizontal or vertical within 5 degrees). A stroke
-- with only sharp corners (35 degrees or more) becomes a polyline. Anything else is a freehand curve.
function PaintWidget:straighten(pts)
    local n = #pts
    if n < 3 then return pts, false end
    local first, last = pts[1], pts[n]
    local chord = math.sqrt((last.x - first.x) ^ 2 + (last.y - first.y) ^ 2)
    local path = 0
    for i = 2, n do path = path + math.sqrt((pts[i].x - pts[i - 1].x) ^ 2 + (pts[i].y - pts[i - 1].y) ^ 2) end
    local one = simplify(pts, 1, n, math.max(STRAIGHT_MIN, 0.07 * chord), { first })
    if #one == 2 then
        local ax, ay, bx, by = first.x, first.y, last.x, last.y
        local ang = math.atan2(by - ay, bx - ax) * 180 / math.pi
        local mx, my = (ax + bx) / 2, (ay + by) / 2
        if math.abs(ang) < 5 or math.abs(ang) > 175 then ay, by = math.floor(my + 0.5), math.floor(my + 0.5)
        elseif math.abs(math.abs(ang) - 90) < 5 then ax, bx = math.floor(mx + 0.5), math.floor(mx + 0.5) end
        return { { x = ax, y = ay }, { x = bx, y = by } }, false
    end
    local out = simplify(pts, 1, n, math.max(STRAIGHT_MIN, 0.03 * math.max(chord, path / 2)), { first })
    local sharp = #out >= 3 and #out <= 9
    for i = 2, #out - 1 do
        if turnAngle(out[i - 1], out[i], out[i + 1]) < 35 then sharp = false break end
    end
    if sharp then
        if chord < 0.12 * path then out[#out] = { x = first.x, y = first.y } end
        return out, false
    end
    -- Freehand, but sharp turns still stay corners: the curve is smoothed between them, never across.
    for i = 1, n do pts[i].i = i end
    local rough = simplify(pts, 1, n, math.max(18, 0.04 * path), { first })
    local corners = {}
    for i = 2, #rough - 1 do
        if turnAngle(rough[i - 1], rough[i], rough[i + 1]) >= 55 then corners[#corners + 1] = rough[i].i end
    end
    return pts, true, corners
end

-- Light 3-point average (ends fixed) then Catmull-Rom through the points, about 2 px per sample.
local function smoothCurve(pts)
    local n = #pts
    local q = { pts[1] }
    for i = 2, n - 1 do
        q[i] = { x = (pts[i - 1].x + 2 * pts[i].x + pts[i + 1].x) / 4, y = (pts[i - 1].y + 2 * pts[i].y + pts[i + 1].y) / 4 }
    end
    q[n] = pts[n]
    local samples = { { x = q[1].x, y = q[1].y } }
    for i = 1, n - 1 do
        local p0, p1, p2, p3 = q[math.max(1, i - 1)], q[i], q[i + 1], q[math.min(n, i + 2)]
        local steps = math.max(1, math.floor(math.max(math.abs(p2.x - p1.x), math.abs(p2.y - p1.y)) / 2))
        for k = 1, steps do
            local t = k / steps
            local t2, t3 = t * t, t * t * t
            samples[#samples + 1] = {
                x = math.floor(0.5 * (2 * p1.x + (p2.x - p0.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2
                    + (3 * p1.x - p0.x - 3 * p2.x + p3.x) * t3) + 0.5),
                y = math.floor(0.5 * (2 * p1.y + (p2.y - p0.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2
                    + (3 * p1.y - p0.y - 3 * p2.y + p3.y) * t3) + 0.5),
            }
        end
    end
    return samples
end

-- The live midpoint path through a point list, for replays (erase commits, re-inking open strokes).
local function midpointPath(pts, step, fn)
    local n = #pts
    fn(pts[1].x, pts[1].y)
    local mx, my = pts[1].x, pts[1].y
    for i = 2, n do
        local p, q = pts[i - 1], pts[i]
        local nx, ny = (p.x + q.x) / 2, (p.y + q.y) / 2
        quad(mx, my, p.x, p.y, nx, ny, step, fn)
        mx, my = nx, ny
    end
    local last = pts[n]
    quad(mx, my, (mx + last.x) / 2, (my + last.y) / 2, last.x, last.y, step, fn)
end

-- Final ink path: one snapped line, a polyline of sharp corners, or Catmull-Rom between corners; about
-- one sample per 1-2 px.
function PaintWidget:inkSamples(pts)
    local smooth, corners
    pts, smooth, corners = self:straighten(pts)
    local samples = {}
    local n = #pts
    if smooth then
        local from = 1
        corners[#corners + 1] = n
        for _, c in ipairs(corners) do
            local part = {}
            for i = from, c do part[#part + 1] = pts[i] end
            local piece = smoothCurve(part)
            for k = (from == 1 and 1 or 2), #piece do samples[#samples + 1] = piece[k] end
            from = c
        end
        return samples
    end
    samples[1] = pts[1]
    for i = 1, n - 1 do
        local p1, p2 = pts[i], pts[i + 1]
        local steps = math.max(1, math.max(math.abs(p2.x - p1.x), math.abs(p2.y - p1.y)))
        for k = 1, steps do
            samples[#samples + 1] = { x = math.floor(p1.x + (p2.x - p1.x) * k / steps + 0.5),
                                      y = math.floor(p1.y + (p2.y - p1.y) * k / steps + 0.5) }
        end
    end
    return samples
end

function PaintWidget:commitPending()
    UIManager:unschedule(self.clean_cb)
    local pending = self.pending
    if #pending == 0 then return end
    self.pending = {}
    for _, c in ipairs(pending) do self:commit(c) end
    self:refreshFrom(self.canvas_h)
end

-- Redraws a lifted stroke into the committed picture and records it as an undo patch. Ink: three whole-stroke
-- disc passes (gray rings outside the black core) into a white scratch that multiplies onto the base. Erase:
-- white discs along the live path.
function PaintWidget:commit(c)
    local R = c.size / 2
    local samples = {}
    if c.erase or not c.smooth then
        midpointPath(c.pts, c.step, function(x, y) samples[#samples + 1] = { x = x, y = y } end)
    else
        samples = self:inkSamples(c.pts)
    end
    local box = { x1 = c.box.x1, y1 = c.box.y1, x2 = c.box.x2, y2 = c.box.y2 }
    for _, p in ipairs(samples) do grow(box, p.x, p.y, p.x + 1, p.y + 1) end
    local pad = math.ceil(R) + 3
    local ox, oy = math.max(0, box.x1 - pad), math.max(0, box.y1 - pad)
    local sw = math.min(self.dimen.w, box.x2 + pad) - ox
    local sh = math.min(self.canvas_h, box.y2 + pad) - oy
    local before = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
    before:blitFrom(self.base, 0, 0, ox, oy, sw, sh)
    if c.erase then
        for _, p in ipairs(samples) do disc(self.base, p.x, p.y, R, Blitbuffer.COLOR_WHITE, 0, 0) end
    else
        local scratch = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
        scratch:fill(Blitbuffer.COLOR_WHITE)
        -- Widest and lightest first, so a ring never covers an earlier core. Each ring is lightened toward
        -- white by the pen grey, so the core lands exactly on the grey.
        local rings = { { R + 1, 0xC8 }, { R + 0.5, 0x70 }, { R, 0x00 } }
        local keep = (255 - c.grey) / 255
        for _, ring in ipairs(rings) do
            local color = Blitbuffer.Color8(math.floor(255 - (255 - ring[2]) * keep + 0.5))
            for _, p in ipairs(samples) do disc(scratch, p.x, p.y, ring[1], color, ox, oy) end
        end
        self.base:blitFrom(scratch, ox, oy, 0, 0, sw, sh, self.base.setPixelMultiply)
        scratch:free()
    end
    local after = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
    after:blitFrom(self.base, 0, 0, ox, oy, sw, sh)
    self:pushPatch({ x = ox, y = oy, w = sw, h = sh, before = before, after = after })
    self:showBase(ox, oy, sw, sh)
end

-- Marks the 4-connected region around (sx, sy) in a w*h byte mask. A light seed spreads over every pixel at or
-- above FILL_WALL; a dark seed (an earlier dark fill) only over its exact value. Returns the mask and its box.
local function floodMask(bb, sx, sy)
    local w, h, stride = bb:getWidth(), bb:getHeight(), tonumber(bb.stride)
    local px = ffi.cast("uint8_t*", bb.data)
    local seed = px[sy * stride + sx]
    local lo, hi = FILL_WALL, 255
    if seed < FILL_WALL then lo, hi = seed, seed end
    local mask = ffi.new("uint8_t[?]", w * h)
    local function open(x, y)
        local v = px[y * stride + x]
        return v >= lo and v <= hi and mask[y * w + x] == 0
    end
    local x1, y1, x2, y2 = sx, sy, sx, sy
    local stack = { sx, sy }
    while #stack > 0 do
        local y = table.remove(stack)
        local x = table.remove(stack)
        if open(x, y) then
            local l, r = x, x
            while l > 0 and open(l - 1, y) do l = l - 1 end
            while r < w - 1 and open(r + 1, y) do r = r + 1 end
            ffi.fill(mask + y * w + l, r - l + 1, 1)
            if l < x1 then x1 = l end
            if r > x2 then x2 = r end
            if y < y1 then y1 = y end
            if y > y2 then y2 = y end
            for ny = y - 1, y + 1, 2 do
                if ny >= 0 and ny < h then
                    local run = false
                    for nx = l, r do
                        if open(nx, ny) then
                            if not run then stack[#stack + 1] = nx stack[#stack + 1] = ny run = true end
                        else
                            run = false
                        end
                    end
                end
            end
        end
    end
    return mask, x1, y1, x2 + 1, y2 + 1
end

-- Bucket fill at a canvas point into the committed picture, stored as one undo patch of the filled box.
function PaintWidget:fillAt(x, y)
    self:commitPending()
    local base = self.base
    local mask, x1, y1, x2, y2 = floodMask(base, x, y)
    local sw, sh = x2 - x1, y2 - y1
    local before = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
    before:blitFrom(base, 0, 0, x1, y1, sw, sh)
    local w, stride = base:getWidth(), tonumber(base.stride)
    local px = ffi.cast("uint8_t*", base.data)
    local grey = GREYS[self.cfg.fill_grey]
    local changed = false
    for row = y1, y2 - 1 do
        local m, p = row * w, row * stride
        for col = x1, x2 - 1 do
            if mask[m + col] ~= 0 and px[p + col] ~= grey then px[p + col] = grey changed = true end
        end
    end
    if not changed then
        before:free()
        return
    end
    local after = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
    after:blitFrom(base, 0, 0, x1, y1, sw, sh)
    self:pushPatch({ x = x1, y = y1, w = sw, h = sh, before = before, after = after })
    self:showBase(x1, y1, sw, sh)
    self:refreshFrom(self.canvas_h)
end

-- Copies the committed picture over the canvas rect, re-inks strokes still under a finger, repaints.
function PaintWidget:showBase(x, y, w, h)
    self.canvas:blitFrom(self.base, x, y, x, y, w, h)
    for _, c in pairs(self.contacts) do
        local b = c.box
        if b and b.x1 < x + w and b.x2 > x and b.y1 < y + h and b.y2 > y then
            midpointPath(c.pts, c.step, function(sx, sy) self:stamp(c, sx, sy, false) end)
        end
    end
    UIManager:setDirty(self, "ui", Geom:new{ x = x, y = y, w = w, h = h })
end

local function freePatch(p)
    p.before:free()
    p.after:free()
end

function PaintWidget:pushPatch(p)
    for _, r in ipairs(self.redo) do
        self.undo_bytes = self.undo_bytes - r.w * r.h * 2
        freePatch(r)
    end
    self.redo = {}
    self.undo[#self.undo + 1] = p
    self.undo_bytes = self.undo_bytes + p.w * p.h * 2
    while #self.undo > 1 and (#self.undo > UNDO_DEPTH or self.undo_bytes > UNDO_BYTES) do
        local old = table.remove(self.undo, 1)
        self.undo_bytes = self.undo_bytes - old.w * old.h * 2
        freePatch(old)
    end
end

-- Moves the newest patch from one stack to the other and puts its before (undo) or after (redo) on the canvas.
function PaintWidget:stepHistory(from, to, side)
    self:commitPending()
    local p = table.remove(from)
    if not p then return end
    to[#to + 1] = p
    self.base:blitFrom(p[side], p.x, p.y, 0, 0, p.w, p.h)
    self:showBase(p.x, p.y, p.w, p.h)
end

function PaintWidget:clearCanvas()
    self:commitPending()
    local w, h = self.dimen.w, self.canvas_h
    local before = self.base:copy()
    local after = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    after:fill(Blitbuffer.COLOR_WHITE)
    self.base:fill(Blitbuffer.COLOR_WHITE)
    self:pushPatch({ x = 0, y = 0, w = w, h = h, before = before, after = after })
    self:showBase(0, 0, w, h)
end

-- Dev tool: numbered gray guide shapes to trace, one stroke each, in order. Guides land in _G.PAINT_GUIDES and
-- the finger events in _G.PAINT_LOG, so traced input can be compared with the intended shape.
local function guideShapes(w, h)
    local cw, ch = w / 3, h / 5
    local shapes = {}
    local function cell(i) return ((i - 1) % 3) * cw, math.floor((i - 1) / 3) * ch end
    local function add(i, name, fn)
        local ox, oy = cell(i)
        local pts = {}
        local function P(u, v) pts[#pts + 1] = { x = math.floor(ox + u * cw + 0.5), y = math.floor(oy + v * ch + 0.5) } end
        fn(P)
        shapes[#shapes + 1] = { name = name, pts = pts }
    end
    local function arc(P, cu, cv, ru, rv, a0, a1, n)
        for k = 0, n do
            local a = a0 + (a1 - a0) * k / n
            P(cu + ru * math.cos(a), cv + rv * math.sin(a))
        end
    end
    add(1, "horizontal", function(P) P(0.12, 0.5) P(0.88, 0.5) end)
    add(2, "diagonal", function(P) P(0.12, 0.85) P(0.88, 0.15) end)
    add(3, "vertical", function(P) P(0.5, 0.1) P(0.5, 0.9) end)
    add(4, "arrow", function(P) P(0.1, 0.5) P(0.85, 0.5) P(0.68, 0.3) P(0.85, 0.5) P(0.68, 0.7) end)
    add(5, "corner", function(P) P(0.2, 0.15) P(0.2, 0.85) P(0.85, 0.85) end)
    add(6, "zigzag", function(P) P(0.1, 0.75) P(0.3, 0.25) P(0.5, 0.75) P(0.7, 0.25) P(0.9, 0.75) end)
    add(7, "square", function(P) P(0.2, 0.2) P(0.8, 0.2) P(0.8, 0.8) P(0.2, 0.8) P(0.2, 0.2) end)
    add(8, "triangle", function(P) P(0.5, 0.15) P(0.85, 0.85) P(0.15, 0.85) P(0.5, 0.15) end)
    add(9, "circle", function(P) arc(P, 0.5, 0.5, 0.35, 0.38, -math.pi / 2, 1.5 * math.pi, 48) end)
    add(10, "S-curve", function(P)
        for k = 0, 40 do local t = k / 40 P(0.1 + 0.8 * t, 0.5 - 0.35 * math.sin(t * 2 * math.pi)) end
    end)
    add(11, "arc", function(P) arc(P, 0.5, 0.85, 0.4, 0.7, math.pi * 1.1, math.pi * 1.9, 30) end)
    add(12, "wave", function(P)
        for k = 0, 60 do local t = k / 60 P(0.08 + 0.84 * t, 0.5 - 0.25 * math.sin(t * 4 * math.pi)) end
    end)
    add(13, "star", function(P)
        for _, k in ipairs({ 0, 2, 4, 1, 3, 0 }) do
            local a = -math.pi / 2 + k * 2 * math.pi / 5
            P(0.5 + 0.38 * math.cos(a), 0.52 + 0.4 * math.sin(a))
        end
    end)
    add(14, "spiral", function(P)
        for k = 0, 80 do
            local t = k / 80
            local a, r = t * 4 * math.pi, 0.05 + 0.33 * t
            P(0.5 + r * math.cos(a) * 0.9, 0.5 + r * math.sin(a))
        end
    end)
    add(15, "heart", function(P)
        for k = 0, 60 do
            local t = k / 60 * 2 * math.pi
            P(0.5 + 0.022 * 16 * math.sin(t) ^ 3,
              0.45 - 0.022 * (13 * math.cos(t) - 5 * math.cos(2 * t) - 2 * math.cos(3 * t) - math.cos(4 * t)))
        end
    end)
    return shapes
end

function PaintWidget:showGuides()
    local shapes = guideShapes(self.dimen.w, self.canvas_h)
    self:commitPending()
    self.canvas:fill(Blitbuffer.COLOR_WHITE)
    local gray = Blitbuffer.Color8(0xB0)
    for i, sh in ipairs(shapes) do
        local p = sh.pts
        for k = 1, #p - 1 do
            local steps = math.max(1, math.max(math.abs(p[k + 1].x - p[k].x), math.abs(p[k + 1].y - p[k].y)))
            for j = 0, steps do
                disc(self.canvas, math.floor(p[k].x + (p[k + 1].x - p[k].x) * j / steps + 0.5),
                    math.floor(p[k].y + (p[k + 1].y - p[k].y) * j / steps + 0.5), 2, gray, 0, 0)
            end
        end
        disc(self.canvas, p[1].x, p[1].y, 9, Blitbuffer.COLOR_BLACK, 0, 0)
        RenderText:renderUtf8Text(self.canvas, p[1].x + 14, p[1].y - 10, self.face, tostring(i), false, false,
            Blitbuffer.COLOR_BLACK)
    end
    self.base:blitFrom(self.canvas, 0, 0, 0, 0, self.dimen.w, self.canvas_h)
    _G.PAINT_GUIDES = shapes
    _G.PAINT_LOG = {}
    UIManager:setDirty(self, "full")
end

function PaintWidget:saveCfg()
    G_reader_settings:saveSetting("paint", self.cfg)
end

-- Refreshes everything from y down: the bar plus any popover above it.
function PaintWidget:refreshFrom(top)
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = top, w = self.dimen.w, h = self.dimen.h - top })
end

-- Icons are rendered once per widget into white BB8 tiles.
function PaintWidget:icon(name)
    local tile = self.icons[name]
    if tile then return tile end
    local px = self.icon_px
    tile = Blitbuffer.new(px, px, Blitbuffer.TYPE_BB8)
    tile:fill(WHITE)
    local img = ImageWidget:new{ file = ICON_DIR .. name .. ".svg", width = px, height = px, alpha = true }
    img:paintTo(tile, 0, 0)
    img:free()
    self.icons[name] = tile
    return tile
end

-- mode: nil plain, "inv" white on black, "dim" greyed out.
function PaintWidget:drawIcon(bb, name, cx, cy, mode)
    local px = self.icon_px
    local x, y = cx - math.floor(px / 2), cy - math.floor(px / 2)
    if mode == "inv" then bb:invertblitFrom(self:icon(name), x, y, 0, 0, px, px)
    else bb:blitFrom(self:icon(name), x, y, 0, 0, px, px) end
    if mode == "dim" then bb:lightenRect(x, y, px, px, 0.7) end
end

function PaintWidget:drawLabel(bb, x, cy, text, fg)
    local face = self.label_face
    RenderText:renderUtf8Text(bb, x, cy + math.floor(face.size / 3), face, text, false, false, fg or BLACK)
end

function PaintWidget:slotW()
    return math.floor(self.dimen.w / #STRIP)
end

-- Pen chip dot: the true brush size in the pen grey, ringed white so it shows on the inverted chip too.
function PaintWidget:penDot(bb, cx, cy)
    local r = math.max(2, math.floor(SIZES[self.cfg.size] / 2 + 0.5))
    disc(bb, cx, cy, r + 2, WHITE, 0, 0)
    disc(bb, cx, cy, r, Blitbuffer.Color8(GREYS[self.cfg.grey]), 0, 0)
end

function PaintWidget:drawBar(bb, x, y)
    local w, h, px = self.dimen.w, self.bar_h, self.icon_px
    bb:paintRect(x, y, w, h, WHITE)
    bb:paintRect(x, y, w, 2, BLACK)
    local sw = self:slotW()
    local cy = y + math.floor(h / 2) + 1
    for _, i in ipairs({ 1, 3 }) do bb:paintRect(x + i * sw, y + 14, 2, h - 26, Blitbuffer.COLOR_GRAY_9) end
    for i, id in ipairs(STRIP) do
        local cx = x + math.floor((i - 0.5) * sw)
        local chip = id == "pen" and math.floor(px * 0.9) or 0
        local icx = cx - math.floor(chip / 2)
        local mode
        if id == self.cfg.tool then
            local bw = px + chip + 28
            bb:paintRoundedRect(cx - math.floor(bw / 2), y + 10, bw, h - 18, BLACK, 10)
            mode = "inv"
        elseif (id == "undo" and #self.undo == 0 and #self.pending == 0) or (id == "redo" and #self.redo == 0) then
            mode = "dim"
        end
        self:drawIcon(bb, STRIP_ICONS[id], icx, cy, mode)
        if id == "pen" then self:penDot(bb, icx + math.floor(px / 2) + math.floor(chip / 2) + 2, cy) end
    end
end

function PaintWidget:onUiTouch(ges)
    local x, y = ges.pos.x, ges.pos.y
    if self.pop and self:inPop(x, y) then
        self:hitPop(x, y)
    elseif y >= self.canvas_h then
        self:hitBar(x)
    end
    return true
end

function PaintWidget:hitBar(x)
    local id = STRIP[math.min(#STRIP, math.floor(x / self:slotW()) + 1)]
    local top = self.pop and self.pop.y or self.canvas_h
    if id == "menu" then
        self:togglePop("menu")
    elseif id == "undo" then
        self.pop = nil
        self:stepHistory(self.undo, self.redo, "before")
    elseif id == "redo" then
        self.pop = nil
        self:stepHistory(self.redo, self.undo, "after")
    elseif id ~= self.cfg.tool then
        -- First tap picks the tool; a tap on the active tool opens its options.
        self.pop = nil
        self.cfg.tool = id
        self:saveCfg()
    else
        self:togglePop(id)
    end
    if self.pop then top = math.min(top, self.pop.y) end
    self:refreshFrom(top)
end

-- Popovers ---------------------------------------------------------------------------------------------------

function PaintWidget:inPop(x, y)
    local p = self.pop
    return p and x >= p.x and x < p.x + p.w and y >= p.y and y < p.y + p.h
end

function PaintWidget:closePop()
    local p = self.pop
    if not p then return end
    self.pop = nil
    self:refreshFrom(p.y)
end

function PaintWidget:togglePop(id)
    if self.pop and self.pop.id == id then
        self.pop = nil
        return
    end
    self.pop = self:buildPop(id)
end

-- Rows of cells; each row is a list of { w = cells wide, draw = fn(bb, x, y, w, h), act = fn or nil, divider }.
-- Cells are one bar height square, so every target is as big as a bar button.
function PaintWidget:buildPop(id)
    local u, pad = self.bar_h, 8
    local rows = self["pop_" .. id](self)
    local cols = 0
    for _, row in ipairs(rows) do
        local n = 0
        for _, cell in ipairs(row) do n = n + (type(cell.w) == "number" and cell.w or 1) end
        cols = math.max(cols, n)
    end
    local pw, ph = cols * u + 2 * pad, #rows * u + 2 * pad
    local slot = 0
    for i, s in ipairs(STRIP) do if s == id then slot = i end end
    local cx = math.floor((slot - 0.5) * self:slotW())
    local px = math.max(4, math.min(self.dimen.w - pw - 4, cx - math.floor(pw / 2)))
    local pop = { id = id, x = px, y = self.canvas_h - ph - 8, w = pw, h = ph, cells = {} }
    for r, row in ipairs(rows) do
        local cx0 = px + pad
        local cy0 = pop.y + pad + (r - 1) * u
        for _, cell in ipairs(row) do
            local cw = (cell.w == "fill") and (pw - 2 * pad) or (cell.w or 1) * u
            cell.x, cell.y, cell.cw, cell.ch = cx0, cy0, cw, u
            pop.cells[#pop.cells + 1] = cell
            cx0 = cx0 + cw
        end
    end
    return pop
end

function PaintWidget:hitPop(x, y)
    for _, cell in ipairs(self.pop.cells) do
        if cell.act and x >= cell.x and x < cell.x + cell.cw and y >= cell.y and y < cell.y + cell.ch then
            local id, top = self.pop.id, self.pop.y
            local keep = cell.act()
            if self.closed then return end
            if keep and self.pop then self.pop = self:buildPop(id) else self.pop = nil end
            self:refreshFrom(math.min(top, self.pop and self.pop.y or top))
            return
        end
    end
end

function PaintWidget:drawPop(bb, ox, oy)
    local p = self.pop
    bb:paintRoundedRect(ox + p.x, oy + p.y, p.w, p.h, WHITE, 10)
    bb:paintBorder(ox + p.x, oy + p.y, p.w, p.h, 2, BLACK, 10)
    for _, cell in ipairs(p.cells) do cell.draw(bb, ox + cell.x, oy + cell.y, cell.cw, cell.ch) end
end

local function ring(bb, x, y, w, h)
    bb:paintBorder(x + 4, y + 4, w - 8, h - 8, 3, BLACK, 10)
end

-- A cell that sets cfg[key] = value; selected cells get a ring.
function PaintWidget:choiceCell(key, value, draw)
    return {
        draw = function(bb, x, y, w, h)
            draw(bb, x + math.floor(w / 2), y + math.floor(h / 2))
            if self.cfg[key] == value then ring(bb, x, y, w, h) end
        end,
        act = function()
            self.cfg[key] = value
            self:saveCfg()
            return true
        end,
    }
end

function PaintWidget:sizeCells(key, sizes, filled)
    local row = {}
    for i, s in ipairs(sizes) do
        local r = math.min(math.floor(self.bar_h / 2) - 10, math.max(2, math.floor(s / 2 + 0.5)))
        row[i] = self:choiceCell(key, i, function(bb, cx, cy)
            if filled then disc(bb, cx, cy, r, BLACK, 0, 0)
            else bb:paintCircle(cx, cy, r, BLACK, 2) end
        end)
    end
    return row
end

function PaintWidget:greyCells(key)
    local row = {}
    local half = math.floor(self.bar_h * 0.28)
    for i, g in ipairs(GREYS) do
        row[i] = self:choiceCell(key, i, function(bb, cx, cy)
            bb:paintRoundedRect(cx - half, cy - half, 2 * half, 2 * half, Blitbuffer.Color8(g), 6)
            bb:paintBorder(cx - half, cy - half, 2 * half, 2 * half, 2, BLACK, 6)
        end)
    end
    return row
end

-- Full-width row: icon, serif label, on/off switch.
function PaintWidget:switchRow(key, icon, label)
    return { {
        w = "fill",
        draw = function(bb, x, y, w, h)
            local u, cy = self.bar_h, y + math.floor(h / 2)
            self:drawIcon(bb, icon, x + math.floor(u / 2), cy)
            self:drawLabel(bb, x + u, cy, label)
            local sw, sh = math.floor(u * 0.8), math.floor(u * 0.42)
            local sx, sy = x + w - sw - 10, cy - math.floor(sh / 2)
            local kr = math.floor(sh / 2) - 4
            if self.cfg[key] then
                bb:paintRoundedRect(sx, sy, sw, sh, BLACK, math.floor(sh / 2))
                disc(bb, sx + sw - math.floor(sh / 2), cy, kr, WHITE, 0, 0)
            else
                bb:paintBorder(sx, sy, sw, sh, 2, BLACK, math.floor(sh / 2))
                disc(bb, sx + math.floor(sh / 2), cy, kr, BLACK, 0, 0)
            end
        end,
        act = function()
            self.cfg[key] = not self.cfg[key]
            self:saveCfg()
            return true
        end,
    } }
end

-- Full-width row: icon and serif label; act returns true to keep the popover open.
function PaintWidget:actionRow(icon, label, act)
    return { {
        w = "fill",
        draw = function(bb, x, y, w, h)
            local cy = y + math.floor(h / 2)
            self:drawIcon(bb, icon, x + math.floor(self.bar_h / 2), cy, not act and "dim" or nil)
            self:drawLabel(bb, x + self.bar_h, cy, label, not act and Blitbuffer.COLOR_GRAY_9 or nil)
        end,
        act = act,
    } }
end

function PaintWidget:pop_pen()
    return {
        self:sizeCells("size", SIZES, true),
        self:greyCells("grey"),
        self:switchRow("smooth", "wave-sine", _("Smooth")),
        self:switchRow("shapes", "shape", _("Shapes")),
    }
end

function PaintWidget:pop_eraser()
    return { self:sizeCells("eraser", ERASER_SIZES, false) }
end

function PaintWidget:pop_fill()
    return { self:greyCells("fill_grey") }
end

function PaintWidget:pop_menu()
    local grid_row = {}
    for i, g in ipairs(GRIDS) do
        grid_row[i] = self:choiceCell("grid", g, function(bb, cx, cy) self:drawIcon(bb, GRID_ICONS[g], cx, cy) end)
    end
    local function step(d)
        return function()
            self.cfg.grid_size = math.max(GRID_MIN, math.min(GRID_MAX, self.cfg.grid_size + d))
            self:saveCfg()
            return true
        end
    end
    local function iconCell(icon, act)
        return { draw = function(bb, x, y, w, h)
            self:drawIcon(bb, icon, x + math.floor(w / 2), y + math.floor(h / 2))
        end, act = act }
    end
    local size_row = {
        iconCell("minus", step(-GRID_STEP)),
        { w = 3, draw = function(bb, x, y, w, h)
            local text = tostring(self.cfg.grid_size)
            local tw = RenderText:sizeUtf8Text(0, w, self.label_face, text, false, false).x
            self:drawLabel(bb, x + math.floor((w - tw) / 2), y + math.floor(h / 2), text)
        end },
        iconCell("plus", step(GRID_STEP)),
    }
    local divider = { { w = "fill", draw = function(bb, x, y, w, h)
        bb:paintRect(x + 6, y + math.floor(h / 2), w - 12, 2, Blitbuffer.COLOR_GRAY_9)
    end } }
    return {
        self:actionRow("device-floppy", _("Save"), function() self:save() end),
        self:actionRow("folder-open", _("Open"), nil),
        self:actionRow("trash", _("Clear"), function() self:clearCanvas() end),
        self:actionRow("x", _("Close"), function() UIManager:close(self, "full") end),
        divider,
        grid_row,
        size_row,
    }
end

function PaintWidget:save()
    self:commitPending()
    if lfs.attributes(DIR, "mode") ~= "directory" then lfs.mkdir(DIR) end
    local path = DIR .. "/" .. os.date("%Y-%m-%d %H-%M-%S") .. ".png"
    self.base:writePNG(path)
    UIManager:show(InfoMessage:new{ text = _("Saved ") .. path:match("([^/]+)$"), timeout = 2 })
end

function PaintWidget:paintTo(bb, x, y)
    bb:blitFrom(self.canvas, x, y, 0, 0, self.dimen.w, self.canvas_h)
    self:drawBar(bb, x, y + self.canvas_h)
    if self.pop then self:drawPop(bb, x, y) end
end

function PaintWidget:onCloseWidget()
    self.closed = true
    self:unhookInput()
    UIManager:unschedule(self.clean_cb)
    self.canvas:free()
    self.base:free()
    for _, p in ipairs(self.undo) do freePatch(p) end
    for _, p in ipairs(self.redo) do freePatch(p) end
    for _, tile in pairs(self.icons) do tile:free() end
end

local Paint = WidgetContainer:extend{ name = "paint" }

function Paint:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Found by flag, not a module field: `ink reload` swaps the module and a second canvas would stack.
function Paint:open()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_paint then return w.widget end
    end
    local widget = PaintWidget:new{}
    UIManager:show(widget, "full")
    return widget
end

function Paint:addToMainMenu(menu_items)
    menu_items.paint = {
        text = _("Paint"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return Paint
