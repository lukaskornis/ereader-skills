-- Plugins load on demand. At startup only the plugins in EAGER are loaded (dofile of main.lua, ~0.5 s for all ~40
-- on the Aura ONE); every other enabled plugin gets a stub built from its _meta.lua. The stub shows the plugin
-- under More tools; tapping it, or calling open on it (the Shelf's Paint tile calls ui.paint:open()), loads
-- the real plugin into the running file manager or reader and replaces the stub for the rest of the session.
-- A lazy plugin does nothing until then: no events, no dispatcher actions, no background work.
-- Each KOReader start is lazy again.
local Notification = require("ui/widget/notification")
local PluginLoader = require("pluginloader")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")

local EAGER = {
    shelf = true, claudechat = true, wordsearch = true, typewriter = true, sleepquote = true, SSH = true,
    statistics = true, autosuspend = true, autostandby = true, gestures = true, glow = true, localsend = true,
}

local function upvalue(fn, wanted)
    for i = 1, math.huge do
        local name, value = debug.getupvalue(fn, i)
        if not name then return nil end
        if name == wanted then return value end
    end
end
local sandboxPluginEventHandlers = upvalue(PluginLoader._load, "sandboxPluginEventHandlers")

local real_modules = {} -- name -> loaded plugin module

-- The same steps as PluginLoader:_load and loadPlugins for one plugin.
local function loadRealModule(entry)
    if real_modules[entry.name] then return real_modules[entry.name] end
    local package_path, package_cpath = package.path, package.cpath
    package.path = string.format("%s/?.lua;%s", entry.path, package_path)
    package.cpath = string.format("%s/lib/?.so;%s", entry.path, package_cpath)
    local ok, module = pcall(dofile, entry.main)
    package.path = string.format("%s;%s/?.lua", package_path, entry.path)
    package.cpath = string.format("%s;%s/lib/?.so", package_cpath, entry.path)
    if not ok or not module then
        logger.warn("lazy-plugins: cannot load", entry.name, module)
        return nil
    end
    module.path, module.name = entry.path, entry.name
    for k, v in pairs(entry.meta or {}) do
        if k ~= "name" then module[k] = v end
    end
    if sandboxPluginEventHandlers then sandboxPluginEventHandlers(module) end
    real_modules[entry.name] = module
    for i, m in ipairs(PluginLoader.enabled_plugins or {}) do
        if m == entry.stub then PluginLoader.enabled_plugins[i] = module end
    end
    return module
end

local function removeValue(list, value)
    if not list then return end
    for i = #list, 1, -1 do
        if list[i] == value then table.remove(list, i) end
    end
end

-- Swaps the stub instance in the running UI for a real instance; returns the real instance.
local function realize(stub)
    if stub.real then return stub.real end
    local start = time.now()
    local module = loadRealModule(stub.entry)
    if not module then return nil end
    local ui = stub.ui
    if module.is_doc_only and not ui.document then
        logger.info("lazy-plugins:", stub.entry.name, "only works in the reader")
        return nil
    end
    removeValue(ui, stub)
    if ui.menu then removeValue(ui.menu.registered_widgets, stub) end
    local ok, instance = PluginLoader:createPluginInstance(module, { ui = ui })
    if not ok then return nil end
    ui:registerModule(stub.entry.name, instance)
    stub.real = instance
    logger.info("lazy-plugins: loaded", stub.entry.name, "in", time.to_ms(time.now() - start), "ms")
    return instance
end

-- Own metatable, not WidgetContainer:extend: extend makes the parent class the metatable, and the lazy
-- __index below must not land on WidgetContainer itself.
local Stub = {}
Stub.__index = Stub
-- Only these method names load the plugin. Anything broader fires on probes like `if plugin.stopPlugin`.
local OPEN_KEYS = { open = true }
setmetatable(Stub, { __index = function(_, key)
    local base = WidgetContainer[key]
    if base ~= nil or not OPEN_KEYS[key] then return base end
    return function(self, ...)
        local real = realize(self)
        if not real or type(real[key]) ~= "function" then return nil end
        return real[key](real, ...)
    end
end })

function Stub:init()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

-- The menu is never rebuilt (a second setUpdateItemTable in one session crashes MenuSorter: its order table is
-- consumed), so the stub's item table, already in the built menu, is turned into the plugin's own entry.
function Stub:addToMainMenu(menu_items)
    local entry = self.entry
    local item
    item = {
        text = (entry.meta and entry.meta.fullname) or entry.name,
        help_text = entry.meta and entry.meta.description,
        sorting_hint = "more_tools",
        callback = function(touchmenu)
            local real = realize(self)
            if not real then
                Notification:notify(_("Could not load this plugin here"))
                return
            end
            local entries = {}
            if real.addToMainMenu then real:addToMainMenu(entries) end
            local _, first = next(entries)
            local real_item = entries[entry.name] or first
            if not real_item then return end
            for k in pairs(item) do item[k] = nil end
            for k, v in pairs(real_item) do item[k] = v end
            item.sorting_hint = nil
            if not touchmenu then return end
            touchmenu:updateItems()
            if item.sub_item_table or item.sub_item_table_func then
                touchmenu:onMenuSelect(item)
            elseif item.callback then
                item.callback(touchmenu)
            end
        end,
    }
    menu_items["lazy_" .. entry.name] = item
end

local stock_load = PluginLoader._load
PluginLoader._load = function(self, t)
    local start = time.now()
    local eager = {}
    local lazy = 0
    for _, v in ipairs(t) do
        if v.disabled or EAGER[v.name] then
            table.insert(eager, v)
        else
            local ok, meta = pcall(dofile, v.meta)
            local entry = { name = v.name, path = v.path, main = v.main, meta = ok and meta or nil }
            entry.stub = Stub:extend{ name = v.name, path = v.path, entry = entry,
                is_doc_only = false, fullname = entry.meta and entry.meta.fullname }
            table.insert(self.enabled_plugins, entry.stub)
            lazy = lazy + 1
        end
    end
    stock_load(self, eager)
    logger.info("lazy-plugins:", #eager, "loaded,", lazy, "on demand, in", time.to_ms(time.now() - start), "ms")
end
