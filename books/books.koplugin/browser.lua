--[[--
Books: the browser screen. Two modes in one full-screen widget:
- home: search field, shelves (Popular, Recently added), a strip of cached popular covers, topic chips, recent searches
- results: a page of books as a cover grid or a list; swipe or the footer arrows turn pages, a swipe past the last
  loaded page fetches the next Gutendex page. Sort and language sit in the header.
Fetching, caching and layout decisions live in net.lua, store.lua and logic.lua.
--]]--

local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local FrameContainer = require("ui/widget/container/framecontainer")
local InputDialog = require("ui/widget/inputdialog")
local LeftContainer = require("ui/widget/container/leftcontainer")
local RightContainer = require("ui/widget/container/rightcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local TopContainer = require("ui/widget/container/topcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end
local Base = mod("kit")
local Logic = mod("logic")
local Net = mod("net")
local Store = mod("store")

local WHITE, GREY = Base.WHITE, Base.GREY

local COLS = 3
local HEADER_U = 22
local FOOTER_U = 18
local PAD_U = 8
local GAP_U = 6
local LIST_ROW_U = 38

local Browser = Base:extend{
    name = "books_browser",
    is_books_browser = true,
    plugin = nil,
}

-- The data side lives in feed.lua.
for name, fn in pairs(mod("feed")) do Browser[name] = fn end

function Browser:init()
    self:setup()
    self.mode = "home"
    self.view = Store.get("view", "grid")
    self.lang = Store.language()
    self.sort = Store.get("sort", "popular")
    self.books, self.shown = {}, {}
    self.page = 1
    self.token = 0
    self:rebuild()
    self:warmHome()
end

-- Header --------------------------------------------------------------------------------------------------------------

function Browser:headerButton(icon, callback, on)
    local button = self:tappable(
        FrameContainer:new{ padding = 0, bordersize = 0, background = on and Base.BLACK or nil, self:icon(icon, 13, on) },
        callback, { pad_x = self:px(3), pad_y = self:px(3) })
    return button
end

function Browser:langChip()
    local code = self.lang == "all" and "ALL" or self.lang:upper()
    local chip = HorizontalGroup:new{ align = "center", self:icon("globe", 12), HorizontalSpan:new{ width = self:px(2) },
        self:text(code, 9, "bold") }
    return self:tappable(chip, function() self:pickLanguage() end, { pad_x = self:px(3), pad_y = self:px(3) })
end

function Browser:buildHeader()
    local left = self:headerButton(self.mode == "home" and "close" or "back", function() self:goBack() end)
    local right = HorizontalGroup:new{ align = "center" }
    if self.mode == "results" then
        table.insert(right, self:headerButton(self.view == "grid" and "list" or "grid", function() self:toggleView() end))
        table.insert(right, self:headerButton("sort", function() self:pickSort() end))
    end
    table.insert(right, self:langChip())
    local title = self.mode == "home" and "Books" or Logic.queryLabel(self.query)
    local title_w = self.width - self:px(PAD_U) * 2 - left:getSize().w - right:getSize().w - self:px(6)
    local row = HorizontalGroup:new{ align = "center",
        HorizontalSpan:new{ width = self:px(PAD_U - 3) }, left, HorizontalSpan:new{ width = self:px(3) },
        self:text(title, 14, "serif_bold", title_w),
    }
    local hh = self:px(HEADER_U)
    local header = OverlapGroup:new{ dimen = Geom:new{ w = self.width, h = hh },
        LeftContainer:new{ dimen = Geom:new{ w = self.width, h = hh }, row },
        RightContainer:new{ dimen = Geom:new{ w = self.width, h = hh },
            HorizontalGroup:new{ right, HorizontalSpan:new{ width = self:px(PAD_U - 3) } } },
    }
    return VerticalGroup:new{ align = "left", header, self:hline() }
end

-- Home ----------------------------------------------------------------------------------------------------------------

function Browser:chip(label, callback, color)
    local inner = HorizontalGroup:new{ align = "center", self:text(label, 9.5, "plain", nil, color) }
    return self:tappable(inner, callback, {
        bordersize = self.line_w, radius = self:px(7), pad_x = self:px(6), pad_y = self:px(3.5),
    })
end

-- Rows of chips that wrap by measured width.
function Browser:chipRows(chips, width)
    local rows, row, used = VerticalGroup:new{ align = "left" }, nil, 0
    local gap = self:px(4)
    for _, chip in ipairs(chips) do
        local w = chip:getSize().w
        if not row or used + w > width then
            if row then table.insert(rows, VerticalSpan:new{ width = gap }) end
            row = HorizontalGroup:new{}
            table.insert(rows, row)
            used = 0
        end
        if used > 0 then table.insert(row, HorizontalSpan:new{ width = gap }) used = used + gap end
        table.insert(row, chip)
        used = used + w
    end
    return rows
end

function Browser:homeStrip(inner_w)
    local url = Logic.buildUrl({ sort = "popular", lang = self.lang })
    local cached = Store.readPage(url)
    if not cached then return nil end
    local gap = self:px(5)
    local cover_w = math.floor((inner_w - 3 * gap) / 4)
    local row = HorizontalGroup:new{ align = "top" }
    local count = 0
    for _, book in ipairs(Logic.sortBooks(Logic.filterLanguage(cached.page.books, self.lang), "popular")) do
        if Store.cover(book.id) then
            if count > 0 then table.insert(row, HorizontalSpan:new{ width = gap }) end
            table.insert(row, self:tappable(self:cover(book, cover_w, math.floor(cover_w * 1.5)), function() self:openDetail(book) end))
            count = count + 1
            if count == 4 then break end
        end
    end
    if count == 0 then return nil end
    return row
end

function Browser:buildHome()
    local pad = self:px(PAD_U)
    local inner_w = self.width - 2 * pad
    local body = VerticalGroup:new{ align = "left" }
    table.insert(body, VerticalSpan:new{ width = self:px(8) })
    local search_w = inner_w - 2 * self:px(8) - 2 * self.line_w
    local search = LeftContainer:new{ dimen = Geom:new{ w = search_w, h = self:px(14) },
        HorizontalGroup:new{ align = "center", self:icon("search", 12), HorizontalSpan:new{ width = self:px(5) },
            self:text("Search title or author", 10.5, "serif", search_w - self:px(20), GREY) } }
    table.insert(body, HorizontalGroup:new{ HorizontalSpan:new{ width = pad },
        self:tappable(search, function() self:askSearch() end, {
            bordersize = self.line_w, radius = self:px(12), pad_x = self:px(8), pad_y = self:px(6.5),
        }) })
    local recent = Store.get("recent", {})
    if #recent > 0 then
        local chips = {}
        for i = 1, math.min(#recent, 6) do
            local term = recent[i]
            chips[#chips + 1] = self:chip(Logic.cutUtf8(term, 24), function() self:openQuery({ search = term }) end, GREY)
        end
        table.insert(body, VerticalSpan:new{ width = self:px(6) })
        table.insert(body, HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, self:chipRows(chips, inner_w) })
    end
    table.insert(body, VerticalSpan:new{ width = self:px(8) })
    local tiles = HorizontalGroup:new{ HorizontalSpan:new{ width = pad } }
    local tile_w = math.floor((inner_w - self:px(GAP_U)) / 2)
    for i, shelf in ipairs(Logic.SHELVES) do
        if i > 1 then table.insert(tiles, HorizontalSpan:new{ width = self:px(GAP_U) }) end
        local content = CenterContainer:new{ dimen = Geom:new{ w = tile_w - 2 * self.line_w, h = self:px(34) },
            HorizontalGroup:new{ align = "center", self:icon(shelf.icon, 15), HorizontalSpan:new{ width = self:px(5) },
                self:text(shelf.label, 11.5, "serif_bold") } }
        table.insert(tiles, self:tappable(content, function() self:openQuery({ sort = shelf.query.sort, shelf = shelf.id }) end,
            { bordersize = self.line_w, radius = self:px(5) }))
    end
    table.insert(body, tiles)
    local strip = self:homeStrip(inner_w)
    if strip then
        table.insert(body, VerticalSpan:new{ width = self:px(8) })
        table.insert(body, HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, strip })
    end
    table.insert(body, VerticalSpan:new{ width = self:px(10) })
    local chips = {}
    for _, topic in ipairs(Logic.TOPICS) do
        chips[#chips + 1] = self:chip(topic.label, function() self:openQuery({ topic = topic.topic }) end)
    end
    table.insert(body, HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, self:chipRows(chips, inner_w) })
    return body
end

-- Results -------------------------------------------------------------------------------------------------------------

function Browser:authorLine(book, width)
    local line = HorizontalGroup:new{ align = "center" }
    local used = 0
    if Store.downloadedPath(book.id) then
        local check = self:icon("check", 7.5)
        table.insert(line, check)
        table.insert(line, HorizontalSpan:new{ width = self:px(1.5) })
        used = check:getSize().w + self:px(1.5)
    end
    table.insert(line, self:text(book.author, 7.5, "plain", width - used, GREY))
    return line
end

function Browser:gridCell(book, cell_w, cover_h)
    local group = VerticalGroup:new{ align = "left",
        self:cover(book, cell_w, cover_h),
        VerticalSpan:new{ width = self:px(2.5) },
        self:box(Logic.shortTitle(book.title), 8, "serif", cell_w, 2),
        self:authorLine(book, cell_w),
    }
    return self:tappable(group, function() self:openDetail(book) end)
end

function Browser:listRow(book, row_w)
    local pad = self:px(PAD_U)
    local cover_h = self:px(LIST_ROW_U - 5)
    local cover_w = math.floor(cover_h / 1.5)
    local text_w = row_w - 2 * pad - cover_w - self:px(6)
    local count = HorizontalGroup:new{ align = "center", self:icon("download", 7.5), HorizontalSpan:new{ width = self:px(1.5) },
        self:text(Logic.countText(book.downloads), 7.5, "plain", nil, GREY) }
    local count_w = count:getSize().w
    local meta = HorizontalGroup:new{ align = "center",
        self:authorLine(book, text_w - count_w - self:px(4)),
    }
    meta = OverlapGroup:new{ dimen = Geom:new{ w = text_w, h = self:lineHeight(7.5) },
        meta,
        HorizontalGroup:new{ HorizontalSpan:new{ width = text_w - count_w }, count },
    }
    local row = HorizontalGroup:new{ align = "center",
        HorizontalSpan:new{ width = pad },
        self:cover(book, cover_w, cover_h),
        HorizontalSpan:new{ width = self:px(6) },
        VerticalGroup:new{ align = "left",
            self:box(Logic.shortTitle(book.title), 9, "serif_bold", text_w, 2),
            VerticalSpan:new{ width = self:px(1) },
            meta,
        },
    }
    local cell = CenterContainer:new{ dimen = Geom:new{ w = row_w, h = self:px(LIST_ROW_U) }, row }
    return VerticalGroup:new{ align = "left", self:tappable(cell, function() self:openDetail(book) end), self:hline(Base.GREY) }
end

function Browser:emptyBody(body_h)
    local message
    if self.status and self.status.kind == "loading" then message = "Loading…"
    elseif self.status and self.status.kind == "error" then message = "Couldn't load.\nTap to try again."
    else message = "No books found." end
    local box = self:box(message, 10.5, "serif", self.width - 2 * self:px(PAD_U), 2, "center", GREY)
    local body = CenterContainer:new{ dimen = Geom:new{ w = self.width, h = body_h }, box }
    if self.status and self.status.kind == "error" then return self:tappable(body, function() self:retry() end) end
    return body
end

function Browser:buildBody(body_h)
    if #self.shown == 0 then
        self.paging = Logic.paginate(0, 1, 1, false)
        return self:emptyBody(body_h)
    end
    local pad, gap = self:px(PAD_U), self:px(GAP_U)
    if self.view == "list" then
        local per_page = math.max(1, math.floor(body_h / self:px(LIST_ROW_U)))
        self:paginate(per_page)
        local group = VerticalGroup:new{ align = "left" }
        for i = self.paging.first, self.paging.last do table.insert(group, self:listRow(self.shown[i], self.width)) end
        return group
    end
    local cell_w = math.floor((self.width - 2 * pad - (COLS - 1) * gap) / COLS)
    local cover_h = math.floor(cell_w * 1.5)
    local cell_h = cover_h + self:px(2.5) + self:lineHeight(8, "NotoSerif-Regular.ttf") * 2 + self:lineHeight(7.5)
    local rows = math.max(1, math.floor((body_h + gap) / (cell_h + gap)))
    self:paginate(rows * COLS)
    local group = VerticalGroup:new{ align = "left", VerticalSpan:new{ width = self:px(5) } }
    local i = self.paging.first
    for r = 1, rows do
        if i > self.paging.last then break end
        local row = HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = pad } }
        for c = 1, COLS do
            if i <= self.paging.last then
                if c > 1 then table.insert(row, HorizontalSpan:new{ width = gap }) end
                table.insert(row, self:gridCell(self.shown[i], cell_w, cover_h))
                i = i + 1
            end
        end
        if r > 1 then table.insert(group, VerticalSpan:new{ width = gap }) end
        table.insert(group, row)
    end
    return group
