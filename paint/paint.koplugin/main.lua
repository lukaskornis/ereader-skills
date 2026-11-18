--[[
Paint: full-screen canvas drawn with a finger. A touch or pan draws straight into the framebuffer and a
copy canvas, and only the touched rect is refreshed with A2. Shortly after the last stroke the rect gets
one clean AUTO refresh. The bottom bar holds tools; it is never drawn over by the canvas.
]]
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local InfoMessage = require("ui/widget/infomessage")
local lfs = require("libs/libkoreader-lfs")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local time = require("ui/time")
local _ = require("gettext")
local Screen = Device.screen

local DIR = "/mnt/onboard/paint"
local CLEAN_DELAY = 0.35
local SIZES = { 3, 7, 16 }
local STRAIGHT_MIN = 14
local UNDO_DEPTH = 8

local BUTTONS = {
    { id = "s1", label = "·" },
    { id = "s2", label = "●" },
    { id = "s3", label = "⬤" },
    { id = "erase", label = "Erase" },
    { id = "clear", label = "Clear" },
    { id = "save", label = "Save" },
    { id = "close", label = "✕" },
}

local PaintWidget = InputContainer:extend{
    covers_fullscreen = true,
    is_paint = true,
}

function PaintWidget:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.bar_h = Screen:scaleBySize(56)
    self.canvas_h = self.dimen.h - self.bar_h
    self.canvas = Blitbuffer.new(self.dimen.w, self.canvas_h, Blitbuffer.TYPE_BB8)
    self.canvas:fill(Blitbuffer.COLOR_WHITE)
    self.face = Font:getFace("cfont", 26)
    self.size_idx = 2
    self.erasing = false
    self.last = nil
    self.dirty = nil
    self.pts = {}
    self.undo = {}
    self.clean_cb = function() self:onIdle() end
    local full = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }
    self:registerTouchZones({
        { id = "paint_touch", ges = "touch", screen_zone = full, handler = function(g) return self:onPoint(g, true) end },
        { id = "paint_pan", ges = "pan", screen_zone = full, handler = function(g) return self:onPoint(g, false) end },
        { id = "paint_pan_end", ges = "pan_release", screen_zone = full, handler = function() self:endStroke() return true end },
        { id = "paint_tap", ges = "tap", screen_zone = full, handler = function() self:endStroke() return true end },
        { id = "paint_undo", ges = "two_finger_tap", screen_zone = full, handler = function() return self:undoStroke() end },
        { id = "paint_hold", ges = "hold", screen_zone = full, handler = function() return true end },
        { id = "paint_swipe", ges = "swipe", screen_zone = full, handler = function() self:endStroke() return true end },
    })
end

function PaintWidget:brush()
    return self.erasing and SIZES[self.size_idx] * 2 or SIZES[self.size_idx]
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

function PaintWidget:stamp(x, y)
    local R = self:brush() / 2
    local color = self.erasing and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
    local x1, y1, x2, y2 = disc(self.canvas, x, y, R, color, 0, 0)
    if x2 <= x1 then return end
    disc(Screen.bb, x, y, R, color, 0, 0)
    self.dirty = grow(self.dirty, x1, y1, x2, y2)
    self.stroke_box = grow(self.stroke_box, x1, y1, x2, y2)
end

-- Straight capsule between raw points: no smoothing while drawing, so a fast stroke never gaps or waves.
function PaintWidget:line(x0, y0, x1, y1)
    local dx, dy = x1 - x0, y1 - y0
    local step = math.max(1, math.floor(self:brush() / 4))
    local n = math.max(1, math.floor(math.max(math.abs(dx), math.abs(dy)) / step))
    for i = 1, n do
        self:stamp(math.floor(x0 + dx * i / n + 0.5), math.floor(y0 + dy * i / n + 0.5))
    end
end

_G.PAINT_LOG = _G.PAINT_LOG or {}

function PaintWidget:onPoint(ges, is_start)
    local x, y = ges.pos.x, ges.pos.y
    local log = _G.PAINT_LOG
    if #log < 6000 then log[#log + 1] = { time.to_ms(time.now()), x, y, is_start and 1 or 0 } end
    if y >= self.canvas_h then
        if is_start then self:hitBar(x) end
        return true
    end
    if is_start or not self.last then
        self:beginStroke()
        self:stamp(x, y)
        self.pts[1] = { x = x, y = y }
    else
        self:line(self.last.x, self.last.y, x, y)
        local p = self.pts[#self.pts]
        if math.abs(p.x - x) + math.abs(p.y - y) >= 2 then self.pts[#self.pts + 1] = { x = x, y = y } end
    end
    self.last = { x = x, y = y }
    self:flush()
    return true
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

function PaintWidget:pushUndo()
    table.insert(self.undo, self.canvas:copy())
    if #self.undo > UNDO_DEPTH then table.remove(self.undo, 1):free() end
end

-- Two-finger tap: back to the canvas as it was before the last stroke (or clear).
function PaintWidget:undoStroke()
    self.last = nil
    self:finishStroke()
    local prev = table.remove(self.undo)
    if not prev then return true end
    self.canvas:blitFrom(prev, 0, 0, 0, 0, self.dimen.w, self.canvas_h)
    prev:free()
    self.snap = nil
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = 0, w = self.dimen.w, h = self.canvas_h })
    return true
end

