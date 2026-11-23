-- Paper kit: the house-style components, painted straight into a blitbuffer on a fixed grid.
-- Sizes are in units sized by physical density: 351 units span the Kindle's 600 px at 167 dpi, so a part
-- is the same size in millimetres on every reader and a bigger screen fits more units (W x H).
-- Every component paints into a rect and returns it, so a screen keeps the rects as its tap targets.
-- Meant to move to a shared place once a second app uses it.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local IconWidget = require("ui/widget/iconwidget")
local NetworkMgr = require("ui/network/manager")
local RenderText = require("ui/rendertext")
local Screen = Device.screen
local datetime = require("datetime")

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE

local Kit = {}
Kit.__index = Kit

-- Grid: margin and gap are one unit of spacing (G); categories are split by 2G.
Kit.G = 12
Kit.BUTTON = 40
Kit.STEP = 24
Kit.BAR_H = 24
Kit.SHADOW = 4
Kit.TOPBAR = 46
-- The four text sizes every app shares.
Kit.SIZES = { title = 22, subtitle = 16, normal = 14, small = 11 }

function Kit.new(icon_dir)
    local self = setmetatable({}, Kit)
    self.w, self.h = Screen:getWidth(), Screen:getHeight()
    self.u = math.min(Screen:getDPI() / 97.7, self.w / 300)
    self.W, self.H = self.w / self.u, self.h / self.u
    self.font_scale = Screen:scaleBySize(1000) / 1000
    self.line = math.max(2, math.floor(self.u * 1.5 + 0.5))
    self.icon_dir = icon_dir
    self.faces, self.icons = {}, {}
    return self
end

function Kit:px(units) return math.floor(units * self.u + 0.5) end

function Kit:face(role)
    local f = self.faces[role]
    if not f then
        f = Font:getFace("NotoSerif-Bold.ttf", self:px(Kit.SIZES[role]) / self.font_scale)
        self.faces[role] = f
    end
    return f
end

function Kit:textWidth(str, role)
    return RenderText:sizeUtf8Text(0, self.w, self:face(role), str, true, false).x
end

-- Text sits on a baseline, so it lines up with the bottoms of the things beside it.
function Kit:text(bb, str, role, x, baseline, anchor, color)
    local w = self:textWidth(str, role)
    if anchor == "middle" then x = x - math.floor(w / 2) elseif anchor == "end" then x = x - w end
    RenderText:renderUtf8Text(bb, x, baseline, self:face(role), str, true, false, color or BLACK)
    return w
end

function Kit:icon(bb, name, x, y, size, invert)
    local key = name .. size .. (invert and "i" or "")
    local w = self.icons[key]
    if not w then
        w = IconWidget:new{ file = self.icon_dir .. "/" .. name .. ".svg", width = size, height = size,
            alpha = true, invert = invert }
        self.icons[key] = w
    end
    w:paintTo(bb, x, y)
end

function Kit:box(bb, x, y, w, h, fill)
    bb:paintRect(x, y, w, h, fill or WHITE)
    bb:paintBorder(x, y, w, h, self.line, BLACK)
end

-- Raised: a solid shadow under the button, exactly as wide as it.
function Kit:raised(bb, x, y, w, h, fill)
    self:box(bb, x, y, w, h, fill)
    bb:paintRect(x, y + h, w, self:px(Kit.SHADOW), BLACK)
    return { x = x, y = y, w = w, h = h + self:px(Kit.SHADOW) }
end

-- Colour patterns for the ramp stops, at line weight: blank, dots, diagonal hatch, solid.
Kit.PATTERNS = { "blank", "dots", "hatch", "solid" }
function Kit:pattern(bb, x, y, w, h, kind)
    bb:paintRect(x, y, w, h, kind == "solid" and BLACK or WHITE)
    local l = self.line
    if kind == "dots" then
        for py = y + l, y + h - l, 3 * l do
            for px = x + l, x + w - l, 3 * l do bb:paintRect(px, py, l, l, BLACK) end
        end
    elseif kind == "hatch" then
        local step = math.floor(2.5 * l)
        for start = x - h, x + w, step do
            for i = 0, h - 1 do
                local px = start + i
                if px >= x and px + l <= x + w then bb:paintRect(px, y + h - 1 - i, l, 1, BLACK) end
            end
        end
    end
end

