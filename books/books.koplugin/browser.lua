--[[--
Books: the browser, one paper Page with two modes:
- home: search field, the two shelves (Popular, Recently added) as tiles, topic buttons, recent searches and a strip
  of cached popular covers in the height that is left
- results: a page of books as a cover grid or a list; swipes or the footer chevrons turn pages, and turning past the
  last loaded page fetches the next Gutendex page. The bar's adjustments icon opens the filter page (sort, language).
Fetching and caching live in feed.lua (mixed in), net.lua and store.lua; layout rules in logic.lua.
--]]--

local UIManager = require("ui/uimanager")
local Keyboard = require("paper.keyboard")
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

local COLS = 3
local RECENT_CHARS = 24
local STRIP_COVERS = 4
local STRIP_MIN_U = 60

local Browser = Page:extend{
    is_books_browser = true,
    icon = "books-online",
    title = "Books",
    plugin = nil,
}

-- The data side lives in feed.lua; its refresh calls land on the page's diffing repaint.
for name, fn in pairs(mod("feed")) do Browser[name] = fn end

function Browser:init()
    Page.init(self)
    self.mode = "home"
    self.view = Store.get("view", "grid")
    self.lang = Store.language()
    self.sort = Store.get("sort", "popular")
    self.books, self.shown = {}, {}
    self.page = 1
    self.token = 0
    -- Kit.Input.mix copied its onSwipe onto the instance, so the page's own goes there too.
    self.onSwipe = function(_, _, ges) return self:swipe(ges) end
    self:warmHome()
end

-- Repaint after the paging is brought up to date, so cover fetches see the page that will show.
function Browser:refresh()
    if self.mode == "results" then self:paginate(self:perPage()) end
    Page.refresh(self)
end
Browser.refreshBody = Browser.refresh

-- Layout --------------------------------------------------------------------------------------------------------------

function Browser:footerH() return self.kit:px(Kit.BUTTON) end

function Browser:bodyRect()
    local k = self.kit
    local top = k:px(Kit.TOPBAR)
    return { x = 0, y = top, w = self.dimen.w, h = self.dimen.h - top - self:footerH() }
end

-- Grid cells: rows rounded to the nearest whole number, covers shortened (never below 1.2 : 1) so they fill the body.
function Browser:gridCell()
    local k = self.kit
    local G = k:px(Kit.G)
    local w = math.floor((self.dimen.w - (COLS + 1) * G) / COLS)
    local text_h = math.floor(G / 2) + 3 * k:lineHeight("small")
    local room = self:bodyRect().h - G
    local rows = math.max(1, math.floor(room / (math.floor(w * 1.5) + text_h + G) + 0.5))
    local cover_h = math.min(math.floor(w * 1.5), math.floor(room / rows) - G - text_h)
    if rows > 1 and cover_h < w * 1.2 then
        rows = rows - 1
        cover_h = math.min(math.floor(w * 1.5), math.floor(room / rows) - G - text_h)
    end
    return w, cover_h, cover_h + text_h, rows
end

function Browser:listRowH()
    local k = self.kit
    return 2 * k:lineHeight("subtitle") + k:lineHeight("small") + k:px(Kit.G)
end

function Browser:perPage()
    local k = self.kit
    local G = k:px(Kit.G)
    local body = self:bodyRect()
    if self.view == "list" then return math.max(1, math.floor(body.h / self:listRowH())) end
    local _, _, _, rows = self:gridCell()
    return COLS * rows
end

