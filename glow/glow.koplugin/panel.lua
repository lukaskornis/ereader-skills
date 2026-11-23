-- Glow panel: scenes, brightness, colour and switches; a second page edits the colour stops.
-- Laid out on the paper kit's grid; widths follow the screen (kit.W units), taps repaint with the fast waveform.
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local Screen = Device.screen

local Panel = InputContainer:extend{
    name = "glow_panel",
    covers_fullscreen = true,
    api = nil,
    kit = nil,
}

local SCENES = { { "dark", "moon", "Dark" }, { "lamp", "lamp", "Lamp" }, { "sun", "sun", "Sun" } }
local STRINGS = { { "r", "R" }, { "g", "G" }, { "w", "W" } }
local G = 12
local STEP = 24
local VALUE_W = 40
-- Presses closer together than this count as a run; from the third press on a run steps by 5.
local RUN_S = 0.7

function Panel:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
    }
    self.page = "main"
    self.vis = self.api.readVis()
    self.api.watch(function() if not self.closed then UIManager:setDirty(self, "fast") end end)
    self.tile_w = (self.kit.W - 4 * G) / 3
end

function Panel:target(r, tap, hold)
    table.insert(self.hits, { r = r, tap = tap, hold = hold })
end

function Panel:stepSize(id)
    local now = time.now()
    if self.run_id == id and now - self.run_t < time.s(RUN_S) then
        self.run_n = self.run_n + 1
    else
        self.run_id, self.run_n = id, 1
    end
    self.run_t = now
    return self.run_n >= 3 and 5 or 1
end

function Panel:tileX(i) return G + (i - 1) * (self.tile_w + G) end

-- Log position of the room reading between the scene anchors, over the tile centres.
function Panel:roomX(scenes)
    if not self.vis then return nil end
    local xs = {}
    for i = 1, 3 do xs[i] = self:tileX(i) + self.tile_w / 2 end
    local v = math.log(math.max(self.vis, 1))
    local a = { math.log(scenes.dark.vis), math.log(scenes.lamp.vis), math.log(scenes.sun.vis) }
    if v <= a[1] then return xs[1] end
    if v >= a[3] then return xs[3] end
    local i = v <= a[2] and 1 or 2
    return xs[i] + (xs[i + 1] - xs[i]) * (v - a[i]) / (a[i + 1] - a[i])
end

-- [−] bar value [+]; the buttons are the bar's height.
function Panel:stepRow(bb, id, x, y, value, max, on_set, paint_bar)
    local k = self.kit
    local bar_x = x + STEP + G
    local bar_w = k.W - G - STEP - G - VALUE_W - bar_x
    local minus = k:stepButton(bb, k:px(x), k:px(y), -1)
    local plus = k:stepButton(bb, k:px(k.W - G - STEP), k:px(y), 1)
    if paint_bar then paint_bar(bar_x, bar_w) else k:bar(bb, k:px(bar_x), k:px(y), k:px(bar_w), value / max, 10) end
    if not paint_bar then k:text(bb, tostring(value), "subtitle", k:px(k.W - G - STEP - G), k:px(y + 20), "end") end
    local function set(v) on_set(math.max(0, math.min(max, v))) end
    self:target(minus, function() set(value - self:stepSize(id .. "-")) end)
    self:target(plus, function() set(value + self:stepSize(id .. "+")) end)
    local bar = { x = k:px(bar_x), y = k:px(y - 4), w = k:px(bar_w), h = k:px(STEP + 8) }
    self:target(bar, function(px) set(math.floor((px - bar.x) / bar.w * max + 0.5)) end)
end

