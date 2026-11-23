-- Paper kit: the house-style components, painted straight into a blitbuffer on a fixed grid.
-- Sizes are in units sized by physical density: 351 units span the Kindle's 600 px at 167 dpi, so a part
-- is the same size in millimetres on every reader and a bigger screen fits more units (W x H).
-- Every component paints into a rect and returns it, so a screen keeps the rects as its tap targets.
-- Meant to move to a shared place once a second app uses it.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local NetworkMgr = require("ui/network/manager")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local Screen = Device.screen
local datetime = require("datetime")
local time = require("ui/time")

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
-- Smallest tap target, about 9 mm; smaller visuals get a bigger invisible hit area.
Kit.TOUCH = 36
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
    -- The battery body ends 17/24 down its box, so that line sits on the number's baseline.
    local by = base - math.floor(ic * 17 / 24 + 0.5)
    self:icon(bb, "chevron-left", G, iy, ic)
    self:text(bb, title, "title", G + ic + self:px(8), base)
    local pd = Device:getPowerDevice()
    local capacity = pd:getCapacity()
    local x = self.w - G - self:text(bb, tostring(capacity), "normal", self.w - G, base, "end")
    x = x - self:px(4) - ic
    self:icon(bb, batteryIcon(capacity, pd:isCharging()), x, by, ic)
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

function Kit.grow(r, min)
    local w, h = math.max(r.w, min), math.max(r.h, min)
    return { x = r.x - math.floor((w - r.w) / 2), y = r.y - math.floor((h - r.h) / 2), w = w, h = h }
end

function Kit.hit(r, x, y)
    return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h
end

-- Input mixin for a full-screen InputContainer that keeps a `hits` list of { id, r, live_r, tap, hold, step, drag }.
-- step(n) moves a value by n: a tap steps once, rapid taps step bigger, a hold repeats faster and faster.
-- drag(x) sets a value from the finger: it starts on touch and follows the finger, even off the control, until it lifts.
-- live_r is the rect that can change while the control moves (bar and value, not the buttons); with it, moves
-- refresh only the pixels that changed (see inputRefresh), without it the whole widget refreshes.
local FAST_TAP_S = 0.4
local REPEAT_FIRST_S, REPEAT_MIN_S, REPEAT_SPEEDUP = 0.4, 0.05, 0.8

Kit.Input = {}

function Kit.Input.events(range)
    local events = {}
    for name, ges in pairs{ Tap = "tap", Hold = "hold", Touch = "touch", Pan = "pan", HoldPan = "hold_pan",
            PanRelease = "pan_release", HoldRelease = "hold_release", Swipe = "swipe" } do
        events[name] = { GestureRange:new{ ges = ges, range = range } }
    end
    return events
end

function Kit.Input.mix(widget, kit)
    widget.input_min = kit:px(Kit.TOUCH)
    for k, v in pairs(Kit.Input) do
        if k:sub(1, 2) == "on" or k:sub(1, 5) == "input" then widget[k] = v end
    end
end

-- Exact hits first; then targets smaller than the minimum touch size count as grown to it, around their centre.
function Kit.Input:inputFind(x, y, kind)
    for i = #self.hits, 1, -1 do
        local h = self.hits[i]
        if h[kind] and Kit.hit(h.r, x, y) then return h end
    end
    local min = self.input_min or 0
    for i = #self.hits, 1, -1 do
        local h = self.hits[i]
        if h[kind] and Kit.hit(Kit.grow(h.r, min), x, y) then return h end
    end
end

function Kit.Input:inputById(id)
    for _, h in ipairs(self.hits) do
        if h.id == id then return h end
    end
end

local ffi = require("ffi")
local BB8 = 1
-- Columns closer than this merge into one refresh; each ioctl costs more than a few extra pixels.
local GAP = 16

