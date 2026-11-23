-- Glow panel: scenes, brightness, colour and switches; a second page edits the colour stops.
-- Laid out on the paper kit's grid (units of a 351-wide screen); taps repaint with the fast waveform.
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local Screen = Device.screen

local Panel = InputContainer:extend{
    name = "glow_panel",
    covers_fullscreen = true,
    api = nil,
    kit = nil,
}

local SCENES = { { "dark", "moon", "Dark" }, { "lamp", "lamp", "Lamp" }, { "sun", "sun", "Sun" } }
local STRINGS = { { "r", "R" }, { "g", "G" }, { "w", "W" } }
local TILE_W, TILE_H = 101, 88
local BAR_X, BAR_W = 62, 190

function Panel:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local range = GestureRange:new{ ges = "tap", range = self.dimen }
    self.ges_events = {
        Tap = { range },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
    }
    self.page = "main"
    self.vis = self.api.readVis()
    self.api.watch(function() if not self.closed then UIManager:setDirty(self, "fast") end end)
end

function Panel:rect(x, y, w, h)
    local k = self.kit
    return { x = k:px(x), y = k:px(y), w = k:px(w), h = k:px(h) }
end

function Panel:target(r, tap, hold)
    table.insert(self.hits, { r = r, tap = tap, hold = hold })
end

-- Tile centres on the room meter: log position of the reading between the scene anchors.
function Panel:roomX(scenes)
    local xs = { 12 + TILE_W / 2, 125 + TILE_W / 2, 238 + TILE_W / 2 }
    if not self.vis then return nil end
    local v = math.log(math.max(self.vis, 1))
    local anchors = { math.log(scenes.dark.vis), math.log(scenes.lamp.vis), math.log(scenes.sun.vis) }
    if v <= anchors[1] then return xs[1] end
    if v >= anchors[3] then return xs[3] end
    local i = v <= anchors[2] and 1 or 2
    return xs[i] + (xs[i + 1] - xs[i]) * (v - anchors[i]) / (anchors[i + 1] - anchors[i])
end

function Panel:stepper(bb, y, frac, ticks, value, on_step, on_bar)
    local k = self.kit
    local minus = k:raised(bb, k:px(12), k:px(y), k:px(40), k:px(40))
    bb:paintRect(k:px(24), k:px(y + 20) - math.floor(k.line / 2), k:px(16), k.line, k.BLACK)
    local plus = k:raised(bb, k:px(299), k:px(y), k:px(40), k:px(40))
    bb:paintRect(k:px(311), k:px(y + 20) - math.floor(k.line / 2), k:px(16), k.line, k.BLACK)
    bb:paintRect(k:px(319) - math.floor(k.line / 2), k:px(y + 12), k.line, k:px(16), k.BLACK)
    if frac then k:bar(bb, k:px(BAR_X), k:px(y + 8), k:px(BAR_W), frac, ticks) end
    if value then k:text(bb, value, "subtitle", k:px(293), k:px(y + 27), "end") end
    self:target(minus, function() on_step(-1) end)
    self:target(plus, function() on_step(1) end)
    local bar = self:rect(BAR_X, y, BAR_W, 40)
    self:target(bar, function(x) on_bar((x - bar.x) / bar.w) end)
end

