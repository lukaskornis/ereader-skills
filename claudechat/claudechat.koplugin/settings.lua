--[[--
Claude settings: a paper-kit Page with two places in a bottom switch. Reading: the three text steppers and the footer
items. Defaults: the opening prompt, model, effort and the Mac relay. Each change is saved at once (`save`) and the page
repaints; swipes move between the places, a right swipe on the first closes. Everything chat-specific comes in from
main.lua (`config`, `save`, the option lists, the text steps, the editors).
--]]--

local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Page = require("paper.page")

local Settings = Page:extend{
    is_claudechat_settings = true,
    icon = "settings",
    title = "Settings",
    place = 1,
    config = nil,       -- function() -> table
    save = nil,         -- function(cfg)
    models = nil, efforts = nil,
    default_model = nil, default_effort = nil,
    text_steps = nil,   -- { key, label, step, min, max, format }
    text_value = nil,   -- function(cfg, key)
    show_items = nil,   -- { key, label }
    shown = nil,        -- function(cfg, key)
    shorten = nil,
    on_opening = nil,   -- function(cfg, change)
    on_relay = nil,     -- function(on_saved)
    on_close = nil,
}

local PLACES = { "typography", "sparkles" }

function Settings:init()
    Page.init(self)
    self.onSwipe = function(_, _, ges)
        if ges.direction == "west" and self.place < #PLACES then
            self.place = self.place + 1
            self:refresh()
        elseif ges.direction == "east" then
            if self.place > 1 then
                self.place = self.place - 1
                self:refresh()
            else
                self:close()
            end
        end
        return true
    end
end

function Settings:onCloseWidget()
    Page.onCloseWidget(self)
    self.on_close()
end

function Settings:change(key, value)
    local cfg = self.config()
    cfg[key] = value
    self.save(cfg)
    self:refresh()
end

function Settings:rowBase(y)
    local k = self.kit
    return y + math.floor(k:px(Kit.BUTTON) / 2 + k:px(Kit.SIZES.subtitle * 0.35))
end

function Settings:label(bb, y, text)
    self.kit:text(bb, text, "subtitle", self.kit:px(Kit.G), self:rowBase(y))
    return self.kit:px(Kit.G + 92)
end

function Settings:next(y) return y + self.kit:px(Kit.BUTTON + Kit.SHADOW + Kit.G) end

function Settings:stepper(bb, y, s, cfg)
    local k = self.kit
    local bh, right = k:px(Kit.BUTTON), self.dimen.w - k:px(Kit.G)
    local x0 = self:label(bb, y, s.label)
    local value = self.text_value(cfg, s.key)
    local function set(v)
        self:change(s.key, math.max(s.min, math.min(s.max, math.floor(v / s.step + 0.5) * s.step)))
    end
    self:target(k:accent(bb, x0, y, bh, bh, "−", { square = true }), function() set(value - s.step) end)
    self:target(k:accent(bb, right - bh, y, bh, bh, "+", { square = true }), function() set(value + s.step) end)
    k:text(bb, string.format(s.format, value), "subtitle", math.floor((x0 + bh + right - bh) / 2), self:rowBase(y), "middle")
    return self:next(y)
end

function Settings:toggleRow(bb, y, text, key, on)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    self:label(bb, y, text)
    k:toggle(bb, self.dimen.w - G - k:px(52), y + math.floor((bh - k:px(26)) / 2), on)
    self:target({ x = 0, y = y, w = self.dimen.w, h = bh }, function() self:change(key, not on) end)
    return self:next(y)
end

function Settings:choices(bb, y, text, options, chosen, key)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local x0 = self:label(bb, y, text)
    local items = {}
    for i, o in ipairs(options) do items[i] = { label = o.text } end
    local chosen_i
    for i, o in ipairs(options) do if o.id == chosen then chosen_i = i end end
    local rects = k:switch(bb, x0, y, self.dimen.w - G - x0, bh, items, chosen_i)
    for i, r in ipairs(rects) do
        self:target(r, function() self:change(key, options[i].id) end)
    end
    return self:next(y)
end

function Settings:paintReading(bb, y, cfg)
    for _, s in ipairs(self.text_steps) do y = self:stepper(bb, y, s, cfg) end
    y = y + self.kit:px(Kit.G)
    for _, s in ipairs(self.show_items) do
        y = self:toggleRow(bb, y, s.label, s.key, self.shown(cfg, s.key))
    end
end

function Settings:paintDefaults(bb, y, cfg)
    local k = self.kit
    local G, W = k:px(Kit.G), self.dimen.w
    -- The opening prompt: a box that shows the start of it; a tap edits.
    local lines = 4
    local lh = k:lineHeight("small")
    local bh = lines * lh + 2 * G
    k:text(bb, "Opening prompt", "subtitle", G, y + k:px(Kit.SIZES.subtitle))
    y = y + k:px(Kit.SIZES.subtitle) + G
    k:box(bb, G, y, W - 2 * G, bh)
    local text = cfg.opening and self.shorten(cfg.opening, 240) or "Tap to say how Claude should answer."
    k:wrap(bb, text, "small", 2 * G, y + G + k:px(Kit.SIZES.small), W - 4 * G, lines)
    self:target({ x = G, y = y, w = W - 2 * G, h = bh }, function() self.on_opening(cfg, function(key, value) self:change(key, value) end) end)
    y = y + bh + 2 * G
    y = self:choices(bb, y, "Model", self.models, cfg.model or self.default_model, "model")
    y = self:choices(bb, y, "Effort", self.efforts, cfg.effort or self.default_effort, "effort")
    local bh2 = k:px(Kit.BUTTON)
    local x0 = self:label(bb, y, "Mac relay")
    local r = { x = x0, y = y, w = W - G - x0, h = bh2 }
    k:box(bb, r.x, r.y, r.w, r.h)
    k:text(bb, k:fit(cfg.host or "not paired", "normal", r.w - 2 * G), "normal", x0 + G, self:rowBase(y))
    self:target(r, function() self.on_relay(function() self:refresh() end) end)
end

function Settings:paintBody(bb, top)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local cfg = self.config()
    if self.place == 1 then self:paintReading(bb, top + G, cfg) else self:paintDefaults(bb, top + G, cfg) end
    local rects = k:switch(bb, G, self.dimen.h - G - bh - k:px(Kit.SHADOW), self.dimen.w - 2 * G, bh, PLACES, self.place)
    for i, r in ipairs(rects) do
        self:target(r, function()
            if self.place == i then return end
            self.place = i
            self:refresh()
        end)
    end
end

return Settings