-- Moving controls refresh like Paint: the widget repaints straight into the screen, the control's live rect is
-- compared byte by byte with how it was, and only the boxes of pixels that changed refresh with A2. Pixels that
-- did not change are never driven, so nothing around the moving part flickers or goes stale.
function Kit.Input:inputRefresh(h)
    if self.closed then return end
    local r = h and h.live_r
    if not r then
        UIManager:setDirty(self, "fast")
        return
    end
    local bb = Screen.bb
    if bb:getType() ~= BB8 or bb:getRotation() ~= 0 then
        self:paintTo(bb, 0, 0)
        Screen:refreshA2(r.x, r.y, r.w, r.h)
        return
    end
    -- Compared 8 pixels at a time, so the rect is widened to 8-pixel words.
    local x8 = r.x - r.x % 8
    r = { x = x8, y = r.y, w = math.ceil((r.x + r.w - x8) / 8) * 8, h = r.h }
    local stride, size = bb.stride, r.w * r.h
    if not self.input_shadow or self.input_shadow_n < size then
        self.input_shadow, self.input_shadow_n = ffi.new("uint8_t[?]", size), size
        self.input_cols = ffi.new("int16_t[?]", 2 * bb:getWidth())
    end
    local shadow, base = self.input_shadow, ffi.cast("uint8_t *", bb.data)
    for row = 0, r.h - 1 do ffi.copy(shadow + row * r.w, base + (r.y + row) * stride + r.x, r.w) end
    self:paintTo(bb, 0, 0)
    -- Per 8-pixel column, the first and last changed row; -1 when the column is unchanged.
    local words = r.w / 8
    local top, bottom = self.input_cols, self.input_cols + bb:getWidth()
    for c = 0, words - 1 do top[c] = -1 end
    for row = 0, r.h - 1 do
        local old = ffi.cast("uint64_t *", shadow + row * r.w)
        local new = ffi.cast("uint64_t *", base + (r.y + row) * stride + r.x)
        for c = 0, words - 1 do
            if old[c] ~= new[c] then
                if top[c] < 0 then top[c] = row end
                bottom[c] = row
            end
        end
    end
    local c = 0
    while c < words do
        if top[c] >= 0 then
            local x0, x1, y0, y1, gap = c, c, top[c], bottom[c], 0
            c = c + 1
            while c < words and gap <= GAP / 8 do
                if top[c] >= 0 then
                    x1, gap = c, 0
                    if top[c] < y0 then y0 = top[c] end
                    if bottom[c] > y1 then y1 = bottom[c] end
                else
                    gap = gap + 1
                end
                c = c + 1
            end
            Screen:refreshA2(r.x + 8 * x0, r.y + y0, 8 * (x1 - x0 + 1), y1 - y0 + 1)
        else
            c = c + 1
        end
    end
end

function Kit.Input:inputBusy() return self.input_drag ~= nil or self.input_repeat ~= nil end

function Kit.Input:inputStep(id, n)
    local h = self:inputById(id)
    if not h then return end
    h.step(n)
    self:inputRefresh(h)
end

function Kit.Input:inputStop()
    if self.input_repeat then UIManager:unschedule(self.input_repeat) end
    if self.input_flush then UIManager:unschedule(self.input_flush); self.input_flush() end
    self.input_repeat, self.input_repeat_id, self.input_drag = nil, nil, nil
end

function Kit.Input:onTouch(_, ges)
    self:inputStop()
    local h = self:inputFind(ges.pos.x, ges.pos.y, "drag")
    if not h or h.step then return false end
    self.input_drag = h.id
    h.drag(ges.pos.x)
    self:inputRefresh(h)
    return true
end

-- Pan events arrive faster than a repaint, so a drag applies only the latest position once per input batch.
function Kit.Input:inputDragTo(x)
    self.input_x = x
    if self.input_flush then return end
    self.input_flush = function()
        self.input_flush = nil
        local h = self:inputById(self.input_drag)
        if not h then return end
        h.drag(self.input_x)
        self:inputRefresh(h)
    end
    UIManager:nextTick(self.input_flush)
end

function Kit.Input:onPan(_, ges)
    if not self.input_drag then
        local start = ges.start_pos or ges.pos
        local h = self:inputFind(start.x, start.y, "drag")
        if not h then return false end
        if self.input_repeat then UIManager:unschedule(self.input_repeat); self.input_repeat = nil end
        self.input_drag = h.id
    end
    self:inputDragTo(ges.pos.x)
    return true
end
Kit.Input.onHoldPan = Kit.Input.onPan

function Kit.Input:onRelease(x)
    local dragging = self.input_drag
    if dragging and x then self.input_x = x end
    self:inputStop()
    return dragging ~= nil
end
function Kit.Input:onPanRelease(_, ges) return self:onRelease(ges.pos.x) end
function Kit.Input:onHoldRelease(_, ges) return self:onRelease(ges.pos.x) or true end
function Kit.Input:onSwipe(_, ges) return self:onRelease(ges.end_pos and ges.end_pos.x) end

function Kit.Input:onTap(_, ges)
    self:inputStop()
    local x, y = ges.pos.x, ges.pos.y
    local h = self:inputFind(x, y, "step") or self:inputFind(x, y, "tap")
    if not h then return true end
    if h.step then
        local now = time.now()
        if self.tap_id == h.id and now - self.tap_t < time.s(FAST_TAP_S) then
            self.tap_n = self.tap_n + 1
        else
            self.tap_id, self.tap_n = h.id, 1
        end
        self.tap_t = now
        self:inputStep(h.id, self.tap_n >= 6 and 10 or (self.tap_n >= 3 and 5 or 1))
        return true
    end
    h.tap(x)
    self:inputRefresh()
    return true
end

function Kit.Input:onHold(_, ges)
    local x, y = ges.pos.x, ges.pos.y
    local h = self:inputFind(x, y, "step") or self:inputFind(x, y, "hold")
    if not h then return true end
    if not h.step then
        h.hold(x)
        self:inputRefresh()
        return true
    end
    local id, interval = h.id, REPEAT_FIRST_S
    self.input_repeat_id = id
    self.input_repeat = function()
        self:inputStep(id, 1)
        interval = math.max(REPEAT_MIN_S, interval * REPEAT_SPEEDUP)
        UIManager:scheduleIn(interval, self.input_repeat)
    end
    self.input_repeat()
    return true
end

Kit.BLACK, Kit.WHITE = BLACK, WHITE
return Kit