function PaintWidget:beginStroke()
    self:finishStroke()
    self:pushUndo()
    self.snap = self.undo[#self.undo]
    self.pts = {}
    self.stroke_box = nil
    self.stroke_erase = self.erasing
    self.stroke_size = self:brush()
end

function PaintWidget:endStroke()
    self.last = nil
    self:flush()
end

-- Redraws the finished stroke from its points: Catmull-Rom through them, three discs per sample
-- (gray rings outside the black core) into a white scratch buffer that multiplies onto the old canvas.
function PaintWidget:finishStroke()
    UIManager:unschedule(self.clean_cb)
    local box, pts = self.stroke_box, self.pts
    self.stroke_box = nil
    self.pts = {}
    if not box then return end
    local rect = Geom:new{ x = box.x1, y = box.y1, w = box.x2 - box.x1, h = box.y2 - box.y1 }
    if not self.stroke_erase and #pts >= 1 and self.snap then
        local pad = 3
        local ox, oy = math.max(0, box.x1 - pad), math.max(0, box.y1 - pad)
        local ex, ey = math.min(self.dimen.w, box.x2 + pad), math.min(self.canvas_h, box.y2 + pad)
        local sw, sh = ex - ox, ey - oy
        local scratch = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
        scratch:fill(Blitbuffer.COLOR_WHITE)
        local R = self.stroke_size / 2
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
        else
            samples[1] = pts[1]
            for i = 1, n - 1 do
                local p1, p2 = pts[i], pts[i + 1]
                local steps = math.max(1, math.max(math.abs(p2.x - p1.x), math.abs(p2.y - p1.y)))
                for k = 1, steps do
                    samples[#samples + 1] = { x = math.floor(p1.x + (p2.x - p1.x) * k / steps + 0.5),
                                              y = math.floor(p1.y + (p2.y - p1.y) * k / steps + 0.5) }
                end
            end
        end
        -- Whole-stroke passes, widest and lightest first, so a ring never covers an earlier core.
        local rings = { { R + 1, 0xC8 }, { R + 0.5, 0x70 }, { R, 0x00 } }
        for _, ring in ipairs(rings) do
            local color = Blitbuffer.Color8(ring[2])
            for _, p in ipairs(samples) do disc(scratch, p.x, p.y, ring[1], color, ox, oy) end
        end
        self.canvas:blitFrom(self.snap, ox, oy, ox, oy, sw, sh)
        self.canvas:blitFrom(scratch, ox, oy, 0, 0, sw, sh, self.canvas.setPixelMultiply)
        scratch:free()
        rect = Geom:new{ x = ox, y = oy, w = sw, h = sh }
    end
    UIManager:setDirty(self, "ui", rect)
end

function PaintWidget:flush()
    local d = self.dirty
    if d then
        self.dirty = nil
        Screen:refreshA2(d.x1, d.y1, d.x2 - d.x1, d.y2 - d.y1)
    end
    if not self.last then
        UIManager:unschedule(self.clean_cb)
        UIManager:scheduleIn(CLEAN_DELAY, self.clean_cb)
    end
end

function PaintWidget:onIdle()
    self:finishStroke()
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
    _G.PAINT_GUIDES = shapes
    _G.PAINT_LOG = {}
    self.snap = nil
    UIManager:setDirty(self, "full")
end

function PaintWidget:buttonRect(i)
    local w = math.floor(self.dimen.w / #BUTTONS)
    return (i - 1) * w, w
end

function PaintWidget:hitBar(x)
    local i = math.min(#BUTTONS, math.floor(x / math.floor(self.dimen.w / #BUTTONS)) + 1)
    local id = BUTTONS[i].id
    if id == "s1" or id == "s2" or id == "s3" then
        self.size_idx = tonumber(id:sub(2))
        self.erasing = false
    elseif id == "erase" then
        self.erasing = not self.erasing
    elseif id == "clear" then
        self:finishStroke()
        self:pushUndo()
        self.canvas:fill(Blitbuffer.COLOR_WHITE)
        UIManager:setDirty(self, "full")
        return
    elseif id == "save" then
        self:save()
    elseif id == "close" then
        UIManager:close(self, "full")
        return
    end
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = self.canvas_h, w = self.dimen.w, h = self.bar_h })
end

function PaintWidget:save()
    if lfs.attributes(DIR, "mode") ~= "directory" then lfs.mkdir(DIR) end
    local path = DIR .. "/" .. os.date("%Y-%m-%d %H-%M-%S") .. ".png"
    self.canvas:writePNG(path)
    UIManager:show(InfoMessage:new{ text = _("Saved ") .. path:match("([^/]+)$"), timeout = 2 })
end

function PaintWidget:drawBar(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.bar_h, Blitbuffer.COLOR_WHITE)
    bb:paintRect(x, y, self.dimen.w, 2, Blitbuffer.COLOR_BLACK)
    local baseline = y + math.floor(self.bar_h / 2) + math.floor(self.face.size / 3)
    for i, b in ipairs(BUTTONS) do
        local bx, bw = self:buttonRect(i)
        local active = (b.id == "erase" and self.erasing)
            or (not self.erasing and b.id == "s" .. self.size_idx)
        local fg = Blitbuffer.COLOR_BLACK
        if active then
            bb:paintRect(x + bx + 4, y + 6, bw - 8, self.bar_h - 10, Blitbuffer.COLOR_BLACK)
            fg = Blitbuffer.COLOR_WHITE
        end
        local tw = RenderText:sizeUtf8Text(0, bw, self.face, b.label, false, false).x
        RenderText:renderUtf8Text(bb, x + bx + math.floor((bw - tw) / 2), baseline, self.face, b.label, false, false, fg)
    end
end

function PaintWidget:paintTo(bb, x, y)
    bb:blitFrom(self.canvas, x, y, 0, 0, self.dimen.w, self.canvas_h)
    self:drawBar(bb, x, y + self.canvas_h)
end

function PaintWidget:onCloseWidget()
    UIManager:unschedule(self.clean_cb)
    self.canvas:free()
    for _, bb in ipairs(self.undo) do bb:free() end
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
