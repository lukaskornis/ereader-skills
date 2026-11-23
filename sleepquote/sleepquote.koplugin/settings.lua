--[[--
Sleep screen settings: one paper-kit Page (the Shelf Apps tile). Switches for the whole screen, the picture, the
highlight and the battery; Choose and Reset for the picture; Preview at the bottom. Rows read the settings as they
paint, so a change is just a repaint. `keys` and the picture and preview actions come from main.lua.
--]]--

local Kit = require("paper.kit")
local Page = require("paper.page")

local Settings = Page:extend{
    is_sleepquote_settings = true,
    icon = "moon",
    title = "Sleep screen",
    keys = nil,    -- { enabled, picture, highlight, battery } setting keys
    picture_file = nil, -- function() -> the chosen picture path or nil
    on_choose = nil,
    on_reset = nil,
    on_preview = nil,
}

function Settings:init()
    Page.init(self)
    self.onSwipe = function(_, _, ges)
        if ges.direction == "east" then self:close() end
        return true
    end
end

-- A label with a slide toggle at the right; the whole row taps.
function Settings:switchRow(bb, y, label, key)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local on = G_reader_settings:nilOrTrue(key)
    local ty = y + math.floor((bh - k:px(26)) / 2)
    k:text(bb, label, "subtitle", G, y + math.floor(bh / 2 + k:px(Kit.SIZES.subtitle * 0.35)))
    k:toggle(bb, self.dimen.w - G - k:px(52), ty, on)
    self:target({ x = 0, y = y, w = self.dimen.w, h = bh }, function()
        G_reader_settings:flipNilOrTrue(key)
        G_reader_settings:flush()
        self:refresh()
    end)
    return y + bh + G
end

function Settings:paintBody(bb, top)
    local k = self.kit
    local G, bh, W = k:px(Kit.G), k:px(Kit.BUTTON), self.dimen.w
    local y = top + G
    y = self:switchRow(bb, y, "Sleep screen", self.keys.enabled)
    y = self:switchRow(bb, y, "Picture", self.keys.picture)
    local custom = self.picture_file()
    local choose_w = custom and math.floor((W - 3 * G) / 2) or W - 2 * G
    -- Secondary actions: flat frames; Preview stays the one raised button.
    local name = k:fit(custom and custom:match("[^/]+$") or "the eye", "small", choose_w - 2 * G)
    local cw = math.max(k:textWidth("Choose picture…", "subtitle"), k:textWidth(name, "small")) + 2 * G
    local cx = G + math.floor((choose_w - math.min(cw, choose_w)) / 2)
    cw = math.min(cw, choose_w)
    k:box(bb, cx, y, cw, bh)
    local mid = cx + math.floor(cw / 2)
    local top = y + math.floor((bh - k:px(Kit.SIZES.subtitle) - k:px(4) - k:px(Kit.SIZES.small)) / 2)
    k:text(bb, "Choose picture…", "subtitle", mid, top + k:px(Kit.SIZES.subtitle * 0.8), "middle")
    k:text(bb, name, "small", mid, top + k:px(Kit.SIZES.subtitle + 4 + Kit.SIZES.small * 0.8), "middle")
    self:target({ x = cx, y = y, w = cw, h = bh }, function() self.on_choose(self) end)
    if custom then
        self:target(k:accent(bb, 2 * G + choose_w, y, choose_w, bh, "Reset", { icon = "restore" }), function() self.on_reset(self) end)
    end
    y = y + bh + 2 * G
    y = self:switchRow(bb, y, "Highlight", self.keys.highlight)
    y = self:switchRow(bb, y, "Battery", self.keys.battery)
    self:target(k:button(bb, G, self.dimen.h - G - bh - k:px(Kit.SHADOW), W - 2 * G, bh, "Preview"), function() self.on_preview(self) end)
end

return Settings