-- A bar filled to frac, with dotted ticks inside at line weight (white over the fill).
function Kit:bar(bb, x, y, w, frac, ticks)
    local h = self:px(Kit.BAR_H)
    self:box(bb, x, y, w, h)
    local fill = math.floor(w * math.max(0, math.min(1, frac)) + 0.5)
    if fill > 0 then bb:paintRect(x, y, fill, h, BLACK) end
    for k = 1, (ticks or 10) - 1 do
        local tx = x + math.floor(w * k / (ticks or 10))
        local color = tx < x + fill and WHITE or BLACK
        for ty = y + 2 * self.line, y + h - 3 * self.line, 2 * self.line do
            bb:paintRect(tx, ty, self.line, self.line, color)
        end
    end
end

-- Slide switch: on is black with the knob right and an I; off is white with the knob left and an O.
function Kit:toggle(bb, x, y, on)
    local w, h, k, p = self:px(52), self:px(26), self:px(18), self:px(4)
    self:box(bb, x, y, w, h, on and BLACK or WHITE)
    if on then
        bb:paintRect(x + w - p - k, y + p, k, k, WHITE)
        bb:paintRect(x + p + math.floor(k / 2), y + p + self.line, self.line, k - 2 * self.line, WHITE)
    else
        bb:paintRect(x + p, y + p, k, k, BLACK)
        local r = math.floor(k / 2)
        bb:paintCircle(x + w - p - r, y + p + r, r - self.line, BLACK, self.line)
    end
    return { x = x, y = y, w = w, h = h }
end

local function batteryIcon(capacity, charging)
    if charging then return "battery-charging" end
    if capacity >= 88 then return "battery-4" end
    if capacity >= 63 then return "battery-3" end
    if capacity >= 38 then return "battery-2" end
    if capacity >= 13 then return "battery-1" end
    return "battery"
end

-- The shared top bar: back chevron, title, then time, Wi-Fi and battery level. Returns the back rect.
function Kit:topBar(bb, title)
    local G, ic = self:px(Kit.G), self:px(20)
    local h = self:px(Kit.TOPBAR)
    bb:paintRect(0, 0, self.w, h, WHITE)
    local base = self:px(31)
    local iy = base - ic + self:px(3)
    self:icon(bb, "chevron-left", G, iy, ic)
    self:text(bb, title, "title", G + ic + self:px(8), base)
    local pd = Device:getPowerDevice()
    local capacity = pd:getCapacity()
    local x = self.w - G - self:text(bb, tostring(capacity), "normal", self.w - G, base, "end")
    x = x - self:px(4) - ic
    self:icon(bb, batteryIcon(capacity, pd:isCharging()), x, iy, ic)
    x = x - self:px(8) - ic
    self:icon(bb, NetworkMgr:isWifiOn() and "wifi" or "wifi-off", x, iy, ic)
    local clock = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
    self:text(bb, clock, "normal", x - self:px(8), base, "end")
    bb:paintRect(0, h - self.line, self.w, self.line, BLACK)
    return { x = 0, y = 0, w = G + ic + self:px(8) + self:textWidth(title, "title"), h = h }
end

-- A small raised square with a minus or plus, the height of a bar.
function Kit:stepButton(bb, x, y, sign)
    local s = self:px(Kit.STEP)
    local r = self:raised(bb, x, y, s, s)
    local arm, half = self:px(12), math.floor(self.line / 2)
    bb:paintRect(x + math.floor((s - arm) / 2), y + math.floor(s / 2) - half, arm, self.line, BLACK)
    if sign > 0 then bb:paintRect(x + math.floor(s / 2) - half, y + math.floor((s - arm) / 2), self.line, arm, BLACK) end
    return r
end

-- A row of segments sharing one frame, like tabs; the chosen one is inverted below its band.
function Kit:segments(bb, x, y, w, h, band_h, items, chosen)
    local rects = {}
    self:box(bb, x, y, w, h)
    for i, it in ipairs(items) do
        local sx = x + math.floor(w * (i - 1) / #items)
        local ex = x + math.floor(w * i / #items)
        self:pattern(bb, sx, y, ex - sx, band_h, it.pattern)
        self:text(bb, it.label, "normal", math.floor((sx + ex) / 2), y + h - math.floor((h - band_h) / 2) + self:px(5), "middle")
        if i > 1 then bb:paintRect(sx, y, self.line, h, BLACK) end
        rects[i] = { x = sx, y = y, w = ex - sx, h = h }
    end
    bb:paintRect(x, y + band_h, w, self.line, BLACK)
    bb:paintBorder(x, y, w, h, self.line, BLACK)
    local r = rects[chosen]
    if r then
        local right = chosen == #items and self.line or 0
        bb:invertRect(r.x + self.line, y + band_h + self.line, r.w - self.line - right, h - band_h - 2 * self.line)
    end
    return rects
end

function Kit.hit(r, x, y)
    return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h
end

Kit.BLACK, Kit.WHITE = BLACK, WHITE
return Kit