end

function Browser:paginate(per_page)
    self.per_page = per_page
    self.paging = Logic.paginate(#self.shown, per_page, self.page, self.next_page ~= nil)
    self.page = self.paging.page
end

function Browser:statusText()
    local s = self.status
    if not s then return nil end
    if s.kind == "loading" then return "Loading…" end
    if s.kind == "offline" then return "Offline · saved copy" end
    if s.kind == "error" then return "Couldn't load · tap to retry" end
    return nil
end

function Browser:buildFooter()
    local h = self:px(FOOTER_U)
    local paging = self.paging or Logic.paginate(0, 1, 1, false)
    local status = self:statusText()
    local left = status and self:text(status, 8, "plain", self:px(110), GREY) or HorizontalSpan:new{ width = 0 }
    if self.status and self.status.kind == "error" then left = self:tappable(left, function() self:retry() end, { pad_y = self:px(3) }) end
    local label = paging.page .. " / " .. paging.count .. (self.next_page and "+" or "")
    local nav = HorizontalGroup:new{ align = "center",
        self:tappable(self:icon("back", 11), function() self:turn(-1) end, { pad_x = self:px(6), pad_y = self:px(3) }),
        self:text(label, 9.5, "plain"),
        self:tappable(self:icon("next", 11), function() self:turn(1) end, { pad_x = self:px(6), pad_y = self:px(3) }),
    }
    local total = self.total and #self.shown > 0 and (self.total .. " books") or ""
    local right = self:text(total, 8, "plain", self:px(60), GREY)
    local row = OverlapGroup:new{ dimen = Geom:new{ w = self.width, h = h },
        CenterContainer:new{ dimen = Geom:new{ w = self.width, h = h }, nav },
        LeftContainer:new{ dimen = Geom:new{ w = self.width, h = h },
            HorizontalGroup:new{ HorizontalSpan:new{ width = self:px(PAD_U) }, left } },
        RightContainer:new{ dimen = Geom:new{ w = self.width, h = h },
            HorizontalGroup:new{ right, HorizontalSpan:new{ width = self:px(PAD_U) } } },
    }
    return VerticalGroup:new{ align = "left", self:hline(), row }
end

-- Build and paint -----------------------------------------------------------------------------------------------------

function Browser:rebuild()
    self.hits = {}
    local header = self:buildHeader()
    local header_h = header:getSize().h
    local body, footer
    if self.mode == "home" then
        body = self:buildHome()
        footer = VerticalSpan:new{ width = 0 }
        self.body_rect = Geom:new{ x = 0, y = header_h, w = self.width, h = self.height - header_h }
        self[1] = FrameContainer:new{ padding = 0, bordersize = 0, background = WHITE, width = self.width, height = self.height,
            dimen = Geom:new{ w = self.width, h = self.height }, VerticalGroup:new{ align = "left", header, body } }
        return
    end
    local body_h = self.height - header_h - self:px(FOOTER_U) - self.line_w
    body = self:buildBody(body_h)
    footer = self:buildFooter() -- paging is known now
    self.body_rect = Geom:new{ x = 0, y = header_h, w = self.width, h = body_h }
    self[1] = FrameContainer:new{ padding = 0, bordersize = 0, background = WHITE, width = self.width, height = self.height,
        dimen = Geom:new{ w = self.width, h = self.height },
        VerticalGroup:new{ align = "left", header, TopContainer:new{ dimen = Geom:new{ w = self.width, h = body_h }, body }, footer } }
end

function Browser:refresh()
    self:rebuild()
    UIManager:setDirty(self, "ui")
end

function Browser:refreshBody()
    self:rebuild()
    UIManager:setDirty(self, "ui", self.body_rect)
end

-- Actions -------------------------------------------------------------------------------------------------------------

function Browser:goBack()
    if self.mode == "home" then
        UIManager:close(self, "ui")
        return
    end
    self:cancelJobs()
    self.mode = "home"
    self.status = nil
    self:refresh()
    self:warmHome()
end

function Browser:turn(direction)
    if self.mode ~= "results" or not self.paging then return end
    local target = self.page + direction
    if target < 1 then return end
    if target > self.paging.count then
        if self.next_page and not (self.status and self.status.kind == "loading") then
            self:load(self.next_page, true)
        end
        return
    end
    self.page = target
    self:refresh()
    self:fetchCovers()
end

function Browser:onSwipe(_, ges)
    if self.mode ~= "results" then return true end
    if ges.direction == "west" then self:turn(1)
    elseif ges.direction == "east" then self:turn(-1) end
    return true
end

function Browser:toggleView()
    self.view = self.view == "grid" and "list" or "grid"
    Store.set("view", self.view)
    self.page = 1
    self:refresh()
    self:fetchCovers()
end

function Browser:radioDialog(title, options, current, on_pick)
    local dialog
    local buttons = {}
    for _, option in ipairs(options) do
        buttons[#buttons + 1] = { {
            text = (option.key == current and "✓  " or "     ") .. option.label,
            callback = function()
                UIManager:close(dialog)
                on_pick(option.key)
            end,
        } }
    end
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

