--[[--
Typewriter's two paper-kit pages, opened over the writing surface: Tools (a tap on the page) and Notes (the notes list).
Tools: new note, notes list and save-as in the top bar; layout, columns, font and refresh as kit switches, the three
steppers as − and + icon squares (hold repeats); a closing button at the bottom. Every change is saved at once; the
writing page takes the new layout when Tools closes (a rotation change reopens Tools in the new orientation).
Notes: the saved notes newest first, a page at a time (left and right swipes turn pages, a right swipe on the first
page closes).
--]]--

local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
local Kit = require("paper.kit")
local Page = require("paper.page")

local function setting(key, default)
    local v = G_reader_settings:readSetting("typewriter_" .. key)
    if v == nil then return default end
    return v
end

local function save(key, v) G_reader_settings:saveSetting("typewriter_" .. key, v) end

local Tools = Page:extend{
    is_typewriter_tools = true,
    icon = "typography",
    title = "Typewriter",
    actions = { "plus", "list", "pencil" },
    writer = nil,
}

function Tools:init()
    Page.init(self)
    self.onSwipe = function(_, _, ges)
        if ges.direction == "east" then self:close() end
        return true
    end
end

function Tools:onAction(i)
    local writer = self.writer
    self:close()
    if i == 1 then writer:newNote() elseif i == 2 then writer:browse() else writer:saveAs() end
end

-- A row's label and where its controls start.
function Tools:label(bb, y, text)
    local k = self.kit
    k:text(bb, text, "subtitle", k:px(Kit.G), y + math.floor(k:px(Kit.BUTTON) / 2 + k:px(Kit.SIZES.subtitle * 0.35)))
    return k:px(Kit.G + 92)
end

-- Two or more exclusive choices as one kit switch; the chosen one inverted.
function Tools:choices(bb, y, text, options, chosen, pick)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local x0 = self:label(bb, y, text)
    local items, chosen_i = {}, nil
    for i, o in ipairs(options) do
        items[i] = { label = o.label }
        if o.key == chosen then chosen_i = i end
    end
    for i, r in ipairs(k:switch(bb, x0, y, self.dimen.w - G - x0, bh, items, chosen_i)) do
        self:target(r, function() pick(options[i].key) end)
    end
    return y + bh + k:px(Kit.SHADOW) + G
end

function Tools:stepper(bb, y, text, key, default, delta, lo, hi, format)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local x0 = self:label(bb, y, text)
    local right = self.dimen.w - G
    -- Kit steps: a tap steps once, rapid taps step bigger, a hold repeats faster and faster (Kit.Input repaints).
    local function step(d)
        local v = math.floor(math.min(hi, math.max(lo, setting(key, default) + d)) * 10 + 0.5) / 10
        save(key, v)
    end
    local value = setting(key, default)
    local minus = k:iconButton(bb, x0, y, bh, bh, "minus", false, value <= lo)
    local plus = k:iconButton(bb, right - bh, y, bh, bh, "plus", false, value >= hi)
    table.insert(self.hits, { id = key .. "-", r = minus, step = function(n) step(-n * delta) end })
    table.insert(self.hits, { id = key .. "+", r = plus, step = function(n) step(n * delta) end })
    k:text(bb, string.format(format, value), "subtitle", math.floor((x0 + bh + right - bh) / 2),
        y + math.floor(bh / 2 + k:px(Kit.SIZES.subtitle * 0.35)), "middle")
    return y + bh + k:px(Kit.SHADOW) + G
end

function Tools:reopen(change)
    local writer = self.writer
    change()
    writer:applyRotation()
    self:close()
    writer:showSettings()
end

