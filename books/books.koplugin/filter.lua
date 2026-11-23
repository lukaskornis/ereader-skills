--[[--
Books: the filter page, opened from the browser's adjustments icon. Sort and Language as one kit switch each, the chosen
one inverted; a tap saves the choice at once. As the page closes the browser applies what changed.
--]]--

local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Page = require("paper.page")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end
local Logic = mod("logic")
local Store = mod("store")

local Filter = Page:extend{
    is_books_filter = true,
    icon = "adjustments",
    title = "Filter",
    browser = nil,
    sort = nil,
    lang = nil,
}

function Filter:init()
    Page.init(self)
    self.onSwipe = function(_, _, ges)
        if ges.direction == "east" then self:close() end
        return true
    end
end

-- A section: an icon and heading on one baseline, then the options as one switch.
function Filter:section(bb, y, icon, heading, options, chosen, pick)
    local k = self.kit
    local G, bh, s = k:px(Kit.G), k:px(Kit.BUTTON), k:px(20)
    local base = y + k:px(Kit.SIZES.subtitle)
    k:icon(bb, icon, G, base - s + k:px(3), s)
    k:text(bb, heading, "subtitle", G + s + k:px(6), base)
    y = base + G
    -- The options exclude each other: one kit switch, wrapped into rows of up to four (the kit shares them evenly).
    local items, chosen_i = {}, nil
    for i, option in ipairs(options) do
        items[i] = { label = option.label }
        if option.key == chosen then chosen_i = i end
    end
    local cols = math.min(#items, 4)
    local rects = k:switch(bb, G, y, self.dimen.w - 2 * G, bh, items, chosen_i, cols)
    for i, r in ipairs(rects) do
        self:target(r, function() pick(options[i].key) end)
    end
    y = y + (math.ceil(#items / cols) - 1) * bh
    return y + bh + k:px(Kit.SHADOW) + 2 * G
end

function Filter:paintBody(bb, top)
    local G = self.kit:px(Kit.G)
    local y = self:section(bb, top + G, "arrows-sort", "Sort", Logic.SORTS, self.sort, function(key)
        self.sort = key
        Store.set("sort", key)
    end)
    self:section(bb, y, "world", "Language", Logic.LANGUAGES, self.lang, function(key)
        self.lang = key
        Store.set("language", key)
    end)
end

function Filter:onCloseWidget()
    Store.flush()
    local browser, sort, lang = self.browser, self.sort, self.lang
    -- The page is still on the stack while it closes, so the browser repaints on the next tick, once on top.
    if browser and not browser.closed then
        UIManager:nextTick(function()
            if not browser.closed then browser:applyFilter(sort, lang) end
        end)
    end
    Page.onCloseWidget(self)
end

return Filter
