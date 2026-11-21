--[[--
Books: shared widget base for the browser and the detail page. Layout runs in mock units: the mocks are 300 units
wide, so one unit is screen width / 300 px and the Kobo (1404) and Kindle (600) share one layout.
Tappable regions are FrameContainers registered in self.hits; their dimen is filled in when painted.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end
local Store = mod("store")

local BLACK, WHITE, GREY = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_DARK_GRAY
local SERIF, SERIF_BOLD = "NotoSerif-Regular.ttf", "NotoSerif-Bold.ttf"
local SANS, SANS_BOLD = "NotoSans-Regular.ttf", "NotoSans-Bold.ttf"
local STRETCH_LIMIT_PERCENT = 12
local EDGE_LINE = 1.3 -- TextBoxWidget's default line height: (1 + 0.3) em

local Base = InputContainer:extend{
    covers_fullscreen = true,
}

Base.BLACK, Base.WHITE, Base.GREY = BLACK, WHITE, GREY

function Base:setup()
    self.width = Screen:getWidth()
    self.height = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.u = self.width / 300
    self.font_scale = Screen:scaleBySize(1000) / 1000
    self.line_w = math.max(1, math.floor(self.u * 0.5))
    self.hits = {}
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
end

function Base:px(units)
    return math.floor(units * self.u + 0.5)
end

function Base:face(units, font)
    return Font:getFace(font or SANS, units * self.u / self.font_scale)
end

function Base:icon(name, units, on)
    local size = self:px(units)
    return IconWidget:new{
        file = DIR .. "icons/books." .. name .. (on and ".on" or "") .. ".svg",
        width = size,
        height = size,
        alpha = true,
    }
end

--- One line of text, cut with an ellipsis at `width`. style: "serif", "serif_bold", "bold", or plain sans.
function Base:text(str, units, style, width, color)
    local font = style == "serif" and SERIF or style == "serif_bold" and SERIF_BOLD or style == "bold" and SANS_BOLD or SANS
    return TextWidget:new{ text = str, face = self:face(units, font), max_width = width, fgcolor = color or BLACK }
end

--- Wrapped text in a box exactly `lines` lines tall, ellipsis on overflow, so grid rows stay aligned.
function Base:box(str, units, style, width, lines, align, color)
    local font = style == "serif" and SERIF or style == "serif_bold" and SERIF_BOLD or style == "bold" and SANS_BOLD or SANS
    local face = self:face(units, font)
    return TextBoxWidget:new{
        text = str,
        face = face,
        width = width,
        height = math.floor(face.size * EDGE_LINE + 0.5) * lines,
        height_adjust = true,
        height_overflow_show_ellipsis = true,
        alignment = align or "left",
        fgcolor = color or BLACK,
    }
end

function Base:lineHeight(units, font)
    return math.floor(self:face(units, font).size * EDGE_LINE + 0.5)
end

function Base:tappable(widget, callback, opts)
    opts = opts or {}
    local frame = FrameContainer:new{
        padding = 0,
        padding_left = opts.pad_x, padding_right = opts.pad_x,
        padding_top = opts.pad_y, padding_bottom = opts.pad_y,
        bordersize = opts.bordersize or 0,
        radius = opts.radius,
        background = opts.background,
        color = BLACK,
        widget,
    }
    table.insert(self.hits, { frame = frame, callback = callback })
    return frame
end

function Base:hline(color)
    return LineWidget:new{ background = color or BLACK, dimen = Geom:new{ w = self.width, h = self.line_w } }
end

--- A framed cover of exactly w x h (border included): the cached JPEG, or the title on a blank page while it loads.
function Base:cover(book, w, h)
    local b = self.line_w
    local inner_w, inner_h = w - 2 * b, h - 2 * b
    local path = Store.cover(book.id)
    local content
    if path then
        content = CenterContainer:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            ImageWidget:new{
                file = path, width = inner_w, height = inner_h,
                stretch_limit_percentage = STRETCH_LIMIT_PERCENT,
                file_do_cache = false,
            },
        }
    else
        local pad = self:px(3)
        content = CenterContainer:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            self:box(book.title, 8, "serif", inner_w - 2 * pad, 5, "center", GREY),
        }
    end
    return FrameContainer:new{ padding = 0, bordersize = b, color = path and BLACK or GREY, background = WHITE, content }
end

function Base:onTap(_, ges)
    for _, hit in ipairs(self.hits) do
        local d = hit.frame.dimen
        if d and d.x and ges.pos:intersectWith(d) then
            hit.callback(ges, hit.frame)
            return true
        end
    end
    return true
end

return Base
