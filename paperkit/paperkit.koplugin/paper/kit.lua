-- Paper kit: the house-style components, painted straight into a blitbuffer on a fixed grid.
-- Sizes are in units sized by physical density: 351 units span the Kindle's 600 px at 167 dpi, so a part
-- is the same size in millimetres on every reader and a bigger screen fits more units (W x H).
-- Every component paints into a rect and returns it, so a screen keeps the rects as its tap targets.
-- Shared by every app through paperkit (paperkit.md); screens build on paper/page.lua.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local NetworkMgr = require("ui/network/manager")
local Clock = require("paper.clock")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local Screen = Device.screen
local datetime = require("datetime")
local lfs = require("libs/libkoreader-lfs")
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

local ICONS = debug.getinfo(1, "S").source:match("^@(.*/)") .. "icons"

-- icon_dir: an app's own icons; names missing there come from the shared set.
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

-- role: one of SIZES, or a size in pixels for content that scales with its own layout (board letters).
function Kit:face(role)
    local f = self.faces[role]
    if not f then
        local px = type(role) == "number" and role or self:px(Kit.SIZES[role])
        f = Font:getFace("NotoSerif-Bold.ttf", px / self.font_scale)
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

-- The longest start of str that fits w, with an ellipsis when cut.
function Kit:fit(str, role, w)
    if self:textWidth(str, role) <= w then return str end
    local chars = {}
    for ch in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = ch end
    local lo, hi = 0, #chars
    while lo < hi do
        local mid = math.ceil((lo + hi) / 2)
        if self:textWidth(table.concat(chars, "", 1, mid) .. "…", role) <= w then lo = mid else hi = mid - 1 end
    end
    return (table.concat(chars, "", 1, lo):gsub("%s+$", "")) .. "…"
end

function Kit:lineHeight(role)
    return math.floor(self:face(role).size * 1.3 + 0.5)
end