function Panel:paintMain(bb)
    local k, api = self.kit, self.api
    local s = api.state()
    -- Room meter over the tile centres.
    local x1, x2 = k:px(12 + TILE_W / 2), k:px(238 + TILE_W / 2)
    bb:paintRect(x1, k:px(74), x2 - x1, k.line, k.BLACK)
    for i = 0, 2 do
        bb:paintRect(k:px(12 + i * 113 + TILE_W / 2) - math.floor(k.line / 2), k:px(68), k.line, k:px(12), k.BLACK)
    end
    local rx = self:roomX(s.scenes)
    if rx then
        local cx, top, half = k:px(rx), k:px(58), k:px(6)
        for row = 0, half do
            local hw = half - row
            bb:paintRect(cx - hw, top + row, 2 * hw + 1, 1, k.BLACK)
        end
    end
    -- Scene tiles: tap says "this room is it", hold stores the current light in it.
    for i, sc in ipairs(SCENES) do
        local id, icon, label = sc[1], sc[2], sc[3]
        local preset = s.scenes[id]
        local active = s.nearest == id
        local x, y = 12 + (i - 1) * 113, 90
        local fg = k.BLACK
        local r = k:raised(bb, k:px(x), k:px(y), k:px(TILE_W), k:px(TILE_H))
        k:icon(bb, icon, k:px(x + TILE_W / 2 - 13), k:px(y + 6), k:px(26))
        k:text(bb, label, "subtitle", k:px(x + TILE_W / 2), k:px(y + 48), "middle", fg)
        k:text(bb, preset.b > 0 and tostring(math.floor(preset.b + 0.5)) or "off", "normal",
            k:px(x + TILE_W / 2), k:px(y + 66), "middle", fg)
        local band_y = k:px(y + 72)
        k:pattern(bb, k:px(x), band_y, k:px(TILE_W), k:px(y + TILE_H) - band_y,
            preset.b > 0 and k.PATTERNS[api.nearestStop(preset.t)] or "blank")
        bb:paintBorder(k:px(x), k:px(y), k:px(TILE_W), k:px(TILE_H), k.line, k.BLACK)
        bb:paintRect(k:px(x), band_y, k:px(TILE_W), k.line, k.BLACK)
        -- Icons carry alpha, so the active tile is painted black on white and then inverted.
        if active then bb:invertRect(k:px(x) + k.line, k:px(y) + k.line, k:px(TILE_W) - 2 * k.line, band_y - k:px(y) - k.line) end
        self:target(r, function() api.teach(id); self.vis = api.readVis() end,
            function() api.storeScene(id) end)
    end
    -- Brightness.
    self:stepper(bb, 194, s.b / 100, 10, tostring(s.b),
        function(d) api.setBrightness(math.max(0, math.min(100, s.b + d))) end,
        function(f) api.setBrightness(math.floor(f * 100 + 0.5)) end)
    -- Colour: the ramp's stops as patterns, a marker at the current position.
    self:stepper(bb, 250, nil, nil, nil,
        function(d) api.setWarmth(math.max(0, math.min(100, s.w + 5 * d))) end,
        function(f) api.setWarmth(math.floor(f * 100 + 0.5)) end)
    local n = #s.stops
    local bx, bw, by, bh = k:px(BAR_X), k:px(BAR_W), k:px(258), k:px(k.BAR_H)
    for i = 1, n do
        local a = i == 1 and 0 or (i - 1.5) / (n - 1)
        local b = i == n and 1 or (i - 0.5) / (n - 1)
        local px1, px2 = bx + math.floor(bw * a), bx + math.floor(bw * b)
        k:pattern(bb, px1, by, px2 - px1, bh, k.PATTERNS[i] or "solid")
    end
    bb:paintBorder(bx, by, bw, bh, k.line, k.BLACK)
    local mw = k:px(10)
    local mx = bx + math.floor(mw / 2) + math.floor((bw - mw) * s.w / 100)
    bb:paintRect(mx - math.floor(mw / 2) - k.line, k:px(250), mw + 2 * k.line, k:px(40), k.WHITE)
    bb:paintRect(mx - math.floor(mw / 2), k:px(250) + k.line, mw, k:px(40) - 2 * k.line, k.BLACK)
    for i, name in ipairs(s.stop_names) do
        local f = (i - 1) / (n - 1)
        local anchor = i == 1 and "start" or (i == n and "end" or "middle")
        k:text(bb, name, "small", bx + math.floor(bw * f), k:px(310), anchor)
    end
    -- Switches.
    k:text(bb, "Follow the room", "normal", k:px(12), k:px(354))
    self:target(k:toggle(bb, k:px(287), k:px(334), s.auto), function() api.setAuto(not s.auto) end)
    k:text(bb, "Redder when dim", "normal", k:px(12), k:px(392))
    self:target(k:toggle(bb, k:px(287), k:px(372), s.redder), function() api.setRedder(not s.redder) end)
    -- Colours page.
    local r = k:raised(bb, k:px(12), k:px(410), k:px(327), k:px(40))
    k:icon(bb, "adjustments", k:px(24), k:px(420), k:px(20))
    k:text(bb, "Colours", "normal", k:px(56), k:px(436))
    k:icon(bb, "chevron-right", k:px(307), k:px(420), k:px(20))
    self:target(r, function()
        self.stop = api.nearestStop(s.w / 100)
        api.previewStop(self.stop)
        self.page = "colours"
    end)
end

function Panel:paintColours(bb)
    local k, api = self.kit, self.api
    local s = api.state()
    local n = #s.stops
    local tw = (327 - (n - 1) * 12) / n
    for i = 1, n do
        local x = 12 + (i - 1) * (tw + 12)
        local active = i == self.stop
        local r = k:raised(bb, k:px(x), k:px(58), k:px(tw), k:px(60))
        k:pattern(bb, k:px(x), k:px(58), k:px(tw), k:px(24), k.PATTERNS[i] or "solid")
        bb:paintRect(k:px(x), k:px(82), k:px(tw), k.line, k.BLACK)
        bb:paintBorder(k:px(x), k:px(58), k:px(tw), k:px(60), k.line, k.BLACK)
        k:text(bb, s.stop_names[i] or tostring(i), "normal", k:px(x + tw / 2), k:px(106), "middle")
        if active then bb:invertRect(k:px(x) + k.line, k:px(82) + k.line, k:px(tw) - 2 * k.line, k:px(118) - k:px(82) - 2 * k.line) end
        self:target(r, function() self.stop = i; api.previewStop(i) end)
    end
    local stop = s.stops[self.stop]
    for j, str in ipairs(STRINGS) do
        local key, letter = str[1], str[2]
        local y = 146 + (j - 1) * 56
        k:text(bb, letter, "subtitle", k:px(12), k:px(y + 28))
        local v = math.floor(stop[key] * 100 + 0.5)
        local minus = k:raised(bb, k:px(34), k:px(y), k:px(40), k:px(40))
        bb:paintRect(k:px(46), k:px(y + 20) - math.floor(k.line / 2), k:px(16), k.line, k.BLACK)
        local plus = k:raised(bb, k:px(299), k:px(y), k:px(40), k:px(40))
        bb:paintRect(k:px(311), k:px(y + 20) - math.floor(k.line / 2), k:px(16), k.line, k.BLACK)
        bb:paintRect(k:px(319) - math.floor(k.line / 2), k:px(y + 12), k.line, k:px(16), k.BLACK)
        k:bar(bb, k:px(84), k:px(y + 8), k:px(168), v / 100, 10)
        k:text(bb, tostring(v), "subtitle", k:px(293), k:px(y + 27), "end")
        local set = function(nv) api.setStop(self.stop, key, math.max(0, math.min(100, nv)) / 100) end
        self:target(minus, function() set(v - 5) end)
        self:target(plus, function() set(v + 5) end)
        local bar = self:rect(84, y, 168, 40)
        self:target(bar, function(x) set(math.floor((x - bar.x) / bar.w * 100 + 0.5)) end)
    end
    local r = k:raised(bb, k:px(12), k:px(410), k:px(140), k:px(40))
    k:icon(bb, "restore", k:px(24), k:px(420), k:px(20))
    k:text(bb, "Reset", "normal", k:px(56), k:px(436))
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
