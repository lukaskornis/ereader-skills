-- Kindle (167 dpi): crisper UI. Menus and dialogs refresh with full-quality GC16 instead of GC16_FAST, and SVG icons
-- get their antialiased edges snapped: NanoSVG lands straight strokes between pixels, which leaves a grey fringe the
-- low-dpi panel shows as blur. A steep alpha ramp keeps a little smoothing on curves.
local Device = require("device")
if not Device:isKindle() then return end

local ffi = require("ffi")
local RenderImage = require("ui/renderimage")

local screen = Device.screen
screen.waveform_ui = screen.waveform_full -- GC16
screen.waveform_flashui = screen.waveform_ui

local LOW, HIGH = 80, 176
local ramp = ffi.new("uint8_t[256]")
for a = 0, 255 do
    ramp[a] = math.max(0, math.min(255, math.floor((a - LOW) * 255 / (HIGH - LOW) + 0.5)))
end

local function snapAlpha(bb)
    local data = ffi.cast("uint8_t*", bb.data)
    local stride = tonumber(bb.stride)
    for y = 0, bb:getHeight() - 1 do
        local row = data + y * stride
        for x = 3, bb:getWidth() * 4 - 1, 4 do
            row[x] = ramp[row[x]]
        end
    end
end

local renderSVG = RenderImage.renderSVGImageFile
RenderImage.renderSVGImageFile = function(self, ...)
    local bb, straight_alpha = renderSVG(self, ...)
    if bb and straight_alpha then snapAlpha(bb) end
    return bb, straight_alpha
end
