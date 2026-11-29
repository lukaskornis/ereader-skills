--[[--
Full-screen library page: header (title, clock, view icons, sort, Wi-Fi, light, battery; the last three open popups),
current-book strip, a page of books, page count, footer (search, folder, library, apps, settings).
The apps icon swaps the books for a grid of tools (Writer, Word search, Mines, Sleep, Claude, Books, Wi-Fi, Send, History), four a row.
Send shows a bookdrop.cc code and saves whatever arrives on it to Books; network calls run in a subprocess, the status line names each step.

Layout is in mock units: the approved mock is 300 px wide, so one unit is
screen_width / 300 px. Kobo and Kindle are both 3:4, so the same numbers fit both.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local BookList = require("ui/widget/booklist")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local DocSettings = require("docsettings")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local QRWidget = require("ui/widget/qrwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local NetworkMgr = require("ui/network/manager")
local OverlapGroup = require("ui/widget/overlapgroup")
local ReadCollection = require("readcollection")
local ReadHistory = require("readhistory")
local ffiUtil = require("ffi/util")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local lfs = require("libs/libkoreader-lfs")
local ProgressWidget = require("ui/widget/progresswidget")
local RenderImage = require("ui/renderimage")
local RightContainer = require("ui/widget/container/rightcontainer")
local TopContainer = require("ui/widget/container/topcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Bookdrop = require("bookdrop")
local Clock = require("paper.clock")
local Keyboard = require("paper.keyboard")
local Kit = require("paper.kit")
local Page = require("paper.page")
local TimePick = require("paper.timepick")
local Toast = require("paper.toast")
local Library = require("library")
local Power = require("power")
local Profile = require("profile")
local logger = require("logger")
local Screen = Device.screen

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local LIGHT = Blitbuffer.COLOR_LIGHT_GRAY
local GREY = Blitbuffer.COLOR_DARK_GRAY
local SERIF = "NotoSerif-Bold.ttf"
local SERIF_BOLD = "NotoSerif-Bold.ttf"
local SEND_POLL_SECONDS = 5
local SEND_RATE_LIMIT_SECONDS = 60
local STRETCH_LIMIT_PERCENT = 10
local MAX_SCALED_COVERS = 64
-- Same edge strip as KOReader's DSWIPE_ZONE_LEFT_EDGE / RIGHT_EDGE.
local EDGE_RATIO = 1 / 8
local LEVEL_SECONDS = 1.5

-- Scaled covers outlive the widget: the file manager, and the shelf with it, is rebuilt after every book.
-- Scaling was most of the shelf's paint time (about 140 ms a page).
-- The last bookdrop key outlives the widget, so reopening Send keeps its code (the server allows 3 live keys per IP).
local send_key = nil
-- The last search, offered again the next time the keyboard opens.
local last_query = nil

local scaled_covers = {} -- "path|w|h" -> { bb, used }
local cover_uses = 0

local function evictScaledCovers()
    local count, oldest_key, oldest_use = 0, nil, math.huge
    for key, entry in pairs(scaled_covers) do
        count = count + 1
        if entry.used < oldest_use then oldest_key, oldest_use = key, entry.used end
    end
    if count <= MAX_SCALED_COVERS then return end
    scaled_covers[oldest_key].bb:free()
    scaled_covers[oldest_key] = nil
end

-- Same rule as ImageWidget's stretch_limit_percentage: stretch when close to the frame's shape, else fit.
local function scaleCover(bb, w, h)
    local bb_w, bb_h = bb:getWidth(), bb:getHeight()
    local divergence = math.abs(100 - (bb_w / bb_h) / (w / h) * 100)
    if divergence > STRETCH_LIMIT_PERCENT then
        local factor = math.min(w / bb_w, h / bb_h)
        w, h = math.floor(bb_w * factor), math.floor(bb_h * factor)
    end
    local scaled = RenderImage:scaleBlitBuffer(bb, w, h, false)
    -- Stored in the screen's format and dithered once, so painting is a plain copy (see is_icon below).
    local screen_bb = Blitbuffer.new(w, h, Screen.bb:getType())
    if Screen.sw_dithering then
        screen_bb:ditherblitFrom(scaled, 0, 0, 0, 0, w, h)
    else
        screen_bb:blitFrom(scaled, 0, 0, 0, 0, w, h)
    end
    if scaled ~= bb then scaled:free() end
    return screen_bb
end

local ShelfWidget = InputContainer:extend{
    name = "shelf",
    covers_fullscreen = true,
    library = nil, -- Library instance
    extract_missing = nil, -- called after a reload that found books without metadata
    ui = nil, -- FileManager
}

-- Paints kit components straight into the page; paint returns { { r, tap } } and taps hit those rects.
local KitPaint = Widget:extend{ w = 0, h = 0, paint = nil, rects = {} }

function KitPaint:getSize() return Geom:new{ w = self.w, h = self.h } end

function KitPaint:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.w, h = self.h }
    self.rects = self.paint(bb, x, y) or {}
end

function ShelfWidget:init()
    self.width = Screen:getWidth()
    self.height = Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.kit = Kit.new()
    self.u = self.width / 300
    self.font_scale = Screen:scaleBySize(1000) / 1000
    self.line_w = math.max(1, math.floor(self.u * 0.5))
    self.view = G_reader_settings:readSetting("shelf_view") or "covers"
    self.sort_mode = G_reader_settings:readSetting("shelf_sort") or "read"
    self.page = 1
    self.show_apps = false
    self.show_send = false
    self.send_tick = function() self:sendTick() end
    self.clock_tick = function() self:clockTick() end
    self.level_hide = function() self:hideLevel() end
    self.covers = {}
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
    }
    self:reload()
end

function ShelfWidget:px(units)
    return math.floor(units * self.u + 0.5)
end

function ShelfWidget:face(units, font)
    return Font:getFace(font or SERIF, units * self.u / self.font_scale)
end

function ShelfWidget:icon(name, units)
    local size = self:px(units)
    return IconWidget:new{
        file = self.kit:iconFile(name),
        width = size,
        height = size,
        alpha = true,
    }
end

function ShelfWidget:reload(keep_held)
    if not keep_held then self.held = nil end
    for path, bb in pairs(self.covers) do
        if not bb then self.covers[path] = nil end
    end
    self.books = self.library:collect(self.root)
    Library.sort(self.books, self.sort_mode)
    local last = G_reader_settings:readSetting("lastfile")
    self.current = nil
    self.time_left = nil
    self.list = {}
    for _, book in ipairs(self.books) do
        if book.path == last then
            self.current = book
            self.time_left = Library.timeLeft(book.path, Library.progress(book.path))
        else
            table.insert(self.list, book)
        end
    end
    self:rebuild()
end

-- Tappable regions are FrameContainers; their dimen gets its screen position when painted.
function ShelfWidget:tappable(widget, callback, opts)
    opts = opts or {}
    local frame = FrameContainer:new{
        padding = 0,
        bordersize = opts.bordersize or 0,
        background = opts.background,
        color = BLACK,
        widget,
    }
    table.insert(self.hits, { frame = frame, callback = callback, book = opts.book, cover = opts.cover })
    return frame
end

-- A kit-painted area; inert ones take no taps (a toggle inside a tappable popup row).
function ShelfWidget:kitArea(w, h, paint, inert)
    local area = KitPaint:new{ w = w, h = h, paint = paint }
    if inert then return area end
    table.insert(self.hits, { frame = area, callback = function(ges)
        for _, t in ipairs(area.rects) do
            if Kit.hit(t.r, ges.pos.x, ges.pos.y) then return t.tap(ges.pos.x, ges.pos.y) end
        end
    end, hold = function(ges)
        for _, t in ipairs(area.rects) do
            if t.book and Kit.hit(t.r, ges.pos.x, ges.pos.y) then
                self:holdBook(t.book, t.r)
                return true
            end
        end
    end })
    return area
end

function ShelfWidget:hline(color)
    return LineWidget:new{
        background = color or BLACK,
        dimen = Geom:new{ w = self.width, h = self.line_w },
    }
end

local VIEWS = { { "covers", "layout-grid" }, { "tiles", "grid-dots" }, { "names", "list" } }

function ShelfWidget:cycleView()
    for i, v in ipairs(VIEWS) do
        if v[1] == self.view then
            self:setView(VIEWS[i % #VIEWS + 1][1])
            return
        end
    end
    self:setView(VIEWS[1][1])
end

-- The shared top bar. Library is home, so no back chevron; Apps and Send go back. Wi-Fi, battery and the sun open
-- popups; the leaf shows power save. Library adds the sort and view icons.
function ShelfWidget:buildHeader()
    local k = self.kit
    local home = not (self.show_apps or self.show_send or self.show_folders or self.search)
    local icons, taps = {}, {}
    local function action(icon, tap)
        icons[#icons + 1] = icon
        taps[#taps + 1] = tap
    end
    if Power.saving() then action("leaf", function() self:togglePopup("battery") end) end
    if Device:hasFrontlight() then action("sun", function() self:togglePopup("light") end) end
    if not self.show_send then action("search", function() self:showSearch() end) end
    if home then
        action(self.sort_mode == "new" and "sparkles" or "history",
            function() self:setSort(self.sort_mode == "new" and "read" or "new") end)
        local view = VIEWS[1]
        for _, v in ipairs(VIEWS) do
            if v[1] == self.view then view = v end
        end
        action(view[2], function() self:cycleView() end)
    end
    local title = self.show_send and "Send" or self.show_apps and "Apps"
        or self.show_folders and self:folderTitle() or self.search and "“" .. self.search.query .. "”" or "Library"
    return self:kitArea(self.width, k:px(Kit.TOPBAR), function(bb)
        local bar = k:topBar(bb, title, icons, { back = not home, menu = "settings" })
        local list = {
            { r = bar.wifi, tap = function() self:togglePopup("wifi") end },
            { r = bar.clock, tap = function() self:togglePopup("clock") end },
            { r = bar.battery, tap = function() self:togglePopup("battery") end },
            { r = bar.menu, tap = function() self:showSettings() end },
        }
        if bar.back then
            list[#list + 1] = { r = bar.back, tap = function()
                if self.show_send then self:closeSend()
                elseif self.show_folders then self:folderUp()
                elseif self.search then self:closeSearch()
                else self:showLibrary() end
            end }
        end
        for i, r in ipairs(bar.actions) do list[#list + 1] = { r = r, tap = taps[i] } end
        return list
    end)
end

-- Popups are the kit's indicator cards (Page.cardLines and Page.drawCard, as on every paper Page); Shelf adds its
-- own rows: auto light (a switch and the schedule's times) to the light card, power save to the battery card.
local function clockText(minutes)
    return string.format("%02d:%02d", math.floor(minutes / 60), minutes % 60)
end

function ShelfWidget:pickTime(minutes, title, callback)
    TimePick.ask{ title = title, icon = "sun", minutes = minutes, onSubmit = callback }
end

local AUTO_MODES = { "off", "schedule", "sensor" }
local AUTO_LABELS = { off = "Manual", schedule = "Timer", sensor = "Sensor" }

function ShelfWidget:cardLines()
    -- The kit's rows only need the open card's name, a way to close it and a repaint for async changes.
    local ctx = { card = self.popup,
        toggleCard = function() self.popup = nil end,
        refresh = function() if self.popup then self:refreshPopup() else self:refresh() end end }
    local lines = Page.cardLines(ctx)
    if self.popup == "light" then
        local modes, chosen = {}, 1
        local mode = Power.autoMode()
        for _, m in ipairs(AUTO_MODES) do
            if m ~= "sensor" or Power.hasSensor() then
                modes[#modes + 1] = { label = AUTO_LABELS[m], id = m }
                if m == mode then chosen = #modes end
            end
        end
        lines[#lines + 1] = { switch = modes, chosen = chosen, pick = function(i) Power.setAutoMode(modes[i].id) end }
        if mode == "schedule" then
            local from, to = Power.schedule()
            lines[#lines + 1] = { buttons = {
                { "On " .. clockText(from), function()
                    self:pickTime(from, "Light on at", function(m) Power.setSchedule(m, to) self:refreshPopup() end)
                end },
                { "Off " .. clockText(to), function()
                    self:pickTime(to, "Light off at", function(m) Power.setSchedule(from, m) self:refreshPopup() end)
                end },
            } }
        end
    elseif self.popup == "battery" then
        lines[#lines + 1] = { "Power save", "subtitle", toggle = Power.saving(),
            tap = function() Power.setSaving(not Power.saving()) end }
        lines[#lines + 1] = { Device:hasFrontlight() and "Wi-Fi and light off, slower CPU" or "Wi-Fi off, slower CPU",
            "small" }
    end
    return lines
end

-- The open card, painted with the kit G from the right under the bar, with a white margin of G left and below that
-- keeps the covers off it. A tap on a row acts and repaints the card; elsewhere on the card does nothing.
function ShelfWidget:buildPopup()
    local k = self.kit
    local G = k:px(Kit.G)
    local lines = self:cardLines()
    local w, h = Page.cardSize(k, lines, self.width)
    local area = self:kitArea(G + w, h + G, function(bb, x, y)
        bb:paintRect(x, y + k.line, G + w, h + G - k.line, Kit.WHITE)
        local rects = {}
        for _, t in ipairs(Page.drawCard(k, bb, x + G, y, w, h, lines)) do
            if t.tap then
                rects[#rects + 1] = { r = t.r, tap = function(px, py)
                    t.tap(px, py)
                    if self.popup then self:refreshPopup() else self:refresh() end
                    return true
                end }
            end
        end
        rects[#rects + 1] = { r = { x = x + G, y = y, w = w, h = h }, tap = function() return true end }
        return rects
    end)
    area.overlap_offset = { self.width - 2 * G - w, self.header_h - self.line_w }
    return area
end

function ShelfWidget:togglePopup(name)
    self.popup = self.popup ~= name and name or nil
    self:refreshPopup()
end

local function popupBottom(box)
    if not box then return 0 end
    return box.overlap_offset[2] + box:getSize().h
end

-- Only the header and the old or new popup's area are refreshed, so the covers below are not redrawn on the panel.
function ShelfWidget:refreshPopup()
    local old_bottom = popupBottom(self.popup_box)
    self:rebuild()
    local h = math.max(old_bottom, popupBottom(self.popup_box), self.header_h)
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = 0, w = self.width, h = h })
end

-- Covers within 10% of the frame's shape are stretched to fill it; others keep their shape, centred.
-- With no cover, a grey frame shows the title at the bottom when label_units is given.
function ShelfWidget:sourceCover(path)
    local bb = self.covers[path]
    if bb == nil then
        bb = self.library:cover(path) or false
        self.covers[path] = bb
    end
    return bb
end

--- Drops the cached covers of these books, so the next paint loads their new ones.
function ShelfWidget:forgetCovers(paths)
    for _, path in ipairs(paths) do
        if self.covers[path] then self.covers[path]:free() end
        self.covers[path] = nil
        local prefix = path .. "|"
        for key, entry in pairs(scaled_covers) do
            if key:sub(1, #prefix) == prefix then
                entry.bb:free()
                scaled_covers[key] = nil
            end
        end
    end
end

function ShelfWidget:scaledCover(path, w, h)
    local key = path .. "|" .. w .. "|" .. h
    local entry = scaled_covers[key]
    if not entry then
        local source = self:sourceCover(path)
        if not source then return nil end
        entry = { bb = scaleCover(source, w, h) }
        scaled_covers[key] = entry
    end
    cover_uses = cover_uses + 1
    entry.used = cover_uses
    evictScaledCovers()
    return entry.bb
end

-- Covers within 10% of the frame's shape are stretched to fill it; others keep their shape, centred.
-- With no cover, a grey frame shows the title at the bottom when label_units is given.
function ShelfWidget:coverImage(book, w, h, label_units)
    local inner_w, inner_h = w - 2 * self.line_w, h - 2 * self.line_w
    local bb = self:scaledCover(book.path, inner_w, inner_h)
    if not bb then
        local label = VerticalSpan:new{ width = 0 }
        if label_units then
            local pad = self:px(3)
            label = TextBoxWidget:new{ text = book.title, face = self:face(label_units),
                width = inner_w - 2 * pad, bgcolor = LIGHT, line_height = 0.05 }
            label = FrameContainer:new{ padding = pad, bordersize = 0, label }
        end
        return FrameContainer:new{ padding = 0, bordersize = self.line_w, color = BLACK, background = LIGHT,
            BottomContainer:new{ dimen = Geom:new{ w = inner_w, h = inner_h }, label } }
    end
    local image = FrameContainer:new{ padding = 0, bordersize = self.line_w, color = BLACK,
        -- is_icon skips ImageWidget's per-paint dithering; the cached cover is already dithered.
        ImageWidget:new{ image = bb, image_disposable = false, is_icon = true } }
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, image }
end

-- The cover in a frame of its own, so a hold can find where it was painted and put the book's actions on it.
function ShelfWidget:coverFrame(book, w, h, label_units)
    return FrameContainer:new{ padding = 0, bordersize = 0, self:coverImage(book, w, h, label_units) }
end

function ShelfWidget:bookAt(path)
    for _, b in ipairs(self.books) do
        if b.path == path then return b end
    end
end

function ShelfWidget:bar(width, height, percent)
    return ProgressWidget:new{
        width = width, height = height, percentage = percent or 0,
        margin_h = 0, margin_v = 0, radius = 0, bordersize = 0,
        bgcolor = LIGHT, fillcolor = BLACK,
    }
end

local function percentText(percent)
    return string.format("%d%%", math.floor((percent or 0) * 100 + 0.5))
end

local function timeLeftText(seconds)
    if seconds < 3600 then
        return string.format("%d min left", math.max(1, math.ceil(seconds / 60)))
    end
    return string.format("%d h left", math.floor(seconds / 3600 + 0.5))
end

function ShelfWidget:buildStrip()
    local book = self.current
    if not book then return nil end
    local pad_h, pad_v = self:px(10), self:px(7)
    local cover_w = self:px(34)
    local cover_h = math.floor(cover_w * 1.5)
    local percent = Library.progress(book.path)
    local right = VerticalGroup:new{ align = "right",
        TextWidget:new{ text = percentText(percent), face = self:face(10) } }
    if self.time_left then
        table.insert(right, TextWidget:new{ text = timeLeftText(self.time_left), face = self:face(10) })
    end
    local pct_w = math.max(self:px(26), right:getSize().w)
    local text_w = self.width - 2 * pad_h - cover_w - self:px(8) - pct_w - self:px(8)
    local info = VerticalGroup:new{ align = "left",
        TextWidget:new{ text = book.title, face = self:face(13), max_width = text_w },
        book.author and TextWidget:new{ text = book.author, face = self:face(10), max_width = text_w }
            or VerticalSpan:new{ width = 0 },
        VerticalSpan:new{ width = self:px(3) },
        self:bar(text_w, self:px(4), percent),
    }
    local row = HorizontalGroup:new{ align = "center",
        HorizontalSpan:new{ width = pad_h },
        self:coverImage(book, cover_w, cover_h),
        HorizontalSpan:new{ width = self:px(8) },
        info,
        HorizontalSpan:new{ width = self:px(8) },
        RightContainer:new{ dimen = Geom:new{ w = pct_w, h = cover_h }, right },
    }
    return self:tappable(
        VerticalGroup:new{ VerticalSpan:new{ width = pad_v }, row, VerticalSpan:new{ width = pad_v } },
        function() self:openBook(book) end, { book = book })
end

function ShelfWidget:rowLabel(book)
    if book.author then return book.author .. " — " .. book.title end
    return book.title
end

function ShelfWidget:buildNames(body_h)
    local row_h = self:px(24.5)
    local per_page = math.max(1, math.floor(body_h / row_h))
    self:setPaging(per_page)
    local pad = self:px(10)
    local mark_w = self:px(26)
    local text_w = self.width - 2 * pad - mark_w - self:px(8)
    local group = VerticalGroup:new{ align = "left" }
    local first = (self.page - 1) * per_page
    for i = first + 1, math.min(first + per_page, #self.list) do
        local book = self.list[i]
        local percent, finished = Library.progress(book.path)
        local mark
        if finished then
            mark = self:icon("check", 10)
        elseif percent then
            mark = TextWidget:new{ text = percentText(percent), face = self:face(10) }
        end
        local line = HorizontalGroup:new{ align = "center",
            HorizontalSpan:new{ width = pad },
            LeftContainer:new{ dimen = Geom:new{ w = text_w, h = row_h - self.line_w },
                TextWidget:new{ text = self:rowLabel(book), face = self:face(12), max_width = text_w } },
            HorizontalSpan:new{ width = self:px(8) },
            RightContainer:new{ dimen = Geom:new{ w = mark_w, h = row_h - self.line_w },
                mark or HorizontalSpan:new{ width = 0 } },
        }
        table.insert(group, self:tappable(line, function() self:openBook(book) end, { book = book }))
        table.insert(group, self:hline(LIGHT))
    end
    return group
end

function ShelfWidget:buildHero()
    local book = self.current
    if not book then return nil end
    local pad_h, pad_v, gap = self:px(10), self:px(8), self:px(12)
    local cover_w = math.floor((self.width - 2 * pad_h) * 0.25)
    local cover_h = math.floor(cover_w * 1.5)
    local text_w = self.width - 2 * pad_h - cover_w - gap
    local percent = Library.progress(book.path)
    local status = percentText(percent)
    if self.time_left then status = status .. " · " .. timeLeftText(self.time_left) end
    local info = VerticalGroup:new{ align = "left",
        TextBoxWidget:new{ text = book.title, face = self:face(16), width = text_w, line_height = 0.1,
            height = 3 * self:px(18), height_adjust = true, height_overflow_show_ellipsis = true },
        book.author and TextWidget:new{ text = book.author, face = self:face(11), max_width = text_w }
            or VerticalSpan:new{ width = 0 },
        VerticalSpan:new{ width = self:px(6) },
        self:bar(text_w, self:px(5), percent),
        VerticalSpan:new{ width = self:px(4) },
        TextWidget:new{ text = status, face = self:face(11) },
    }
    local cover = self:coverFrame(book, cover_w, cover_h, 12)
    local row = HorizontalGroup:new{ align = "center",
        HorizontalSpan:new{ width = pad_h },
        cover,
        HorizontalSpan:new{ width = gap },
        info,
    }
    return self:tappable(
        VerticalGroup:new{ VerticalSpan:new{ width = pad_v }, row, VerticalSpan:new{ width = pad_v } },
        function() self:openBook(book) end, { book = book, cover = cover })
end

-- Grid of 2:3 covers; as many rows as fit, at least min_rows (covers shrink, centred, when the screen is short).
-- label_units nil means no title on blank covers.
function ShelfWidget:buildGrid(body_h, cols, gap_h, gap_v, top_gap, label_units, min_rows)
    local pad = self:px(10)
    local line_h, line_gap = self:px(3), self:px(3)
    local cover_w = math.floor((self.width - 2 * pad - (cols - 1) * gap_h) / cols)
    local cover_h = math.floor(cover_w * 1.5)
    local cell_h = cover_h + line_gap + line_h
    local rows = math.max(1, math.floor((body_h - top_gap + gap_v) / (cell_h + gap_v)))
    if rows < min_rows then
        rows = min_rows
        cell_h = math.floor((body_h - top_gap - (rows - 1) * gap_v) / rows)
        cover_h = cell_h - line_gap - line_h
        cover_w = math.floor(cover_h / 1.5)
        pad = math.floor((self.width - cols * cover_w - (cols - 1) * gap_h) / 2)
    end
    local per_page = rows * cols
    self:setPaging(per_page)
    local grid = VerticalGroup:new{ align = "left" }
    local first = (self.page - 1) * per_page
    for r = 0, rows - 1 do
        local row = HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = pad } }
        for c = 1, cols do
            local book = self.list[first + r * cols + c]
            if not book then break end
            local percent, finished = Library.progress(book.path)
            local under = VerticalSpan:new{ width = line_h }
            if percent and percent > 0 and not finished then
                under = self:bar(cover_w, line_h, percent)
            end
            local cover = self:coverFrame(book, cover_w, cover_h, label_units)
            local cell = VerticalGroup:new{ align = "left",
                cover,
                VerticalSpan:new{ width = line_gap },
                under,
            }
            if c > 1 then table.insert(row, HorizontalSpan:new{ width = gap_h }) end
            table.insert(row, self:tappable(cell, function() self:openBook(book) end, { book = book, cover = cover }))
        end
        if #row == 1 then break end
        if r > 0 then table.insert(grid, VerticalSpan:new{ width = gap_v }) end
        table.insert(grid, row)
    end
    table.insert(grid, 1, VerticalSpan:new{ width = top_gap })
    return grid
end

-- 4 across with titles on blank covers; at least 2 rows under the hero, 3 without it.
function ShelfWidget:buildCovers(body_h)
    -- The hero brings its own bottom padding; without it the grid needs a top gap.
    local top_gap = self.current and 0 or self:px(8)
    return self:buildGrid(body_h, 4, self:px(8), self:px(6), top_gap, 8, self.current and 2 or 3)
end

-- 5 across, no text; at least 3 rows under the strip.
function ShelfWidget:buildTiles(body_h)
    return self:buildGrid(body_h, 5, self:px(6), self:px(5), self:px(6), nil, 3)
end

function ShelfWidget:setPaging(per_page)
    self.page_count = math.max(1, math.ceil(#self.list / per_page))
    self.page = math.min(math.max(1, self.page), self.page_count)
end

-- Bottom nav: one switch across the places (folders, library, apps), the current one inverted. Search and settings are not places, so they sit in the top bar.
function ShelfWidget:footerHeight()
    return self.kit:px(Kit.BUTTON + Kit.SHADOW + Kit.G)
end

function ShelfWidget:buildFooter()
    local k = self.kit
    local G = k:px(Kit.G)
    local icons = { "folder", "books", "apps" }
    local taps = {
        function() self:showFolders() end,
        function() self:showLibrary() end,
        function() self:showApps() end,
    }
    return self:kitArea(self.width, self:footerHeight(), function(bb, _, y)
        local rects = k:switch(bb, G, y, self.width - 2 * G, k:px(Kit.BUTTON), icons, self.show_folders and 1 or self.show_apps and 3 or 2)
        local list = {}
        for i, r in ipairs(rects) do list[i] = { r = r, tap = taps[i] } end
        return list
    end)
end

local function sizeText(bytes)
    if bytes >= 1024 * 1024 then return string.format("%.1f MB", bytes / (1024 * 1024)) end
    return string.format("%d KB", math.max(1, math.floor(bytes / 1024 + 0.5)))
end

-- Folders: the reader's own folders as rows (icon, name, item count or size), one page at a time; tap a folder to
-- go in, a book to open it. Back goes up a level, and from the top back to the library.
function ShelfWidget:folderTitle()
    if self.folder == self.root then return "Folders" end
    return self.folder:match("([^/]+)$") or "Folders"
end

function ShelfWidget:buildFolders(body_h)
    local k = self.kit
    local G, row_h = k:px(Kit.G), k:px(44)
    local entries = Library.listFolder(self.folder)
    local per_page = math.max(1, math.floor((body_h - G) / row_h))
    self.page_count = math.max(1, math.ceil(#entries / per_page))
    self.page = math.min(math.max(1, self.page), self.page_count)
    local first = (self.page - 1) * per_page + 1
    local last = math.min(#entries, first + per_page - 1)
    return self:kitArea(self.width, body_h, function(bb, _, y)
        local list = {}
        if #entries == 0 then
            k:text(bb, "No books here", "normal", math.floor(self.width / 2), y + math.floor(body_h / 3), "middle")
            return list
        end
        local ic, base_off = k:px(20), math.floor(row_h / 2 + k:px(Kit.SIZES.subtitle * 0.35))
        for i = first, last do
            local e = entries[i]
            local ry = y + (i - first) * row_h
            k:icon(bb, e.dir and "folder" or "book-open", G, ry + math.floor((row_h - ic) / 2), ic)
            local meta = e.dir and "" or sizeText(e.size or 0)
            local meta_w = meta ~= "" and k:text(bb, meta, "small", self.width - G, ry + base_off, "end") + G or 0
            if e.dir then k:icon(bb, "chevron-right", self.width - G - ic, ry + math.floor((row_h - ic) / 2), ic); meta_w = ic + G end
            local name = e.dir and e.name or e.name:gsub("%.kepub%.epub$", ""):gsub("%.[^.]+$", "")
            local nx = G + ic + k:px(8)
            k:text(bb, k:fit(name, "subtitle", self.width - G - meta_w - nx), "subtitle", nx, ry + base_off)
            bb:paintRect(G, ry + row_h - k.line, self.width - 2 * G, k.line, BLACK)
            local path = e.path
            list[#list + 1] = { r = { x = 0, y = ry, w = self.width, h = row_h },
                book = not e.dir and (self:bookAt(path) or { path = path, title = name }) or nil, tap = e.dir
                and function() self:openFolder(path) end
                or function() self:openBook({ path = path }) end }
        end
        return list
    end)
end

-- Search results: one row per book (title over author, progress at the right), a page at a time; tap opens, hold
-- shows the book actions. Back or a swipe east from the first page returns to the library.
function ShelfWidget:buildResults(body_h)
    local k = self.kit
    local G, row_h = k:px(Kit.G), k:px(48)
    local books = self.search.books
    local per_page = math.max(1, math.floor((body_h - G) / row_h))
    self.page_count = math.max(1, math.ceil(#books / per_page))
    self.page = math.min(math.max(1, self.page), self.page_count)
    local first = (self.page - 1) * per_page + 1
    local last = math.min(#books, first + per_page - 1)
    return self:kitArea(self.width, body_h, function(bb, _, y)
        local list = {}
        if #books == 0 then
            k:text(bb, "No books match", "normal", math.floor(self.width / 2), y + math.floor(body_h / 3), "middle")
            return list
        end
        local ic = k:px(20)
        for i = first, last do
            local book = books[i]
            local ry = y + (i - first) * row_h
            k:icon(bb, "book-open", G, ry + math.floor((row_h - ic) / 2), ic)
            local percent, finished = Library.progress(book.path)
            local meta_w = 0
            if finished then
                k:icon(bb, "check", self.width - G - ic, ry + math.floor((row_h - ic) / 2), ic)
                meta_w = ic + G
            elseif percent then
                meta_w = k:text(bb, percentText(percent), "small", self.width - G, ry + k:px(27), "end") + G
            end
            local nx = G + ic + k:px(8)
            local tw = self.width - G - meta_w - nx
            k:text(bb, k:fit(book.title or "", "subtitle", tw), "subtitle", nx, ry + k:px(22))
            if book.author then k:text(bb, k:fit(book.author, "small", tw), "small", nx, ry + k:px(38)) end
            bb:paintRect(G, ry + row_h - k.line, self.width - 2 * G, k.line, BLACK)
            list[#list + 1] = { r = { x = 0, y = ry, w = self.width, h = row_h }, book = book,
                tap = function() self:openBook(book) end }
        end
        return list
    end)
end

-- Raised app tiles, three a row.
function ShelfWidget:buildApps()
    local apps = {}
    local function add(icon, label, tap) apps[#apps + 1] = { icon, label, tap } end
    local ui = self.ui
    if ui.typewriter then add("typography", "Writer", function() ui.typewriter:open() end) end
    if ui.wordsearch then add("wordsearch", "Word search", function() ui.wordsearch:open() end) end
    if ui.minesweeper then add("bomb", "Mines", function() ui.minesweeper:open() end) end
    if ui.sudoku then add("sudoku", "Sudoku", function() ui.sudoku:open() end) end
    if ui.crossword then add("crossword", "Crossword", function() ui.crossword:open() end) end
    if ui.snake then add("snake", "Snake", function() ui.snake:open() end) end
    if ui.sleepquote then add("moon", "Sleep", function() ui.sleepquote:open() end) end
    if ui.glow then add("bulb", "Glow", function() ui.glow:open() end) end
    if ui.claudechat then add("claude", "Claude", function() ui.claudechat:open() end) end
    if ui.books then add("books-online", "Books", function() ui.books:open() end) end
    add(NetworkMgr:isWifiOn() and "wifi" or "wifi-off", "Wi-Fi", function() self:toggleWifi() end)
    add("book-download", "Send", function() self:openSend() end)
    add("history", "History", function() self:showHistory() end)
    local k = self.kit
    local G, cols = k:px(Kit.G), 3
    local tile_w = math.floor((self.width - (cols + 1) * G) / cols)
    local tile_h, step_h = k:px(84), k:px(84 + Kit.SHADOW + Kit.G)
    local rows = math.ceil(#apps / cols)
    return self:kitArea(self.width, G + rows * step_h, function(bb, _, y)
        local list = {}
        for i, a in ipairs(apps) do
            local c, r = (i - 1) % cols, math.floor((i - 1) / cols)
            local x = G + c * (tile_w + G)
            list[i] = { r = k:tile(bb, x, y + G + r * step_h, tile_w, tile_h, a[1], a[2]), tap = a[3] }
        end
        return list
    end)
end

function ShelfWidget:buildCodeBoxes()
    local key = self.send.key or "    "
    local row = HorizontalGroup:new{}
    for i = 1, 4 do
        if i > 1 then table.insert(row, HorizontalSpan:new{ width = self:px(6.4) }) end
        table.insert(row, FrameContainer:new{ padding = 0, bordersize = self:px(1.6), color = BLACK,
            CenterContainer:new{ dimen = Geom:new{ w = self:px(43), h = self:px(56) },
                TextWidget:new{ text = key:sub(i, i), face = self:face(37, SERIF_BOLD) } } })
    end
    return row
end

-- The book just received: cover, title, author and size, and an Open button.
function ShelfWidget:buildReceived()
    local got = self.send.got
    local book
    for _, b in ipairs(self.books) do
        if b.path == got.path then book = b break end
    end
    local pad, gap = self:px(8), self:px(10)
    local card_w = self:px(240)
    local open = FrameContainer:new{ padding = 0, padding_left = self:px(13), padding_right = self:px(13),
        padding_top = self:px(5), padding_bottom = self:px(5), bordersize = 0, background = BLACK,
        TextWidget:new{ text = "Open", face = self:face(13), fgcolor = WHITE } }
    local cover_w = self:px(37)
    local text_w = card_w - 2 * pad - 2 * self.line_w - cover_w - 2 * gap - open:getSize().w
    local title = book and book.title or got.path:match("[^/]*$")
    local sub = sizeText(got.size)
    if book and book.author then sub = book.author .. " · " .. sub end
    local row = HorizontalGroup:new{ align = "center",
        book and self:coverImage(book, cover_w, math.floor(cover_w * 1.5)) or HorizontalSpan:new{ width = cover_w },
        HorizontalSpan:new{ width = gap },
        VerticalGroup:new{ align = "left",
            TextBoxWidget:new{ text = title, face = self:face(13), width = text_w,
                height = 2 * self:px(18), height_adjust = true, height_overflow_show_ellipsis = true },
            VerticalSpan:new{ width = self:px(2) },
            TextWidget:new{ text = sub, face = self:face(9.6), fgcolor = GREY, max_width = text_w },
        },
        HorizontalSpan:new{ width = gap },
        open,
    }
    local card = FrameContainer:new{ padding = pad, bordersize = self.line_w, color = BLACK, row }
    if not book then return card end
    return self:tappable(card, function() self:openBook(book) end, { book = book })
end

-- bookdrop.cc, the hint, the code, a status line and, once something arrived, its card.
function ShelfWidget:buildSend()
    local send = self.send
    local group = VerticalGroup:new{ align = "center",
        VerticalSpan:new{ width = self:px(21) },
        TextWidget:new{ text = Bookdrop.host, face = self:face(24) },
        VerticalSpan:new{ width = self:px(3) },
        TextBoxWidget:new{ text = send.key and not send.got and "Scan with your phone, or open it and type this code"
                or "Open it on your phone or computer and type this code", face = self:face(10.4),
            fgcolor = GREY, width = self.width - self:px(20), alignment = "center" },
        VerticalSpan:new{ width = self:px(16) },
        self:buildCodeBoxes(),
        VerticalSpan:new{ width = self:px(18) },
    }
    -- The site fills in ?key=, so the phone lands on the upload page with the code typed. Hidden once a book's card
    -- takes the space; the phone is on the page by then.
    if send.key and not send.got then
        table.insert(group, QRWidget:new{ text = "https://" .. Bookdrop.host .. "/?key=" .. send.key,
            width = self:px(90), height = self:px(90) })
        table.insert(group, VerticalSpan:new{ width = self:px(14) })
    end
    local status = HorizontalGroup:new{ align = "center" }
    if send.icon then
        table.insert(status, self:icon(send.icon, 12))
        table.insert(status, HorizontalSpan:new{ width = self:px(5) })
    end
    table.insert(status, TextWidget:new{ text = send.status, face = self:face(12),
        max_width = self.width - self:px(40) })
    table.insert(group, status)
    if send.got then
        table.insert(group, VerticalSpan:new{ width = self:px(16) })
        table.insert(group, self:buildReceived())
        table.insert(group, VerticalSpan:new{ width = self:px(18) })
        table.insert(group, TextWidget:new{ text = "Code stays live; send another anytime", face = self:face(10.4),
            fgcolor = GREY })
    end
    return CenterContainer:new{ dimen = Geom:new{ w = self.width, h = group:getSize().h }, group }
end

-- Small, above the footer, only when there is more than one page.
function ShelfWidget:buildPageCount(h)
    local dimen = Geom:new{ w = self.width, h = h }
    if self.show_apps and not self.show_folders or self.page_count <= 1 then return VerticalSpan:new{ width = h } end
    return CenterContainer:new{ dimen = dimen,
        TextWidget:new{ text = string.format("%d / %d", self.page, self.page_count), face = self:face(9) } }
end

function ShelfWidget:rebuild()
    self.hits = {}
    local header = self:buildHeader()
    local header_hits = self.hits
    self.hits = {}
    self.header_h = header:getSize().h
    self:scheduleClock()
    local covers = self.view == "covers"
    local top = VerticalGroup:new{ align = "left", header }
    if self.show_apps or self.show_folders or self.search then
        -- No hero or strip.
    elseif covers then
        local hero = self:buildHero()
        if hero then table.insert(top, hero) end
    else
        local strip = self:buildStrip()
        if strip then
            table.insert(top, strip)
            table.insert(top, self:hline())
        end
    end
    local footer_h = self:footerHeight()
    -- Kept tight: two cover rows under the hero need all but ~2 units of the rest.
    local count_h = self:px(9)
    local body_h = self.height - top:getSize().h - footer_h - count_h
    -- The page count needs the body's paging, so the body is built first.
    local body
    if self.show_folders then
        body = self:buildFolders(body_h)
    elseif self.search then
        body = self:buildResults(body_h)
    elseif self.show_send then
        body = self:buildSend()
    elseif self.show_apps then
        body = self:buildApps()
    elseif covers then
        body = self:buildCovers(body_h)
    elseif self.view == "tiles" then
        body = self:buildTiles(body_h)
    else
        body = self:buildNames(body_h)
    end
    local footer = self:buildFooter()
    local page = FrameContainer:new{
        padding = 0, bordersize = 0, background = WHITE,
        dimen = Geom:new{ w = self.width, h = self.height },
        VerticalGroup:new{ align = "left",
            top,
            TopContainer:new{ dimen = Geom:new{ w = self.width, h = body_h }, body },
            self:buildPageCount(count_h),
            footer,
        },
    }
    self.popup_box = nil
    self.level_box = nil
    if self.level then
        self.level_box = self:buildLevel()
        page = OverlapGroup:new{ dimen = Geom:new{ w = self.width, h = self.height }, page, self.level_box }
    end
    if not self.popup then
        for _, hit in ipairs(header_hits) do table.insert(self.hits, hit) end
        self[1] = page
        return
    end
    -- While a popup is open only its rows and the header take taps; a tap anywhere else closes it.
    self.hits = {}
    self.popup_box = self:buildPopup()
    for _, hit in ipairs(header_hits) do table.insert(self.hits, hit) end
    self[1] = OverlapGroup:new{ dimen = Geom:new{ w = self.width, h = self.height }, page, self.popup_box }
end

function ShelfWidget:refresh()
    self.held = nil
    self:rebuild()
    UIManager:setDirty(self, "ui")
end

function ShelfWidget:setView(view)
    if view == self.view then return end
    self.view = view
    self.page = 1
    G_reader_settings:saveSetting("shelf_view", view)
    self:refresh()
end

function ShelfWidget:setSort(mode)
    if mode == self.sort_mode then return end
    self.sort_mode = mode
    self.page = 1
    G_reader_settings:saveSetting("shelf_sort", mode)
    Library.sort(self.list, mode)
    self:refresh()
end

function ShelfWidget:onTap(_, ges)
    if self.held then return self:tapHeld(ges) end
    for _, hit in ipairs(self.hits) do
        local d = hit.frame.dimen
        if d and d.x and ges.pos:intersectWith(d) then
            hit.callback(ges, hit.frame)
            return true
        end
    end
    if self.popup then
        self.popup = nil
        self:refreshPopup()
    end
    return true
end

function ShelfWidget:onHold(_, ges)
    if self.popup then return true end
    for _, hit in ipairs(self.hits) do
        local d = hit.frame.dimen
        if hit.book and d and d.x and ges.pos:intersectWith(d) then
            local cover = hit.cover and hit.cover.dimen
            self:holdBook(hit.book, cover or d, cover ~= nil)
            return true
        end
        if hit.hold and d and d.x and ges.pos:intersectWith(d) and hit.hold(ges) then return true end
    end
    return true
end

function ShelfWidget:paintTo(bb, x, y)
    InputContainer.paintTo(self, bb, x, y)
    if self.held then self:paintHeld(bb) end
end

-- A hold puts the book's actions on the book itself (ui-style: row actions inline, confirm in place): a cover gets a
-- 2 x 3 grid of icon buttons over it, a row (names, search, folders, strip, Send card) icon buttons at its right.
-- Delete and reset ask in the same squares. Any tap elsewhere puts the book back. Only that rect refreshes.
function ShelfWidget:holdBook(book, rect, on_cover)
    if self.held then self:dropHeld() end
    self.held = { book = book, on_cover = on_cover,
        rect = { x = rect.x, y = rect.y, w = rect.w, h = rect.h }, targets = {} }
    UIManager:setDirty(self, "fast", Geom:new{ x = self.held.rect.x, y = self.held.rect.y, w = self.held.rect.w, h = self.held.rect.h })
end

function ShelfWidget:dropHeld()
    local held = self.held
    if not held then return end
    self.held = nil
    UIManager:setDirty(self, "ui", Geom:new{ x = held.rect.x, y = held.rect.y, w = held.rect.w, h = held.rect.h })
end

-- Repaints the held book's rect after a change that keeps the actions up (finished, confirm).
function ShelfWidget:repaintHeld(mode)
    UIManager:setDirty(self, mode or "fast", Geom:new{ x = self.held.rect.x, y = self.held.rect.y, w = self.held.rect.w, h = self.held.rect.h })
end

function ShelfWidget:tapHeld(ges)
    local x, y = ges.pos.x, ges.pos.y
    for _, t in ipairs(self.held.targets) do
        if Kit.hit(t.r, x, y) then
            t.tap()
            return true
        end
    end
    if not Kit.hit(self.held.rect, x, y) then self:dropHeld() end
    return true
end

function ShelfWidget:heldActions()
    local held = self.held
    local book = held.book
    local _, finished = Library.progress(book.path)
    local opened = BookList.hasBookBeenOpened(ffiUtil.realpath(book.path) or book.path)
    local function after(fn) return function() self:dropHeld() fn() end end
    local function ask(what) return function() held.confirm = what self:repaintHeld() end end
    return {
        { icon = "info-circle", tap = after(function() self:showInfo(book) end) },
        { icon = "send", tap = after(function() self:askSendTo(book) end) },
        { icon = "check", on = finished, tap = function() self:setFinished(book, not finished) end },
        { icon = "restore", disabled = not opened, confirm = "reset", tap = opened and ask("reset") or nil },
        { icon = "trash", confirm = "delete", tap = ask("delete") },
        -- A PDF with text gets Convert to EPUB (pdfepub plugin) in the close square; a tap outside still closes.
        self:convertAction(book) or { icon = "x", cover_only = true, tap = function() self:dropHeld() end },
    }
end

function ShelfWidget:convertAction(book)
    local pdfepub = self.ui.pdfepub
    if not pdfepub or not pdfepub.canConvert(book.path) then return nil end
    return { icon = "book-download", tap = function()
        self:dropHeld()
        pdfepub:convert(book.path, function()
            self:reload()
            UIManager:setDirty(self, "ui")
        end)
    end }
end

local CONFIRM = {
    delete = { word = "Delete?", label = "Delete", icon = "trash" },
    reset = { word = "Reset?", label = "Reset", icon = "restore" },
}

function ShelfWidget:paintHeld(bb)
    local held = self.held
    local k = self.kit
    local targets = {}
    held.targets = targets
    local function add(r, tap) if tap then targets[#targets + 1] = { r = r, tap = tap } end end
    local actions = self:heldActions()
    local confirm = held.confirm and CONFIRM[held.confirm]
    local function doConfirm()
        local what = held.confirm
        self.held = nil
        if what == "delete" then self:deleteBook(held.book) else self:resetBook(held.book) end
    end
    local keep = function() held.confirm = nil self:repaintHeld() end
    local r = held.rect
    if held.on_cover then
        -- Two columns, three rows of cells; each whole cell is the hit area, its square at most the touch size.
        k:box(bb, r.x, r.y, r.w, r.h)
        local cw, ch = math.floor(r.w / 2), math.floor(r.h / 3)
        local side = math.min(k:px(Kit.TOUCH), cw - k:px(6), ch - k:px(6))
        if confirm then
            k:text(bb, k:fit(confirm.word, "subtitle", r.w - 2 * k.line), "subtitle", r.x + math.floor(r.w / 2),
                r.y + math.floor(ch / 2 + k:px(Kit.SIZES.subtitle * 0.35)), "middle")
        end
        for i, a in ipairs(actions) do
            local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
            local cell = { x = r.x + col * cw, y = r.y + row * ch, w = col == 0 and cw or r.w - cw,
                h = row < 2 and ch or r.h - 2 * ch }
            local sx, sy = cell.x + math.floor((cell.w - side) / 2), cell.y + math.floor((cell.h - side) / 2)
            if not confirm then
                k:iconButton(bb, sx, sy, side, side, a.icon, a.on, a.disabled)
                add(cell, a.tap)
            elseif a.confirm == held.confirm then
                k:iconButton(bb, sx, sy, side, side, a.icon, true)
                add(cell, doConfirm)
            elseif i == #actions then -- the last square cancels a confirm
                k:iconButton(bb, sx, sy, side, side, "x")
                add(cell, keep)
            end
        end
        return
    end
    -- A row: squares from the right edge leftwards (trash rightmost); confirm = the action word and x.
    local G = k:px(Kit.G)
    local side = math.min(k:px(Kit.TOUCH), r.h - k.line)
    local by = r.y + math.floor((r.h - k.line - side) / 2)
    -- Rows that reach near the screen's edge (names stop short of it) take the actions to the edge; a card keeps its border.
    local edge = r.x + r.w >= self.width - 2 * G and self.width or r.x + r.w - k.line
    local right = edge - G
    local left
    if confirm then
        local dw = k:textWidth(confirm.label, "subtitle") + k:px(26) + 2 * G
        left = right - side - G - dw
        bb:paintRect(left - G, r.y, edge - left + G, r.h - k.line, WHITE)
        add(k:iconButton(bb, right - side, by, side, side, "x"), keep)
        add(k:accent(bb, left, by, dw, side, confirm.label, { icon = confirm.icon }), doConfirm)
        return
    end
    local row = {}
    for _, a in ipairs(actions) do
        if not a.cover_only then row[#row + 1] = a end
    end
    left = right - #row * side - (#row - 1) * G
    bb:paintRect(left - G, r.y, edge - left + G, r.h - k.line, WHITE)
    for i, a in ipairs(row) do
        add(k:iconButton(bb, left + (i - 1) * (side + G), by, side, side, a.icon, a.on, a.disabled), a.tap)
    end
end

-- Same as the file manager's Mark as read / unread; the actions stay up, so the check flips in place.
function ShelfWidget:setFinished(book, finished)
    local status = finished and "complete" or "reading"
    local settings = DocSettings:open(book.path)
    local summary = settings:readSetting("summary") or {}
    summary.status = status
    filemanagerutil.saveSummary(settings, summary)
    BookList.setBookInfoCacheProperty(book.path, "status", status)
    local held = self.held
    self:reload(true)
    self.held = held
    -- The rect covers the cover only; the progress line under it changes too.
    UIManager:setDirty(self, "ui", Geom:new{ x = held.rect.x, y = held.rect.y, w = held.rect.w,
        h = held.rect.h + self:px(6) })
end

-- The file manager's reset without its dialog: only the reading settings go (position, highlights, status); a
-- custom cover or metadata stays.
function ShelfWidget:resetBook(book)
    local file = ffiUtil.realpath(book.path) or book.path
    DocSettings:open(file):purge(nil, { doc_settings = true })
    BookList.setBookInfoCacheProperty(file, "been_opened", false)
    ReadHistory:fileSettingsPurged(file)
    self:reload()
    UIManager:setDirty(self, "ui")
end

-- The file manager's deleteFile without its dialog: the file, its .sdr, history and collections entries.
function ShelfWidget:deleteBook(book)
    local file = ffiUtil.realpath(book.path) or book.path
    if not os.remove(file) then
        Toast.show("Could not delete " .. (book.title or file) .. ".", { timeout = 3 })
        return self:refresh()
    end
    BookList.resetBookInfoCache(file)
    DocSettings.updateLocation(file)
    ReadHistory:fileDeleted(file)
    ReadCollection:removeItem(file)
    self:reload()
    UIManager:setDirty(self, "ui")
end

-- A kit card: title, author, format and size, progress, folder.
function ShelfWidget:showInfo(book)
    local lines = { book.title or book.path:match("[^/]*$") }
    if book.author then lines[#lines + 1] = book.author end
    local ext = (book.path:match("%.kepub%.epub$") and "kepub") or book.path:match("%.([^.]+)$") or ""
    lines[#lines + 1] = ext:upper() .. " · " .. sizeText(lfs.attributes(book.path, "size") or 0)
    local percent, finished = Library.progress(book.path)
    local progress = finished and "Finished" or percent and percentText(percent) .. " read" or "Not started"
    if book == self.current and self.time_left and not finished then
        progress = progress .. " · " .. timeLeftText(self.time_left)
    end
    lines[#lines + 1] = progress
    local folder = book.path:match("^(.*)/[^/]*$") or ""
    local root = self.root or ""
    if folder:sub(1, #root) == root then folder = folder:sub(#root + 2) end
    -- Slashes get a space after them, so a deep folder wraps instead of being cut.
    lines[#lines + 1] = folder == "" and "Home folder" or folder:gsub("/", "/ ")
    lines[#lines + 1] = book.path:match("[^/]*$")
    Toast.show(table.concat(lines, "\n"))
end

-- The other reader shows the code in its own Send screen; any Wi-Fi works, bookdrop.cc relays.
function ShelfWidget:askSendTo(book, text)
    Keyboard.ask{
        title = "Send code",
        hint = "4 letters from the other reader",
        text = text,
        enter = "check",
        onSubmit = function(typed)
            local key = typed:gsub("%s", ""):upper()
            if not key:match("^%w%w%w%w$") then
                Toast.show("The code has 4 letters.", { timeout = 2 })
                return self:askSendTo(book, typed)
            end
            NetworkMgr:runWhenConnected(function() self:sendTo(book, key) end)
        end,
    }
end

-- The upload runs in a subprocess; a toast shows its progress in place and stays until the result.
function ShelfWidget:sendTo(book, key)
    local message
    local function show(text, timeout)
        if message and not message.closed then return message:set(text, timeout) end
        message = Toast.show(text, { timeout = timeout, sticky = true })
    end
    local name = book.path:match("([^/]+)$"):gsub("%.[^.]+$", "")
    local shown_tenth = -1
    show("Sending " .. name .. " to " .. key .. "…")
    Bookdrop.uploadAsync(key, book.path, function(sent, total)
        local tenth = math.floor(sent * 10 / total)
        if tenth == shown_tenth or tenth >= 10 then return end
        shown_tenth = tenth
        show(string.format("Sending %s to %s… %d%%", name, key, tenth * 10))
    end, function(ok, err)
        if ok then
            show("Sent " .. name .. " to " .. key .. ".", 3)
            return
        end
        logger.warn("shelf: bookdrop upload failed", err)
        local reason = err == "too big" and "Too big, 50 MB at most."
            or (err == 404 or err == 400) and "Code " .. key .. " not found. Check the other reader."
            or "Send failed: can't reach bookdrop.cc."
        show(reason, 4)
    end)
end

function ShelfWidget:onSwipe(_, ges)
    if self.popup then return true end
    if self:edgeSwipe(ges) then return true end
    if self.show_send then return true end
    local dir = ges.direction
    -- Left and right page through the library; past its last page the next place in the nav (Apps), and back.
    if self.show_apps then
        if dir == "east" then self:showLibrary() end
        return true
    end
    if self.search then
        if dir == "west" and self.page < self.page_count then self.page = self.page + 1
        elseif dir == "east" and self.page > 1 then self.page = self.page - 1
        elseif dir == "east" then self:closeSearch() return true
        else return true end
        self:refresh()
        return true
    end
    if self.show_folders then
        if dir == "west" and self.page < self.page_count then self.page = self.page + 1
        elseif dir == "east" and self.page > 1 then self.page = self.page - 1
        elseif dir == "west" then self:showLibrary() return true
        else return true end
        self:refresh()
        return true
    end
    if dir == "west" and self.page < self.page_count then
        self.page = self.page + 1
    elseif dir == "east" and self.page > 1 then
        self.page = self.page - 1
    elseif dir == "west" then
        self:showApps()
        return true
    elseif dir == "east" then
        self:showFolders()
        return true
    else
        return true
    end
    self:refresh()
    return true
end

-- Up or down along the left edge sets brightness, the right edge warmth, as in the reader's default gestures.
-- Same curve as KOReader's DeviceListener: a full-height swipe moves half the range.
function ShelfWidget:edgeSwipe(ges)
    local dir = ges.direction
    if not (Device:hasFrontlight() and (dir == "north" or dir == "south")) then return false end
    local edge = self.width * EDGE_RATIO
    local left, right = ges.pos.x < edge, ges.pos.x > self.width - edge
    if not (left or right) then return false end
    if right and not Device:hasNaturalLight() then return false end
    local pd = Device:getPowerDevice()
    local max = left and pd.fl_max or 100
    local x = math.min(1, (ges.distance or 1) / (self.height * 0.8))
    local delta = math.ceil(0.5 * max * x * x) * (dir == "north" and 1 or -1)
    if left then
        local value = math.max(0, math.min(max, Power.brightness() + delta))
        Power.setBrightness(value)
        pd:updateResumeFrontlightState()
        self:showLevel("sun", value / max)
    else
        local value = math.max(0, math.min(100, pd:frontlightWarmth() + delta))
        pd:setWarmth(value)
        self:showLevel("temperature", value / 100)
    end
    return true
end

-- A small icon, bar and number under the header for a moment.
function ShelfWidget:showLevel(icon, fraction)
    self.level = { icon = icon, fraction = fraction }
    UIManager:unschedule(self.level_hide)
    UIManager:scheduleIn(LEVEL_SECONDS, self.level_hide)
    self:rebuild()
    local d = self.level_box.dimen_hint
    UIManager:setDirty(self, "ui", d)
end

function ShelfWidget:hideLevel()
    if not self.level then return end
    local d = self.level_box and self.level_box.dimen_hint
    self.level = nil
    self:rebuild()
    UIManager:setDirty(self, "ui", d)
end

function ShelfWidget:buildLevel()
    local level = self.level
    local row = HorizontalGroup:new{ align = "center",
        self:icon(level.icon, 12),
        HorizontalSpan:new{ width = self:px(6) },
        self:bar(self:px(70), self:px(5), level.fraction),
        HorizontalSpan:new{ width = self:px(6) },
        RightContainer:new{ dimen = Geom:new{ w = self:px(16), h = self:px(12) },
            TextWidget:new{ text = tostring(math.floor(level.fraction * 100 + 0.5)), face = self:face(10) } },
    }
    local box = FrameContainer:new{ padding = self:px(5), padding_left = self:px(8), padding_right = self:px(8),
        bordersize = self.line_w, color = BLACK, background = WHITE, row }
    local size = box:getSize()
    local x, y = math.floor((self.width - size.w) / 2), self.header_h + self:px(6)
    box.overlap_offset = { x, y }
    box.dimen_hint = Geom:new{ x = x, y = y, w = size.w, h = size.h }
    return box
end

-- Stays open until the reader replaces the file manager, so the file manager never flashes.
function ShelfWidget:openBook(book)
    -- The reader shows itself with a full flash, which blocks ~0.6 s on the Kobo until the panel finishes; a partial "ui" is enough.
    local ReaderUI = require("apps/reader/readerui")
    local doShowReader = ReaderUI.doShowReader
    ReaderUI.doShowReader = function(...)
        ReaderUI.doShowReader = doShowReader
        doShowReader(...)
        for _, refresh in ipairs(UIManager._refresh_stack) do
            if refresh.mode == "full" then refresh.mode = "ui" end
        end
    end
    self.ui:openFile(book.path)
end

function ShelfWidget:showFolders()
    if self.show_folders then return end
    self:stopSend()
    if not self.search then self.library_page = self.page end
    self.show_apps, self.show_send, self.show_folders, self.search = false, false, true, nil
    self.folder = self.folder or self.root
    self.page = 1
    self:refresh()
end

function ShelfWidget:openFolder(path)
    self.folder = path
    self.page = 1
    self:refresh()
end

function ShelfWidget:folderUp()
    if self.folder == self.root then return self:showLibrary() end
    self.folder = self.folder:match("^(.*)/[^/]+$") or self.root
    self.page = 1
    self:refresh()
end

-- Our keyboard, then KOReader's file search over the whole library (titles and authors too where cover browser has them).
function ShelfWidget:showSearch()
    Keyboard.ask{
        learn = true,
        title = "Search books",
        hint = "Title or author",
        text = self.search and self.search.query or last_query,
        onSubmit = function(text) self:showResults(text) end,
    }
end

-- Results are matched in the library already loaded (title, author, file name), so they show at once.
function ShelfWidget:showResults(query)
    last_query = query
    self:stopSend()
    if not self.search then self.library_page = self.page end
    self.show_apps, self.show_folders = false, false
    self.search = { query = query, books = Library.search(self.books, query) }
    self.page = 1
    self:refresh()
end

function ShelfWidget:closeSearch()
    self.search = nil
    self.page = self.library_page or 1
    self:refresh()
end

function ShelfWidget:showHistory()
    self.ui.history:onShowHist()
end

function ShelfWidget:showLibrary()
    if self.search and not (self.show_apps or self.show_folders) then return self:closeSearch() end
    if not (self.show_apps or self.show_folders) then return end
    self:stopSend()
    if self.show_folders then self.page = self.library_page or 1 end
    self.show_apps, self.show_folders = false, false
    self:refresh()
end

function ShelfWidget:showApps()
    if self.show_apps and not self.show_send then return end
    self:stopSend()
    if self.search then self.page = self.library_page or 1 end
    self.show_folders, self.search = false, nil
    self.show_apps = true
    self:refresh()
end

-- Opens with the last code; polls only while this screen is open. Every network step runs in a subprocess,
-- and the status line says what is happening at each one.
function ShelfWidget:openSend()
    self.show_send = true
    self.send = { key = send_key, fetched = {}, tries = {} }
    if NetworkMgr:isConnected() then
        self.send.status, self.send.icon = send_key and "Checking for books…" or "Getting a code from bookdrop.cc…", "refresh"
        self:refresh()
        self:sendTick()
        return
    end
    self.send.status, self.send.icon = NetworkMgr:isWifiOn() and "Connecting to Wi-Fi…" or "Turning on Wi-Fi…", "wifi"
    self:refresh()
    -- KOReader's Wi-Fi start blocks for a few seconds, so the status is on the panel first.
    UIManager:forceRePaint()
    NetworkMgr:runWhenConnected(function()
        if not self.show_send then return end
        self:setSendStatus(self.send.key and "Checking for books…" or "Getting a code from bookdrop.cc…", "refresh")
        self:sendTick()
    end)
end

function ShelfWidget:stopSend()
    UIManager:unschedule(self.send_tick)
    if self.send and self.send.cancel then
        self.send.cancel()
        self.send.cancel = nil
    end
    self.show_send = false
end

function ShelfWidget:closeSend()
    self:stopSend()
    self:refresh()
end

function ShelfWidget:setSendStatus(status, icon)
    if self.send.status == status and self.send.icon == icon then return end
    self.send.status, self.send.icon = status, icon
    self:refresh()
end

function ShelfWidget:waitingStatus()
    if self.send.got then self:setSendStatus("Saved to Books", "check") return end
    self:setSendStatus("Waiting for a book…", "refresh")
end

function ShelfWidget:retrySend(status, seconds)
    self:setSendStatus(string.format("%s Retrying in %s.", status,
        seconds >= 60 and string.format("%d min", math.floor(seconds / 60)) or string.format("%d s", seconds)), "refresh")
    UIManager:scheduleIn(seconds, self.send_tick)
end

-- One poll: get a key if there is none, then fetch every file not seen yet. Reschedules itself.
function ShelfWidget:sendTick()
    UIManager:unschedule(self.send_tick)
    local send = self.send
    if not self.show_send or send.cancel then return end
    if not NetworkMgr:isConnected() then
        self:retrySend("Wi-Fi is off.", SEND_POLL_SECONDS)
        return
    end
    if not send.key then
        send.cancel = Bookdrop.generateAsync(function(key, err)
            send.cancel = nil
            if not self.show_send then return end
            if not key then
                logger.warn("shelf: bookdrop generate failed", err)
                -- Rejected attempts count against the server's limit too, so back off.
                if err == 429 then
                    self:retrySend("bookdrop.cc gave out too many codes.", SEND_RATE_LIMIT_SECONDS)
                else
                    self:retrySend("Can't reach bookdrop.cc.", SEND_POLL_SECONDS)
                end
                return
            end
            send.key, send_key = key, key
            send.fetched = {}
            send.status = nil
            self:waitingStatus()
            UIManager:scheduleIn(SEND_POLL_SECONDS, self.send_tick)
        end)
        return
    end
    send.cancel = Bookdrop.filesAsync(send.key, function(names, err)
        send.cancel = nil
        if not self.show_send then return end
        if not names then
            logger.warn("shelf: bookdrop status failed", err)
            if err == 404 then
                -- Expired; a fresh key replaces it.
                send.key, send_key = nil, nil
                self:setSendStatus("Code expired. Getting a new one…", "refresh")
                UIManager:nextTick(self.send_tick)
                return
            end
            self:retrySend("Can't reach bookdrop.cc.", SEND_POLL_SECONDS)
            return
        end
        for _, name in ipairs(names) do
            if not send.fetched[name] then
                self:receive(name)
                return
            end
        end
        self:waitingStatus()
        UIManager:scheduleIn(SEND_POLL_SECONDS, self.send_tick)
    end)
end

-- Downloads one file, then the next tick looks for more. A failed file is tried three times.
function ShelfWidget:receive(name)
    local send = self.send
    local short = name:gsub("%.[^.]+$", "")
    self:setSendStatus("Downloading " .. short .. "…", "book-download")
    local shown_kb = 0
    send.cancel = Bookdrop.downloadAsync(send.key, name, Profile.send_dir, function(bytes)
        -- One repaint per ~100 KB at most: each is a panel refresh.
        if bytes - shown_kb * 1024 < 100 * 1024 then return end
        shown_kb = math.floor(bytes / 1024)
        self:setSendStatus(string.format("Downloading %.1f MB · %s", bytes / 1048576, short), "book-download")
    end, function(path, size)
        send.cancel = nil
        if not self.show_send then return end
        if not path then
            logger.warn("shelf: bookdrop download failed", name, size)
            send.tries[name] = (send.tries[name] or 0) + 1
            if send.tries[name] >= 3 then send.fetched[name] = true end
            self:retrySend("Download of " .. short .. " failed.", SEND_POLL_SECONDS)
            return
        end
        send.fetched[name] = true
        send.got = { path = path, size = size }
        send.status = nil
        self:waitingStatus()
        self:reload()
        UIManager:setDirty(self, "ui")
        if self.extract_missing then self.extract_missing() end
        UIManager:nextTick(self.send_tick)
    end)
end

-- The icon follows the network events, so it is also right when Wi-Fi changes elsewhere.
function ShelfWidget:toggleWifi()
    if NetworkMgr:isWifiOn() then
        NetworkMgr:toggleWifiOff()
    else
        NetworkMgr:toggleWifiOn()
    end
end

function ShelfWidget:onNetworkConnected()
    self:refresh()
end

function ShelfWidget:onNetworkDisconnected()
    self:refresh()
end

function ShelfWidget:onShelfPowerChanged()
    if Power.saving() and self.show_send then self:stopSend() end
    self:refresh()
end

function ShelfWidget:onCharging()
    self:refresh()
end

function ShelfWidget:onNotCharging()
    self:refresh()
end

-- The light popup's bars follow changes made elsewhere too (auto light, gestures).
function ShelfWidget:onFrontlightStateChanged()
    if self.popup == "light" then self:refreshPopup() end
end

function ShelfWidget:showSettings()
    self.ui.menu:onShowMenu()
end

-- One tick per minute while the shelf is open, for the clock and the battery.
-- The first server check runs once Wi-Fi is up, never in power save.
function ShelfWidget:scheduleClock()
    UIManager:unschedule(self.clock_tick)
    if Clock.needsCheck() and not Power.saving() and NetworkMgr:isWifiOn() and NetworkMgr:isConnected() then
        UIManager:nextTick(function()
            Clock.check()
            if not Clock.trusted() then self:refresh() end
        end)
    end
    UIManager:scheduleIn(Clock.secondsToNextMinute(), self.clock_tick)
end

-- The rebuild schedules the next tick.
function ShelfWidget:clockTick()
    self:rebuild()
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = 0, w = self.width, h = self.header_h })
end

function ShelfWidget:onResume()
    self:refresh()
end

function ShelfWidget:onCloseWidget()
    UIManager:unschedule(self.clock_tick)
    UIManager:unschedule(self.level_hide)
    self:stopSend()
    for _, bb in pairs(self.covers) do
        if bb then bb:free() end
    end
    self.covers = {}
end

return ShelfWidget