function Panel:paintMain(bb)
    local k, api = self.kit, self.api
    local s = api.state()
    local W, line = k.W, k.line
    -- Room meter over the tile centres.
    local x1, x3 = k:px(self:tileX(1) + self.tile_w / 2), k:px(self:tileX(3) + self.tile_w / 2)
    bb:paintRect(x1, k:px(74), x3 - x1, line, k.BLACK)
    for i = 1, 3 do
        bb:paintRect(k:px(self:tileX(i) + self.tile_w / 2) - math.floor(line / 2), k:px(68), line, k:px(12), k.BLACK)
    end
    local rx = self:roomX(s.scenes)
    if rx then
        local cx, top, half = k:px(rx), k:px(58), k:px(6)
        for row = 0, half do bb:paintRect(cx - (half - row), top + row, 2 * (half - row) + 1, 1, k.BLACK) end
    end
    -- Scene tiles: tap says "this room is it", hold stores the current light in it.
    local tile_y, tile_h = 90, 96
    for i, sc in ipairs(SCENES) do
        local id, icon, label = sc[1], sc[2], sc[3]
        local preset = s.scenes[id]
        local x, tw = self:tileX(i), self.tile_w
        local r = k:raised(bb, k:px(x), k:px(tile_y), k:px(tw), k:px(tile_h))
        k:icon(bb, icon, k:px(x + tw / 2 - 13), k:px(tile_y + 8), k:px(26))
        k:text(bb, label, "subtitle", k:px(x + tw / 2), k:px(tile_y + 52), "middle")
        k:text(bb, preset.b > 0 and tostring(math.floor(preset.b + 0.5)) or "off", "normal",
            k:px(x + tw / 2), k:px(tile_y + 72), "middle")
        local band_y = k:px(tile_y + 80)
        k:pattern(bb, k:px(x), band_y, k:px(tw), k:px(tile_y + tile_h) - band_y,
            preset.b > 0 and k.PATTERNS[api.nearestStop(preset.t)] or "blank")
        bb:paintBorder(k:px(x), k:px(tile_y), k:px(tw), k:px(tile_h), line, k.BLACK)
        bb:paintRect(k:px(x), band_y, k:px(tw), line, k.BLACK)
        -- Icons carry alpha, so the active tile is painted black on white and then inverted.
        if s.nearest == id then
            bb:invertRect(k:px(x) + line, k:px(tile_y) + line, k:px(tw) - 2 * line, band_y - k:px(tile_y) - line)
        end
        self:target(r, function() api.teach(id); self.vis = api.readVis() end, function() api.storeScene(id) end)
    end
    -- Brightness 0..100 (KOReader's own scale) and colour position.
    local y = tile_y + tile_h + 4 + 2 * G
    self:stepRow(bb, "b", G, y, s.b, 100, api.setBrightness)
    y = y + STEP + 4 + 2 * G
    self:stepRow(bb, "w", G, y, s.w, 100, api.setWarmth, function(bx, bw)
        local n = #s.stops
        local px0, pw, py, ph = k:px(bx), k:px(bw), k:px(y), k:px(STEP)
        for i = 1, n do
            local a = i == 1 and 0 or (i - 1.5) / (n - 1)
            local b = i == n and 1 or (i - 0.5) / (n - 1)
            local p1, p2 = px0 + math.floor(pw * a), px0 + math.floor(pw * b)
            k:pattern(bb, p1, py, p2 - p1, ph, k.PATTERNS[i] or "solid")
        end
        bb:paintBorder(px0, py, pw, ph, line, k.BLACK)
        local mw = k:px(8)
        local mx = px0 + math.floor((pw - mw) * s.w / 100)
        bb:paintRect(mx - line, py - k:px(4), mw + 2 * line, ph + k:px(8), k.WHITE)
        bb:paintRect(mx, py - k:px(4) + line, mw, ph + k:px(8) - 2 * line, k.BLACK)
        for i, name in ipairs(s.stop_names) do
            local f = (i - 1) / (n - 1)
            local anchor = i == 1 and "start" or (i == n and "end" or "middle")
            k:text(bb, name:sub(1, 1), "small", px0 + math.floor(pw * f), py + ph + k:px(18), anchor)
        end
    end)
    -- Switches.
    y = y + STEP + 18 + 2 * G
    k:text(bb, "Follow the room", "normal", k:px(G), k:px(y + 19))
    self:target(k:toggle(bb, k:px(W - G - 52), k:px(y), s.auto), function() api.setAuto(not s.auto) end)
    y = y + 26 + G
    k:text(bb, "Redder when dim", "normal", k:px(G), k:px(y + 19))
    self:target(k:toggle(bb, k:px(W - G - 52), k:px(y), s.redder), function() api.setRedder(not s.redder) end)
    -- Colours page.
    y = y + 26 + 2 * G
    local r = k:raised(bb, k:px(G), k:px(y), k:px(W - 2 * G), k:px(40))
    k:icon(bb, "adjustments", k:px(G + 12), k:px(y + 10), k:px(20))
    k:text(bb, "Colours", "normal", k:px(G + 44), k:px(y + 26))
    k:icon(bb, "chevron-right", k:px(W - G - 32), k:px(y + 10), k:px(20))
    self:target(r, function()
        self.stop = api.nearestStop(s.w / 100)
        api.previewStop(self.stop)
        self.page = "colours"
    end)
end

function Panel:paintColours(bb)
    local k, api = self.kit, self.api
    local s = api.state()
    local items = {}
    for i = 1, #s.stops do items[i] = { label = s.stop_names[i], pattern = k.PATTERNS[i] or "solid" } end
    local rects = k:segments(bb, k:px(G), k:px(58), k:px(k.W - 2 * G), k:px(52), k:px(18), items, self.stop)
    for i, r in ipairs(rects) do
        self:target(r, function() self.stop = i; api.previewStop(i) end)
    end
    -- The strings in their native 0..255.
    local stop = s.stops[self.stop]
    local y = 58 + 52 + 2 * G
    for _, str in ipairs(STRINGS) do
        local key, letter = str[1], str[2]
        k:text(bb, letter, "subtitle", k:px(G), k:px(y + 20))
        local v = math.floor(stop[key] * 255 + 0.5)
        self:stepRow(bb, key, G + 24, y, v, 255, function(nv) api.setStop(self.stop, key, nv / 255) end)
        y = y + STEP + 4 + 2 * G
    end
    local r = k:raised(bb, k:px(G), k:px(y), k:px(140), k:px(40))
    k:icon(bb, "restore", k:px(G + 12), k:px(y + 10), k:px(20))
    k:text(bb, "Reset", "normal", k:px(G + 44), k:px(y + 26))
    self:target(r, function() api.resetStops(); api.previewStop(self.stop) end)
end

function Panel:paintTo(bb, x, y)
    self.hits = {}
    local k = self.kit
    bb:paintRect(0, 0, self.dimen.w, self.dimen.h, k.WHITE)
    local back = k:topBar(bb, self.page == "main" and "Glow" or "Colours")
    self:target(back, function() self:back() end)
    if self.page == "main" then self:paintMain(bb) else self:paintColours(bb) end
end

function Panel:back()
    if self.page == "colours" then
        self.api.endPreview()
        self.page = "main"
        return
    end
    self.closed = true
    UIManager:close(self, "ui")
end

function Panel:find(ges, kind)
    local x, y = ges.pos.x, ges.pos.y
    for i = #self.hits, 1, -1 do
        local h = self.hits[i]
        if h[kind] and self.kit.hit(h.r, x, y) then return h, x end
    end
end

function Panel:onTap(_, ges)
    local h, x = self:find(ges, "tap")
    if not h then return true end
    h.tap(x)
    if not self.closed then UIManager:setDirty(self, "fast") end
    return true
end

function Panel:onHold(_, ges)
    local h, x = self:find(ges, "hold")
    if not h then return true end
    h.hold(x)
    UIManager:setDirty(self, "fast")
    return true
end

function Panel:onShow()
    UIManager:setDirty(self, "ui")
end

function Panel:onCloseWidget()
    self.api.watch(nil)
    self.api.endPreview()
end

return Panel