function Browser:pickSort()
    self:radioDialog("Sort by", Logic.SORTS, self.sort, function(key)
        if key == self.sort then return end
        self.sort = key
        Store.set("sort", key)
        self.page = 1
        if Logic.serverSortKey(key) ~= self.server_sort then
            self.server_sort = Logic.serverSortKey(key)
            self:cancelJobs()
            self.books, self.shown, self.next_page = {}, {}, nil
            self:load(1)
            return
        end
        self:reshow()
        self:refresh()
        self:fetchCovers()
    end)
end

function Browser:pickLanguage()
    self:radioDialog("Language", Logic.LANGUAGES, self.lang, function(key)
        if key == self.lang then return end
        self.lang = key
        Store.set("language", key)
        Store.flush()
        if self.mode == "home" then
            self:refresh()
            self:warmHome()
            return
        end
        self.page = 1
        self:cancelJobs()
        self.books, self.shown, self.next_page = {}, {}, nil
        self:load(1)
    end)
end

function Browser:askSearch()
    local input
    local function go()
        local term = Logic.squash(input:getInputText())
        if term == "" then return end
        UIManager:close(input)
        self:openQuery({ search = term })
    end
    input = InputDialog:new{
        title = "Search books",
        input_hint = "Title or author",
        buttons = { {
            { text = "Cancel", id = "close", callback = function() UIManager:close(input) end },
            { text = "Search", is_enter_default = true, callback = go },
        } },
    }
    UIManager:show(input)
    input:onShowKeyboard()
end

function Browser:openDetail(book)
    local Detail = mod("detail")
    UIManager:show(Detail:new{ book = book, browser = self }, "ui")
end

function Browser:onCloseWidget()
    self.closed = true
    self:cancelJobs()
end

return Browser