function Browser:paginate(per_page)
    self.per_page = per_page
    self.paging = Logic.paginate(#self.shown, per_page, self.page, self.next_page ~= nil)
    self.page = self.paging.page
end

-- Painting ------------------------------------------------------------------------------------------------------------

function Browser:paintTo(bb, x, y)
    if self.mode == "home" then
        self.title, self.actions = "Books", { "adjustments" }
    else
        self.title = Logic.queryLabel(self.query)
        self.actions = { "adjustments", self.view == "grid" and "list" or "layout-grid" }
    end
    Page.paintTo(self, bb, x, y)
end

function Browser:onAction(i)
    if i == 1 then self:openFilter() elseif i == 2 then self:toggleView() end
end

function Browser:paintBody(bb, top)
    if self.mode == "home" then self:paintHome(bb, top) else self:paintResults(bb) end
end

-- A cover frame: the cached picture, or the title set small inside it until the picture lands.
function Browser:paintCover(bb, book, x, y, w, h)
    local k = self.kit
    k:box(bb, x, y, w, h)
    local path = Store.cover(book.id)
    if path then
        k:image(bb, path, x + k.line, y + k.line, w - 2 * k.line, h - 2 * k.line)
        return
    end
    local pad = k:px(6)
    local lh = k:lineHeight("small")
    local lines = math.max(1, math.min(5, math.floor((h - 2 * pad) / lh)))
    local base = y + math.floor((h - lines * lh) / 2) + k:px(Kit.SIZES.small)
    k:wrap(bb, Logic.shortTitle(book.title), "small", x + pad, base, w - 2 * pad, lines, "middle")
end

-- Buttons laid out left to right, wrapping at the margin; returns the y below the last row.
function Browser:buttonRows(bb, items, y, max_rows)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local x, row = G, 1
    for _, item in ipairs(items) do
        local w = k:textWidth(item.label, "subtitle") + 2 * G
        if x > G and x + w > self.dimen.w - G then
            if max_rows and row >= max_rows then break end
            x, y, row = G, y + bh + G, row + 1
        end
        local r = k:accent(bb, x, y, w, bh, item.label, { on = item.on })
        self:target(r, item.tap)
        x = x + w + G
    end
    return y + bh + G
end

function Browser:paintHome(bb, top)
    local k = self.kit
    local G, bh = k:px(Kit.G), k:px(Kit.BUTTON)
    local W, H = self.dimen.w, self.dimen.h
    local y = top + G

    k:box(bb, G, y, W - 2 * G, bh)
    local s = k:px(20)
    k:icon(bb, "search", G + G, y + math.floor((bh - s) / 2), s)
    k:text(bb, k:fit("Search title or author", "normal", W - 5 * G - s), "normal", 3 * G + s,
        y + math.floor(bh / 2 + k:px(Kit.SIZES.normal * 0.35)))
    self:target({ x = G, y = y, w = W - 2 * G, h = bh }, function() self:askSearch() end)
    y = y + bh + G

    local tile_w = math.floor((W - 3 * G) / 2)
    local tile_h = k:px(32 + 16) + 3 * G
    for i, shelf in ipairs(Logic.SHELVES) do
        local r = k:tile(bb, G + (i - 1) * (tile_w + G), y, tile_w, tile_h, shelf.icon, shelf.label)
        self:target(r, function() self:openQuery({ sort = shelf.query.sort, shelf = shelf.id }) end)
    end
    y = y + tile_h + k:px(Kit.SHADOW) + G

    local topics = {}
    for _, topic in ipairs(Logic.TOPICS) do
        topics[#topics + 1] = { label = topic.label, tap = function() self:openQuery({ topic = topic.topic }) end }
    end
    y = self:buttonRows(bb, topics, y)

    local recent = Store.get("recent", {})
    if #recent > 0 then
        local items = {}
        for _, term in ipairs(recent) do
            items[#items + 1] = { label = Logic.cutUtf8(term, RECENT_CHARS), tap = function() self:openQuery({ search = term }) end }
        end
        y = self:buttonRows(bb, items, y, 1)
    end

    self:paintStrip(bb, y, H - G - y)
end

-- Up to four cached popular covers in the height left over; nothing when too little is left.
function Browser:paintStrip(bb, y, room)
    local k = self.kit
    local G = k:px(Kit.G)
    if room < k:px(STRIP_MIN_U) then return end
    local popular = { sort = "popular", lang = self.lang }
    local cached = Store.readPage(Logic.buildUrl(popular)) or Store.readPage(Logic.buildOpenLibraryUrl(popular))
    if not cached then return end
    local books = {}
    for _, book in ipairs(Logic.sortBooks(Logic.filterLanguage(cached.page.books, self.lang), "popular")) do
        if Store.cover(book.id) then books[#books + 1] = book end
        if #books == STRIP_COVERS then break end
    end
    if #books == 0 then return end
    local w = math.floor((self.dimen.w - (STRIP_COVERS + 1) * G) / STRIP_COVERS)
    local h = math.floor(w * 1.5)
    if h > room then h = room; w = math.floor(h / 1.5) end
    for i, book in ipairs(books) do
        local x = G + (i - 1) * (w + G)
        self:paintCover(bb, book, x, y, w, h)
        self:target({ x = x, y = y, w = w, h = h }, function() self:openDetail(book) end)
    end
end

-- The author on one small line, after a check when the book is already on the device.
function Browser:paintAuthor(bb, book, x, base, w)
    local k = self.kit
    if Store.downloadedPath(book.id) then
        local s = k:px(14)
        k:icon(bb, "check", x, base - s + k:px(2), s)
        x, w = x + s + k:px(4), w - s - k:px(4)
    end
    k:text(bb, k:fit(book.author or "", "small", w), "small", x, base)
end

function Browser:paintResults(bb)
    local k = self.kit
    local body = self:bodyRect()
    self:paginate(self:perPage())
    if #self.shown == 0 then
        self:paintEmpty(bb, body)
    elseif self.view == "list" then
        self:paintList(bb, body)
    else
        self:paintGrid(bb, body)
    end
    self:paintFooter(bb, body.y + body.h)
end

function Browser:paintEmpty(bb, body)
    local k = self.kit
    local kind = self.status and self.status.kind
    local message = "No books found."
    if self.loading then
        message = self:loadingText() or "Loading…"
    elseif kind == "error" then
        message = "Couldn't load. Tap to try again."
    elseif kind == "stopped" then
        message = "Stopped. Tap to try again."
    end
    local G = k:px(Kit.G)
    k:wrap(bb, message, "subtitle", G, body.y + math.floor(body.h / 2), body.w - 2 * G, 2, "middle")
    if self.loading then
        self:target(body, function() self:stopLoading() end)
    elseif kind == "error" or kind == "stopped" then
        self:target(body, function() self:retry() end)
    end
end

function Browser:paintGrid(bb, body)
    local k = self.kit
    local G = k:px(Kit.G)
    local w, cover_h, cell_h = self:gridCell()
    local lh = k:lineHeight("small")
    for i = self.paging.first, self.paging.last do
        local book = self.shown[i]
        local slot = i - self.paging.first
        local x = G + (slot % COLS) * (w + G)
        local y = body.y + G + math.floor(slot / COLS) * (cell_h + G)
        self:paintCover(bb, book, x, y, w, cover_h)
        local base = y + cover_h + math.floor(G / 2) + k:px(Kit.SIZES.small)
        k:wrap(bb, Logic.shortTitle(book.title), "small", x, base, w, 2)
        self:paintAuthor(bb, book, x, base + 2 * lh, w)
        self:target({ x = x, y = y, w = w, h = cell_h }, function() self:openDetail(book) end)
    end
end

function Browser:paintList(bb, body)
    local k = self.kit
    local G = k:px(Kit.G)
    local cover_h = self:listRowH() - G
    -- Rows share the body's height evenly, so the list ends at the footer with no blank band.
    local row_h = math.floor(body.h / self.per_page)
    local cover_w = math.floor(cover_h / 1.5)
    local tx = 2 * G + cover_w
    local tw = self.dimen.w - tx - G
    local slh = k:lineHeight("subtitle")
    local s = k:px(14)
    for i = self.paging.first, self.paging.last do
        local book = self.shown[i]
        local y = body.y + (i - self.paging.first) * row_h
        local pad = math.floor((row_h - cover_h) / 2)
        self:paintCover(bb, book, G, y + pad, cover_w, cover_h)
        local base = y + pad + k:px(Kit.SIZES.subtitle)
        local n = k:wrap(bb, Logic.shortTitle(book.title), "subtitle", tx, base, tw, 2)
        local meta = base + (n - 1) * slh + k:lineHeight("small")
        local right = 0
        if book.downloads then
            local count = Logic.countText(book.downloads)
            local cw = k:textWidth(count, "small")
            k:text(bb, count, "small", self.dimen.w - G - cw, meta)
            k:icon(bb, "download", self.dimen.w - G - cw - k:px(4) - s, meta - s + k:px(2), s)
            right = cw + s + 2 * G
        end
        self:paintAuthor(bb, book, tx, meta, tw - right)
        bb:paintRect(G, y + row_h - k.line, self.dimen.w - 2 * G, k.line, Kit.BLACK)
        self:target({ x = 0, y = y, w = self.dimen.w, h = row_h }, function() self:openDetail(book) end)
    end
end

-- The footer's left slot: what the network is doing, else where the list came from, then cover progress.
function Browser:statusText()
    if self.loading then return self:loadingText() end
    local kind = self.status and self.status.kind
    if kind == "error" then return "Couldn't load · tap to retry" end
    if kind == "stopped" then return "Stopped · tap to retry" end
    if kind == "offline" then return "Offline · saved copy" end
    local covers = self.cover_progress
    if covers and covers.total > 1 then return "Covers " .. covers.done .. "/" .. covers.total end
    if kind == "source" then return "via " .. (Logic.SOURCE_NAMES[self.status.source] or self.status.source) end
    return nil
end

function Browser:paintFooter(bb, y)
    local k = self.kit
    local G, W = k:px(Kit.G), self.dimen.w
    local h = self:footerH()
    bb:paintRect(0, y, W, k.line, Kit.BLACK)
    local base = y + math.floor(h / 2 + k:px(Kit.SIZES.normal * 0.35))
    local paging = self.paging
    local label = paging.page .. " / " .. paging.count .. (self.next_page and "+" or "")
    local first, last = paging.page <= 1, paging.page >= paging.count and not self.next_page
    local prev, nxt, lx = k:pager(bb, 0, y, W, h, label, first, last)
    if prev then self:target(prev, function() self:turn(-1) end) end
    if nxt then self:target(nxt, function() self:turn(1) end) end
    local side = lx - 3 * G
    local status = #self.shown > 0 and self:statusText() or nil
    if status then
        local sw = k:text(bb, k:fit(status, "small", side), "small", G, base)
        local r = { x = 0, y = y, w = sw + 2 * G, h = h }
        local kind = self.status and self.status.kind
        if self.loading then
            self:target(r, function() self:stopLoading() end)
        elseif kind == "error" or kind == "stopped" then
            self:target(r, function() self:retry() end)
        end
    end
    if self.total and #self.shown > 0 then
        k:text(bb, k:fit(self.total .. " books", "small", side), "small", W - G, base, "end")
    end
end

-- Actions -------------------------------------------------------------------------------------------------------------

function Browser:onBack() self:goBack() end

function Browser:goBack()
    if self.mode == "home" then
        self:close()
        return
    end
    self:cancelJobs()
    self.mode = "home"
    self.status = nil
    self:refresh()
    self:warmHome()
end

function Browser:swipe(ges)
    if self.mode ~= "results" then return true end
    if ges.direction == "west" then
        self:turn(1)
    elseif ges.direction == "east" then
        if self.page == 1 then self:goBack() else self:turn(-1) end
    end
    return true
end

function Browser:turn(direction)
    if self.mode ~= "results" or not self.paging then return end
    local target = self.page + direction
    if target < 1 then return end
    if target > self.paging.count then
        -- A preload already on its way turns the page when it lands.
        if self.loading then
            self.loading.advance = true
        elseif self.next_page then
            self:load(self.next_page, true)
        end
        return
    end
    self.page = target
    self:refresh()
    self:fetchCovers()
    self:preload()
end

function Browser:toggleView()
    self.view = self.view == "grid" and "list" or "grid"
    Store.set("view", self.view)
    self.page = 1
    self:refresh()
    self:fetchCovers()
end

function Browser:openFilter()
    local Filter = mod("filter")
    UIManager:show(Filter:new{ browser = self, sort = self.sort, lang = self.lang }, "ui")
end

--- From the filter page as it closes: a new language or a server-side sort refetches, a local sort reorders.
function Browser:applyFilter(sort, lang)
    if sort == self.sort and lang == self.lang then return end
    local refetch = lang ~= self.lang or Logic.serverSortKey(sort) ~= self.server_sort
    self.sort, self.lang = sort, lang
    if self.mode == "home" then
        self:refresh()
        self:warmHome()
        return
    end
    self.page = 1
    if refetch then
        self.server_sort = Logic.serverSortKey(sort)
        self:cancelJobs()
        self.source = nil
        self.books, self.shown, self.next_page = {}, {}, nil
        self:load(1)
        return
    end
    self:reshow()
    self:refresh()
    self:fetchCovers()
end

function Browser:askSearch()
    Keyboard.ask{
        learn = true,
        title = "Search books",
        hint = "Title or author",
        onSubmit = function(text)
            local term = Logic.squash(text)
            if term ~= "" then self:openQuery({ search = term }) end
        end,
    }
end

function Browser:openDetail(book)
    local Detail = mod("detail")
    UIManager:show(Detail:new{ book = book, browser = self }, "ui")
end

function Browser:onCloseWidget()
    self:cancelJobs()
    self.kit:freeImages()
    Page.onCloseWidget(self)
end

return Browser
