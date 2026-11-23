--[[--
Books: browse, search and download public-domain books (Project Gutenberg through the Gutendex API).
This file is the plugin entry; screens are paper-kit Pages: browser.lua (home, results), filter.lua and detail.lua, pure rules are in logic.lua,
disk and settings in store.lua, transfers in net.lua. See books.md.
--]]--

local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
-- While a plugin loads, package.path holds only its own folder, so the shared paper kit is added by hand.
local PLUGINS = DIR:match("^(.*/)[^/]+/$")
if not package.path:find("paperkit.koplugin", 1, true) then
    package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
end

-- `ink reload` re-runs this file; forget the modules loaded by path so they are read again.
for key in pairs(package.loaded) do
    if key:sub(1, 13) == "books_plugin/" then package.loaded[key] = nil end
end
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end

local Books = WidgetContainer:extend{
    name = "books",
}

function Books:init()
    mod("store").init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- Looks the browser up by flag, not by a module field: `ink reload` swaps the module.
function Books:current()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.is_books_browser then return w.widget end
    end
    return nil
end

function Books:open()
    local browser = self:current()
    if browser then return browser end
    browser = mod("browser"):new{ plugin = self }
    UIManager:show(browser, "ui")
    UIManager:nextTick(function() mod("store").trim() end)
    return browser
end

--- Opens the browser on a query: { search = "emma" }, { topic = "poetry" } or { sort = "newest" }.
function Books:openQuery(query)
    local browser = self:open()
    browser:openQuery(query)
    return browser
end

function Books:addToMainMenu(menu_items)
    menu_items.books = {
        text = _("Books"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

return Books