function Tools:paintBody(bb, top)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local y = top + G
    local landscape = setting("orientation", "portrait") == "landscape"
    y = self:choices(bb, y, "Layout", { { key = "portrait", label = "Portrait" }, { key = "landscape", label = "Landscape" } },
        landscape and "landscape" or "portrait", function(key)
            if (key == "landscape") == landscape then return end
            self:reopen(function() save("orientation", key) end)
        end)
    if landscape then
        y = self:choices(bb, y, "Pages", { { key = 1, label = "One" }, { key = 2, label = "Two" } },
            setting("columns", 2), function(key) save("columns", key) self:refresh() end)
    end
    y = self:choices(bb, y, "Font", { { key = "sans", label = "Sans" }, { key = "serif", label = "Serif" } },
        setting("font", "serif"), function(key) save("font", key) self:refresh() end)
    y = self:choices(bb, y, "Refresh", { { key = "a2", label = "A2" }, { key = "du", label = "DU" } },
        setting("waveform", "a2"), function(key) save("waveform", key) self:refresh() end)
    y = self:stepper(bb, y, "Size", "size", 24, 2, 10, 60, "%d")
    y = self:stepper(bb, y, "Spacing", "spacing", 1.4, 0.1, 1.0, 3.0, "%.1f")
    y = self:stepper(bb, y, "Margin", "margin", 40, 10, 0, 200, "%d")
    local r = k:button(bb, G, self.dimen.h - G - bh - k:px(Kit.SHADOW), self.dimen.w - 2 * G, bh, "Close typewriter")
    self:target(r, function()
        local writer = self.writer
        self:close()
        writer:onClose()
    end)
end

function Tools:onCloseWidget()
    local writer = self.writer
    Page.onCloseWidget(self)
    writer:applySettings()
    UIManager:setDirty(writer, "ui")
end

local Notes = Page:extend{
    is_typewriter_notes = true,
    icon = "list",
    title = "Notes",
    writer = nil,
}

function Notes:init()
    Page.init(self)
    self.page = 1
    self.notes = {}
    for name in lfs.dir(self.writer.notes_dir) do
        if name:match("%.txt$") then
            local path = self.writer.notes_dir .. "/" .. name
            self.notes[#self.notes + 1] = { name = name:sub(1, -5), path = path, mtime = lfs.attributes(path, "modification") }
        end
    end
    table.sort(self.notes, function(a, b) return a.mtime > b.mtime end)
    self.onSwipe = function(_, _, ges)
        if ges.direction == "west" then
            self:turn(1)
        elseif ges.direction == "east" then
            if self.page == 1 then self:close() else self:turn(-1) end
        end
        return true
    end
end

function Notes:rowH() return self.kit:px(Kit.BUTTON + Kit.G) end

function Notes:perPage()
    local k = self.kit
    return math.max(1, math.floor((self.dimen.h - k:px(Kit.TOPBAR) - k:px(Kit.BUTTON)) / self:rowH()))
end

function Notes:turn(step)
    local pages = math.max(1, math.ceil(#self.notes / self:perPage()))
    local page = math.max(1, math.min(pages, self.page + step))
    if page == self.page then return end
    self.page = page
    self:refresh()
end

function Notes:paintBody(bb, top)
    local k = self.kit
    local G, W, rh = k:px(Kit.G), self.dimen.w, self:rowH()
    local per = self:perPage()
    local pages = math.max(1, math.ceil(#self.notes / per))
    local sbase = k:px(Kit.SIZES.subtitle)
    for i = (self.page - 1) * per + 1, math.min(#self.notes, self.page * per) do
        local note = self.notes[i]
        local y = top + (i - (self.page - 1) * per - 1) * rh
        local base = y + math.floor(rh / 2 + sbase * 0.35)
        local right = W - G
        local date = os.date("%d %b %H:%M", note.mtime)
        right = right - k:text(bb, date, "small", right, base, "end")
        local x = G
        if note.path == self.writer.path then
            local s = k:px(20)
            k:icon(bb, "check", x, base - s + k:px(3), s)
            x = x + s + k:px(6)
        end
        k:text(bb, k:fit(note.name, "subtitle", right - G - x), "subtitle", x, base)
        bb:paintRect(G, y + rh - k.line, W - 2 * G, k.line, Kit.BLACK)
        self:target({ x = 0, y = y, w = W, h = rh }, function()
            local writer = self.writer
            self:close()
            writer:open(note.path)
        end)
    end
    if pages > 1 then
        local base = self.dimen.h - G
        k:text(bb, self.page .. " / " .. pages, "normal", math.floor(W / 2), base, "middle")
    end
end

return { Tools = Tools, Notes = Notes }