-- Words wrapped into at most `lines` lines of width w, the last one cut with an ellipsis. The first baseline is
-- `baseline`; returns the number of lines painted.
function Kit:wrap(bb, str, role, x, baseline, w, lines, anchor, color)
    local words, n, line = {}, 0, nil
    for word in str:gmatch("%S+") do words[#words + 1] = word end
    local lh = self:lineHeight(role)
    local i = 1
    while i <= #words and n < lines do
        line = words[i]
        i = i + 1
        while i <= #words and self:textWidth(line .. " " .. words[i], role) <= w do
            line = line .. " " .. words[i]
            i = i + 1
        end
        n = n + 1
        if n == lines and i <= #words then line = self:fit(line .. " " .. table.concat(words, " ", i), role, w) end
        local lx = anchor == "middle" and x + math.floor(w / 2) or x
        self:text(bb, self:fit(line, role, w), role, lx, baseline + (n - 1) * lh, anchor, color)
    end
    return n
end

-- A picture file fitted inside w x h, centred. Scaled copies are kept (a small cache), so repaints are cheap.
-- hasImage tells whether it is decoded yet, so a page can paint frames first and decode afterwards (picture grids).
local IMAGE_CACHE = 48
function Kit:hasImage(file, w, h)
    return self.images ~= nil and self.images[file .. "|" .. w .. "x" .. h] ~= nil
end

function Kit:loadImage(file, w, h)
    self.images = self.images or { n = 0 }
    local key = file .. "|" .. w .. "x" .. h
    local img = self.images[key]
    if img then return img end
    if self.images.n >= IMAGE_CACHE then
        for k, v in pairs(self.images) do if k ~= "n" then v:free() end end
        self.images = { n = 0 }
    end
    img = ImageWidget:new{ file = file, width = w, height = h, scale_factor = 0, file_do_cache = false }
    img:getSize()
    self.images[key] = img
    self.images.n = self.images.n + 1
    return img
end

function Kit:image(bb, file, x, y, w, h)
    local img = self:loadImage(file, w, h)
    local size = img:getSize()
    img:paintTo(bb, x + math.floor((w - size.w) / 2), y + math.floor((h - size.h) / 2))
    return size
end

-- A pager: the label ("2 / 5") centred in x..x+w with chevron icon buttons either side, dotted at an end so it says
-- where it can't go. Returns the previous and next rects (nil at the ends) and the left edge of the left chevron.
function Kit:pager(bb, x, y, w, h, label, first, last)
    local G, s, bs = self:px(Kit.G), self:px(20), self:px(Kit.TOUCH)
    local base = y + math.floor(h / 2 + self:px(Kit.SIZES.normal * 0.35))
    local lw = self:text(bb, label, "normal", x + math.floor(w / 2), base, "middle")
    local lx = x + math.floor((w - lw) / 2) - G - s
    local rx = x + math.floor((w + lw) / 2) + G
    local sy = y + math.floor((h - bs) / 2)
    local prev = self:iconButton(bb, lx + s - bs, sy, bs, bs, "chevron-left", false, first)
    local nxt = self:iconButton(bb, rx, sy, bs, bs, "chevron-right", false, last)
    return not first and prev or nil, not last and nxt or nil, lx
end

function Kit:freeImages()
    for k, v in pairs(self.images or {}) do if k ~= "n" then v:free() end end
    self.images = nil
end

function Kit:iconFile(name)
    local file = self.icon_dir and self.icon_dir .. "/" .. name .. ".svg"
    if file and lfs.attributes(file, "mode") then return file end
    return ICONS .. "/" .. name .. ".svg"
end

function Kit:icon(bb, name, x, y, size, invert)
    local key = name .. size .. (invert and "i" or "")
    local w = self.icons[key]
    if not w then
        w = IconWidget:new{ file = self:iconFile(name), width = size, height = size,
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

-- A dotted frame at line weight: a disabled button's outline.
function Kit:dotted(bb, x, y, w, h)
    bb:paintRect(x, y, w, h, WHITE)
    local l = self.line
    for px = x, x + w - l, 2 * l do
        bb:paintRect(px, y, l, l, BLACK)
        bb:paintRect(px, y + h - l, l, l, BLACK)
    end
    for py = y, y + h - l, 2 * l do
        bb:paintRect(x, py, l, l, BLACK)
        bb:paintRect(x + w - l, py, l, l, BLACK)
    end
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

-- The shared top bar: back chevron and title, then the screen's action icons, time, Wi-Fi and battery level.
-- actions: list of icon names, drawn right to left before the clock. opts.back = false drops the chevron (a home
-- screen); opts.icon puts an icon before the title (a themed app's own mark); opts.menu puts an icon at the very right
-- for a foldout menu (settings), returned as rects.menu. The clock hides while the device time can't be trusted (paper/clock.lua). Returns the tap rects
-- { back, clock, wifi, battery, menu, actions = { [i] = rect } }; each covers at least the touch size.
function Kit:topBar(bb, title, actions, opts)
    -- One gap between every item, a smaller one between an icon and its own number.
    local G, ic, gap, pair = self:px(Kit.G), self:px(20), self:px(14), self:px(4)
    local h = self:px(Kit.TOPBAR)
    bb:paintRect(0, 0, self.w, h, WHITE)
    local base = self:px(31)
    local iy = base - ic + self:px(3)
    -- The battery body ends 17/24 down its box, so that line sits on the number's baseline.
    local by = base - math.floor(ic * 17 / 24 + 0.5)
    local back = not (opts and opts.back == false)
    local title_x = back and G + ic + self:px(8) or G
    if back then self:icon(bb, "chevron-left", G, iy, ic) end
    local title_w = 0
    if opts and opts.icon then
        self:icon(bb, opts.icon, title_x, iy, ic)
        title_w = ic + self:px(4)
    end
    local pd = Device:getPowerDevice()
    local capacity = pd:getCapacity()
    local right = self.w - G
    local menu
    if opts and opts.menu then
        right = right - ic
        self:icon(bb, opts.menu, right, iy, ic)
        menu = { x = right - math.floor(gap / 2), y = 0, w = self.w - right + math.floor(gap / 2), h = h }
        right = right - gap
    end
    local x = right - self:text(bb, tostring(capacity), "normal", right, base, "end")
    x = x - pair - ic
    self:icon(bb, batteryIcon(capacity, pd:isCharging()), x, by, ic)
    local rects = { battery = { x = x - self:px(2), y = 0, w = right - x + self:px(2), h = h }, menu = menu, actions = {} }
    x = x - gap - ic
    self:icon(bb, NetworkMgr:isWifiOn() and "wifi" or "wifi-off", x, iy, ic)
    rects.wifi = { x = x - math.floor(gap / 2), y = 0, w = ic + gap, h = h }
    if Clock.trusted() then
        local clock = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
        local cw = self:text(bb, clock, "normal", x - gap, base, "end")
        rects.clock = { x = x - gap - cw - math.floor(gap / 2), y = 0, w = cw + gap, h = h }
        x = x - gap - cw
    end
    for i, name in ipairs(actions or {}) do
        x = x - gap - ic
        self:icon(bb, name, x, iy, ic)
        rects.actions[i] = { x = x - math.floor(gap / 2), y = 0, w = ic + gap, h = h }
    end
    -- The title takes the room left of the right-hand items; a long one drops to the subtitle size before it is
    -- cut with an ellipsis.
    local room = x - self:px(Kit.G) - title_x - title_w
    local role = self:textWidth(title, "title") <= room and "title" or "subtitle"
    title_w = title_w + self:text(bb, self:fit(title, role, room), role, title_x + title_w, base)
    bb:paintRect(0, h - self.line, self.w, self.line, BLACK)
    rects.back = back and { x = 0, y = 0, w = title_x + title_w, h = h } or nil
    return rects
end

-- Icons carry alpha, so a chosen button is painted black on white and then inverted inside its border.
local function invertInside(self, bb, x, y, w, h)
    bb:invertRect(x + self.line, y + self.line, w - 2 * self.line, h - 2 * self.line)
end

-- An icon button: a small flat square (no shadow) centred in the space x, y, w, h, side the space's shorter edge.
-- on = chosen (inverted); disabled = dotted frame. Returns the square.
function Kit:iconButton(bb, x, y, w, h, icon, on, disabled)
    local side = math.min(w, h)
    local sx, sy = x + math.floor((w - side) / 2), y + math.floor((h - side) / 2)
    if disabled then self:dotted(bb, sx, sy, side, side) else self:box(bb, sx, sy, side, side) end
    local s = side >= self:px(Kit.BUTTON) and self:px(24) or self:px(20)
    self:icon(bb, icon, sx + math.floor((side - s) / 2), sy + math.floor((side - s) / 2), s)
    if on then invertInside(self, bb, sx, sy, side, side) end
    return { x = sx, y = sy, w = side, h = side }
end

-- An accent (secondary) button: a flat frame, no shadow, sized to its label (and optional icon before it) with G
-- either side, centred in the space x, y, w, h. opts: icon, sub (a small second line under the label, like the
-- primary's), on (inverted), disabled (dotted frame), square (side h, for a − or +). Returns the frame.
function Kit:accent(bb, x, y, w, h, label, opts)
    opts = opts or {}
    local G, s = self:px(Kit.G), self:px(20)
    local iw = opts.icon and s + (label ~= "" and self:px(6) or 0) or 0
    local lw = iw + (label ~= "" and self:textWidth(label, "subtitle") or 0)
    local cw = opts.sub and math.max(lw, self:textWidth(opts.sub, "small")) or lw
    local bw = opts.square and math.min(w, h) or math.min(w, math.max(self:px(Kit.TOUCH), cw + 2 * G))
    local bx = x + math.floor((w - bw) / 2)
    if label ~= "" and lw + 2 * G > bw then label = self:fit(label, "subtitle", bw - 2 * G - iw); lw = bw - 2 * G end
    if opts.disabled then self:dotted(bb, bx, y, bw, h) else self:box(bb, bx, y, bw, h) end
    local cx = bx + math.floor((bw - lw) / 2)
    local base = y + math.floor(h / 2 + self:px(Kit.SIZES.subtitle * 0.35))
    if opts.sub then
        local top = y + math.floor((h - self:px(Kit.SIZES.subtitle) - self:px(4) - self:px(Kit.SIZES.small)) / 2)
        base = top + self:px(Kit.SIZES.subtitle * 0.8)
        local sub = self:fit(opts.sub, "small", bw - 2 * G)
        self:text(bb, sub, "small", bx + math.floor(bw / 2), top + self:px(Kit.SIZES.subtitle + 4 + Kit.SIZES.small * 0.8), "middle")
    end
    local iy = opts.sub and base - s + self:px(3) or y + math.floor((h - s) / 2)
    if opts.icon then self:icon(bb, opts.icon, cx, iy, s) end
    if label ~= "" then self:text(bb, label, "subtitle", cx + iw, base) end
    if opts.on then invertInside(self, bb, bx, y, bw, h) end
    return { x = bx, y = y, w = bw, h = h }
end

-- A raised app tile: big icon over a subtitle label.
function Kit:tile(bb, x, y, w, h, icon, label)
    local r = self:raised(bb, x, y, w, h)
    local s = self:px(32)
    local mid = x + math.floor(w / 2)
    self:icon(bb, icon, mid - math.floor(s / 2), y + self:px(Kit.G), s)
    self:text(bb, label, "subtitle", mid, y + h - self:px(Kit.G), "middle")
    return r
end

-- The primary button, one per screen: raised, label (subtitle) centred, or over a small second line; on = chosen
-- (inverted); disabled = a dotted frame with no shadow (the rect keeps the shadow's room, so nothing moves).
function Kit:button(bb, x, y, w, h, label, sub, on, disabled)
    local r
    if disabled then
        self:dotted(bb, x, y, w, h)
        bb:paintRect(x, y + h, w, self:px(Kit.SHADOW), WHITE)
        r = { x = x, y = y, w = w, h = h + self:px(Kit.SHADOW) }
    else
        r = self:raised(bb, x, y, w, h)
    end
    local mid = x + math.floor(w / 2)
    if sub then
        local gap = self:px(4)
        local top = y + math.floor((h - self:px(Kit.SIZES.subtitle) - gap - self:px(Kit.SIZES.small)) / 2)
        self:text(bb, label, "subtitle", mid, top + self:px(Kit.SIZES.subtitle * 0.8), "middle")
        self:text(bb, sub, "small", mid, top + self:px(Kit.SIZES.subtitle) + gap + self:px(Kit.SIZES.small * 0.8), "middle")
    else
        self:text(bb, label, "subtitle", mid, y + math.floor(h / 2 + self:px(Kit.SIZES.subtitle * 0.35)), "middle")
    end
    if on then invertInside(self, bb, x, y, w, h) end
    return r
end

-- A multi-option switch for every choice whose states exclude each other: one raised frame split into segments, the
-- chosen one inverted. Items are icon names, or { label = text } for words. cols wraps them into a grid of rows of
-- height h, still one frame (many options); the rows share the items evenly (10 in 3 columns: 3, 3, 2, 2), so no
-- option is left alone on a full-width row. Returns the segment rects.
function Kit:switch(bb, x, y, w, h, items, chosen, cols)
    cols = cols or #items
    local nrows = math.ceil(#items / cols)
    self:raised(bb, x, y, w, h * nrows)
    local s, rects = self:px(24), {}
    local per, extra = math.floor(#items / nrows), #items % nrows
    local function rowCount(row) return per + (row < extra and 1 or 0) end
    local function rowStart(row) return row * per + math.min(row, extra) end
    local place = {}
    for row = 0, nrows - 1 do
        for col = 0, rowCount(row) - 1 do place[rowStart(row) + col + 1] = { row, col } end
    end
    for i, item in ipairs(items) do
        local row, col = place[i][1], place[i][2]
        local n = rowCount(row)
        local sx = x + math.floor(w * col / n)
        local ex = x + math.floor(w * (col + 1) / n)
        local sy = y + row * h
        if col > 0 then bb:paintRect(sx, sy, self.line, h, BLACK) end
        if row > 0 and col == 0 then bb:paintRect(x, sy, w, self.line, BLACK) end
        if type(item) == "table" then
            local label = self:fit(item.label, "subtitle", ex - sx - 2 * self:px(4))
            self:text(bb, label, "subtitle", math.floor((sx + ex) / 2), sy + math.floor(h / 2 + self:px(Kit.SIZES.subtitle * 0.35)), "middle")
        else
            self:icon(bb, item, math.floor((sx + ex - s) / 2), sy + math.floor((h - s) / 2), s)
        end
        rects[i] = { x = sx, y = sy, w = ex - sx, h = h }
    end
    local r = rects[chosen]
    if r then
        local row, col = place[chosen][1], place[chosen][2]
        local last_col = col == rowCount(row) - 1
        local last_row = row == nrows - 1
        bb:invertRect(r.x + self.line, r.y + self.line, r.w - self.line - (last_col and self.line or 0),
            r.h - self.line - (last_row and self.line or 0))
    end
    return rects
end

-- A small flat square with a minus or plus, the height of a bar (an icon button).
function Kit:stepButton(bb, x, y, sign)
    local s = self:px(Kit.STEP)
    self:box(bb, x, y, s, s)
    local r = { x = x, y = y, w = s, h = s }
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

-- Input mixin for a full-screen InputContainer that keeps a `hits` list of { id, r, band, tap, hold, step, drag }.
-- step(n) moves a value by n: a tap steps once, rapid taps step bigger, a hold repeats faster and faster.
-- drag(x) sets a value from the finger: it starts on touch and follows the finger, even off the control, until it lifts.
-- Every repaint after an input refreshes only the pixels that changed (see inputRefresh); band (a rect, full
-- width) is the rows a moving control can change, which keeps its frames cheap.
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
-- A change over this share of the screen is a new page, not a control update.
local PAGE_AREA = 0.25
-- Changed pixels closer than this merge into one refresh; each ioctl costs more than a few extra pixels.
local GAP = 16
-- Anti-aliased text has grey pixels that A2 can't show; while a control moves they refresh properly this often.
local GREY_S = 0.4
-- How long each waveform keeps its pixels busy on the panel, with margin: the Aura One measured A2 119-190 ms,
-- UI 261 ms, flash 261 ms blocking. A refresh sent over pixels still updating leaves black or white trails.
local LIVE_MS = { a2 = 200, ui = 350, flash = 600 }
-- The first refresh after the panel idles also powers it up (A2 measured 326 ms).
local WAKE_MS, IDLE_MS = 150, 1000
-- Smear map: every refresh adds to the 32 px cells it covers (A2 leaves more residue than UI); a cell over
-- SMEAR_FLASH is flashed clean at the next rest point (lift, page switch), the rest stay unflashed.
local CELL = 32
local SMEAR = { a2 = 1, ui = 2, page = 10 }
local SMEAR_FLASH = 48

local function union(a, b)
    if not a then return b end
    local x, y = math.min(a.x, b.x), math.min(a.y, b.y)
    return { x = x, y = y, w = math.max(a.x + a.w, b.x + b.w) - x, h = math.max(a.y + a.h, b.y + b.h) - y }
end

-- Boxes of pixels that differ between the shadow and the screen, in 8-pixel words: rows split into runs at
-- gaps, then each run's words into boxes at gaps. Calls emit(x, y, w, h, grey) per box.
local function diffBoxes(shadow, base, stride, wpr, rows, cols, emit)
    local old64, new64 = ffi.cast("uint64_t *", shadow), ffi.cast("uint64_t *", base)
    local stride64 = stride / 8
    local row = 0
    while row < rows do
        -- Find the next run of changed rows.
        local y0, y1, gap = -1, -1, 0
        while row < rows do
            local o, n, changed = old64 + row * wpr, new64 + row * stride64, false
            for c = 0, wpr - 1 do
                if o[c] ~= n[c] then changed = true; break end
            end
            if changed then
                if y0 < 0 then y0 = row end
                y1, gap = row, 0
            elseif y0 >= 0 then
                gap = gap + 1
                if gap > GAP then break end
            end
            row = row + 1
        end
        if y0 < 0 then return end
        for c = 0, wpr - 1 do cols[c] = 0 end
        for r = y0, y1 do
            local o, n = old64 + r * wpr, new64 + r * stride64
            for c = 0, wpr - 1 do
                if o[c] ~= n[c] then cols[c] = 1 end
            end
        end
        local c = 0
        while c < wpr do
            if cols[c] == 1 then
                local x0, x1, cgap = c, c, 0
                c = c + 1
                while c < wpr and cgap <= GAP / 8 do
                    if cols[c] == 1 then x1, cgap = c, 0 else cgap = cgap + 1 end
                    c = c + 1
                end
                -- Grey: any byte in the new box that is neither black nor white.
                local grey = false
                local px = ffi.cast("uint8_t *", base)
                for r = y0, y1 do
                    local p = px + r * stride + 8 * x0
                    for i = 0, 8 * (x1 - x0 + 1) - 1 do
                        local v = p[i]
                        if v ~= 0 and v ~= 255 then grey = true; break end
                    end
                    if grey then break end
                end
                emit(8 * x0, y0, 8 * (x1 - x0 + 1), y1 - y0 + 1, grey)
            else
                c = c + 1
            end
        end
    end
end

-- Every repaint goes straight into the screen and refreshes only the pixels that changed, like Paint: the whole
-- screen is compared with how it was, 8 pixels at a time, so no rect can miss a changed pixel and unchanged ones
-- are never driven (no flicker). Black-and-white boxes refresh with A2, the fastest waveform. Grey boxes (text)
-- refresh with the UI waveform; while a control moves they get A2 at once and the UI waveform every GREY_S.
function Kit.Input:inputRefresh(h)
    if self.closed then return end
    local bb = Screen.bb
    if bb:getType() ~= BB8 or bb:getRotation() ~= 0 or bb.stride % 8 ~= 0 then
        UIManager:setDirty(self, "fast")
        return
    end
    -- A moving control only changes its own band of rows, which keeps a frame cheap; taps diff the whole screen.
    local stride, top, rows = bb.stride, 0, bb:getHeight()
    local band = h and h.band
    if band then top, rows = math.max(0, band.y), math.min(band.h, bb:getHeight() - math.max(0, band.y)) end
    local wpr = math.floor(bb:getWidth() / 8)
    if not self.input_shadow then
        self.input_shadow = ffi.new("uint8_t[?]", wpr * 8 * bb:getHeight())
        self.input_cols = ffi.new("uint8_t[?]", wpr)
    end
    local shadow, base = self.input_shadow, ffi.cast("uint8_t *", bb.data) + top * stride
    for r = 0, rows - 1 do ffi.copy(shadow + r * wpr * 8, base + r * stride, wpr * 8) end
    self:paintTo(bb, 0, 0)
    local moving = self:inputBusy()
    local boxes, all = {}, nil
    diffBoxes(shadow, base, stride, wpr, rows, self.input_cols, function(x, y, w, h, grey)
        local b = { x = x, y = y + top, w = w, h = h, grey = grey }
        table.insert(boxes, b)
        all = union(all, b)
    end)
    -- A page change redraws most of the screen: strip by strip it crawls down like a scan line and the UI
    -- waveform leaves ghosts, so it gets one flashing refresh over everything that changed instead.
    if not moving and all and all.w * all.h > PAGE_AREA * bb:getWidth() * bb:getHeight() then
        -- A page switch: one UI refresh of the changed area, no black flash, until old pages ghost through
        -- (a cell smeared past the threshold); then that switch flashes instead.
        self.input_wait = nil
        self:inputSmear(all, SMEAR.page)
        self:inputSend(all, self:inputSmeared() and "flash" or "ui")
        return
    end
    for _, b in ipairs(boxes) do
        if moving then self.input_moved = union(self.input_moved, b) end
        if not b.grey then
            self:inputSend(b, "a2")
        elseif moving then
            self:inputSend(b, "a2")
            self.input_grey = union(self.input_grey, b)
            if not self.input_grey_due then
                self.input_grey_due = function() self:inputGrey() end
                UIManager:scheduleIn(GREY_S, self.input_grey_due)
            end
        else
            self:inputSend(b, "ui")
        end
    end
end

-- A refresh over pixels still mid-update can leave them blank, so a box that overlaps a live refresh is not
-- sent; it joins input_wait and goes out the moment that refresh ends. The screen already holds the newest
-- pixels by then, so frames in between are skipped, never queued, and input is never blocked.
function Kit.Input:inputSend(b, kind)
    if self.closed then return end
    local now = time.to_ms(time.now())
    local live, free = self.input_live or {}, nil
    local idle = now - (self.input_live_end or 0) > IDLE_MS
    self.input_live = live
    for i = #live, 1, -1 do
        local l = live[i]
        if l.till <= now then
            table.remove(live, i)
        elseif b.x < l.x + l.w and l.x < b.x + b.w and b.y < l.y + l.h and l.y < b.y + b.h then
            free = math.max(free or 0, l.till)
        end
    end
    if free then
        local wait = self.input_wait or {}
        self.input_wait = wait
        -- Flashes stay separate so cleaning far-apart cells never flashes the space between them.
        if kind == "flash" then
            wait.flash = wait.flash or {}
            table.insert(wait.flash, b)
        else
            wait[kind] = union(wait[kind], b)
        end
        if not self.input_wait_due then
            self.input_wait_due = function() self:inputFlush() end
            UIManager:scheduleIn((free - now) / 1000, self.input_wait_due)
        end
        return
    end
    if kind == "a2" then
        Screen:refreshA2(b.x, b.y, b.w, b.h)
        self:inputSmear(b, SMEAR.a2)
    elseif kind == "ui" then
        Screen:refreshUI(b.x, b.y, b.w, b.h)
        self:inputSmear(b, SMEAR.ui)
    else
        Screen:refreshFlashUI(b.x, b.y, b.w, b.h)
        self:inputSmear(b, nil)
    end
    local till = now + LIVE_MS[kind] + (idle and WAKE_MS or 0)
    self.input_live_end = math.max(self.input_live_end or 0, till)
    table.insert(live, { x = b.x, y = b.y, w = b.w, h = b.h, till = till })
end

function Kit.Input:inputFlush()
    local wait = self.input_wait
    self.input_wait, self.input_wait_due = nil, nil
    if not wait then return end
    -- A waiting refresh of a cleaner waveform covers the same pixels properly, so dirtier ones inside it drop.
    if wait.ui then
        self:inputSend(wait.a2 and union(wait.ui, wait.a2) or wait.ui, "ui")
    elseif wait.a2 then
        self:inputSend(wait.a2, "a2")
    end
    for _, b in ipairs(wait.flash or {}) do self:inputSend(b, "flash") end
end

-- Adds weight to every cell b covers; nil resets them (flashed clean).
function Kit.Input:inputSmear(b, weight)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local cols = math.ceil(sw / CELL)
    if not self.input_smear then
        self.input_smear = ffi.new("uint16_t[?]", cols * math.ceil(sh / CELL))
    end
    local map = self.input_smear
    local c0, c1 = math.max(0, math.floor(b.x / CELL)), math.min(cols - 1, math.floor((b.x + b.w - 1) / CELL))
    local r0, r1 = math.max(0, math.floor(b.y / CELL)), math.min(math.ceil(sh / CELL) - 1, math.floor((b.y + b.h - 1) / CELL))
    for r = r0, r1 do
        for c = c0, c1 do
            local i = r * cols + c
            map[i] = weight and math.min(65535, map[i] + weight) or 0
        end
    end
end

function Kit.Input:inputSmeared()
    local map = self.input_smear
    if not map then return false end
    for i = 0, math.ceil(Screen:getWidth() / CELL) * math.ceil(Screen:getHeight() / CELL) - 1 do
        if map[i] >= SMEAR_FLASH then return true end
    end
    return false
end

-- Once any cell is smeared past SMEAR_FLASH, flashes every cell past half of it, so its neighbours don't each
-- flash on the following lifts. Cells merge as row runs downward into rects; rects close together flash as one.
function Kit.Input:inputClean()
    local map = self.input_smear
    if not map then return end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local cols, rows = math.ceil(sw / CELL), math.ceil(sh / CELL)
    if not self:inputSmeared() then return end
    local min = SMEAR_FLASH / 2
    local open, rects = {}, {}
    for r = 0, rows - 1 do
        local runs, c = {}, 0
        while c < cols do
            if map[r * cols + c] >= min then
                local c0 = c
                while c < cols and map[r * cols + c] >= min do c = c + 1 end
                local key = c0 .. ":" .. c
                local rect = open[key] or { x = c0 * CELL, y = r * CELL, w = (c - c0) * CELL, h = 0 }
                rect.h = rect.h + CELL
                runs[key] = rect
            else
                c = c + 1
            end
        end
        for key, rect in pairs(open) do
            if not runs[key] then table.insert(rects, rect) end
        end
        open = runs
    end
    for _, rect in pairs(open) do table.insert(rects, rect) end
    -- Each flash costs a blocking ~0.26 s, so rects whose union wastes under half its area become one.
    local merged = true
    while merged do
        merged = false
        for i = 1, #rects do
            for j = i + 1, #rects do
                local a, b = rects[i], rects[j]
                local u = union(a, b)
                if u.w * u.h <= 2 * (a.w * a.h + b.w * b.h) then
                    rects[i] = u
                    table.remove(rects, j)
                    merged = true
                    break
                end
            end
            if merged then break end
        end
    end
    for _, rect in ipairs(rects) do
        rect.w = math.min(rect.w, sw - rect.x)
        rect.h = math.min(rect.h, sh - rect.y)
        self:inputSend(rect, "flash")
    end
end

function Kit.Input:inputGrey()
    if self.input_grey_due then UIManager:unschedule(self.input_grey_due) end
    local r = self.input_grey
    self.input_grey, self.input_grey_due = nil, nil
    if r then self:inputSend(r, "ui") end
end

function Kit.Input:inputBusy() return self.input_drag ~= nil or self.input_repeat ~= nil end

function Kit.Input:inputStep(id, n)
    local h = self:inputById(id)
    if not h then return end
    h.step(n)
    self:inputRefresh(h)
end

-- At lift everything the movement drove with A2 gets one UI pass (A2 leaves trails), then smeared cells a flash.
function Kit.Input:inputStop()
    if self.input_repeat then UIManager:unschedule(self.input_repeat) end
    if self.input_flush then UIManager:unschedule(self.input_flush); self.input_flush() end
    self.input_repeat, self.input_repeat_id, self.input_drag = nil, nil, nil
    local moved = self.input_moved
    self.input_moved = nil
    if moved then self.input_grey = union(self.input_grey, moved) end
    self:inputGrey()
    if moved then self:inputClean() end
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
    h.tap(x, y)
    self:inputRefresh()
    return true
end

function Kit.Input:onHold(_, ges)
    local x, y = ges.pos.x, ges.pos.y
    local h = self:inputFind(x, y, "step") or self:inputFind(x, y, "hold")
    if not h then return true end
    if not h.step then
        h.hold(x, y)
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
