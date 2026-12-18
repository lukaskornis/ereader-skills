--[[--
Books: the detail page for one book, a paper Page. Cover on the left; title, author, years and a stat row (downloads,
languages, size) beside it; subjects and the Gutenberg number behind a Details toggle. Download (or Open and a trash
button once saved) at the bottom. The download runs in a subprocess (net.lua), so the page stays live and a tap on the
status line or Cancel stops it. A swipe right closes the page.
--]]--

local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local Kit = require("paper.kit")
local Page = require("paper.page")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end
local Logic = mod("logic")
local Net = mod("net")
local Store = mod("store")

local TICK_EVERY = 3 -- polls between progress repaints (0.3 s each)
local COVER_SHARE = 0.35

local Detail = Page:extend{
    is_books_detail = true,
    book = nil,
    browser = nil,
}

function Detail:init()
    self.title = Logic.shortTitle(self.book.title)
    Page.init(self)
    self.onSwipe = function(_, _, ges)
        if ges.direction == "east" then self:close() end
        return true
    end
    self.expanded = false
    self.state = "idle" -- idle, waiting, downloading
    self.bytes, self.ticks = 0, 0
    self.message = nil
    self:fetchCover()
end

function Detail:path()
    return Store.downloadedPath(self.book.id)
end

function Detail:fetchCover()
    if Store.cover(self.book.id) then return end
    local jobs = Store.coverJobs({ self.book })
    if #jobs == 0 then return end
    Net.whenConnected(function()
        if self.closed then return end
        self.cover_job = Net.fetchCovers(jobs, nil, function()
            self.cover_job = nil
            if not self.closed then self:refresh() end
        end)
    end)
end

-- Painting ------------------------------------------------------------------------------------------------------------

function Detail:paintCover(bb, x, y, w, h)
    local k = self.kit
    k:box(bb, x, y, w, h)
    local path = Store.cover(self.book.id)
    if path then
        k:image(bb, path, x + k.line, y + k.line, w - 2 * k.line, h - 2 * k.line)
        return
    end
    local pad = k:px(Kit.G)
    local lh = k:lineHeight("normal")
    local lines = math.max(1, math.min(6, math.floor((h - 2 * pad) / lh)))
    k:wrap(bb, Logic.shortTitle(self.book.title), "normal", x + pad,
        y + math.floor((h - lines * lh) / 2) + k:px(Kit.SIZES.normal), w - 2 * pad, lines, "middle")
end

-- Downloads, languages and size on one small line, each in its own slot.
function Detail:paintStats(bb, x, base, w)
    local k = self.kit
    local book = self.book
    local G, s = k:px(Kit.G), k:px(14)
    local cx = x
    if book.downloads then -- Open Library records carry no download count
        k:icon(bb, "download", x, base - s + k:px(2), s)
        cx = cx + s + k:px(4)
        cx = cx + k:text(bb, Logic.countText(book.downloads), "small", cx, base) + G
    end
    if #book.languages > 0 then
        local langs = table.concat(book.languages, " ", 1, math.min(3, #book.languages)):upper()
        cx = cx + k:text(bb, langs, "small", cx, base) + G
    end
    local path = self:path()
    local size = Logic.sizeText(book.size or (path and lfs.attributes(path, "size")))
    if size and cx < x + w then k:text(bb, k:fit(size, "small", x + w - cx), "small", cx, base) end
end

function Detail:statusText()
    if self.state == "waiting" then return (self.wifi_step or "Waiting for Wi-Fi…") .. " tap to cancel" end
    if self.state == "downloading" then
        return "Downloading… " .. (Logic.sizeText(self.bytes) or "0 KB") .. " · tap to cancel"
    end
    return self.message
end

function Detail:paintBody(bb, top)
    local k = self.kit
    local book = self.book
    local G, W, H = k:px(Kit.G), self.dimen.w, self.dimen.h
    local bh = k:px(Kit.BUTTON)
    local y = top + G

    local cw = math.floor(W * COVER_SHARE)
    local ch = math.floor(cw * 1.5)
    self:paintCover(bb, G, y, cw, ch)
    local tx = 2 * G + cw
    local tw = W - tx - G
    local base = y + k:px(Kit.SIZES.subtitle)
    local n = k:wrap(bb, Logic.shortTitle(book.title), "subtitle", tx, base, tw, 4)
    base = base + (n - 1) * k:lineHeight("subtitle") + k:lineHeight("normal") + k:px(4)
    n = k:wrap(bb, book.author or "", "normal", tx, base, tw, 2)
    base = base + (n - 1) * k:lineHeight("normal")
    if book.years then
        base = base + k:lineHeight("small")
        k:text(bb, k:fit(book.years, "small", tw), "small", tx, base)
    end
    self:paintStats(bb, tx, base + k:lineHeight("small") + G, tw)
    y = y + ch + G

    -- The bottom block: status line over the buttons.
    local by = H - G - k:px(Kit.SHADOW) - bh
    local status_base = by - G
    local s = k:px(20)
    local dw = k:textWidth("Details", "subtitle") + s + k:px(6) + 2 * G
    self:target(k:accent(bb, G, y, dw, bh, "Details", { icon = self.expanded and "chevron-up" or "chevron-down" }), function()
        self.expanded = not self.expanded
        self:refresh()
    end)
    y = y + bh
    if self.expanded then
        local lines = {}
        for _, subject in ipairs(book.subjects) do lines[#lines + 1] = "· " .. subject end
        lines[#lines + 1] = "Project Gutenberg #" .. book.id
        local lh = k:lineHeight("small")
        local stop = status_base - k:lineHeight("small") - G
        for _, line in ipairs(lines) do
            if y + lh > stop then break end
            y = y + lh
            k:text(bb, k:fit(line, "small", W - 2 * G), "small", G, y)
        end
    end

    local status = self:statusText()
    if status then k:text(bb, k:fit(status, "small", W - 2 * G), "small", G, status_base) end
    local busy = self.state ~= "idle"
    if busy then
        self:target({ x = 0, y = status_base - k:lineHeight("small"), w = W, h = k:lineHeight("small") + G },
            function() self:cancel() end)
    end
    local path = self:path()
    if busy then
        self:target(k:button(bb, G, by, W - 2 * G, bh, "Cancel"), function() self:cancel() end)
    elseif path and self.removing then
        -- The trash confirms in place: Remove where Open was, x where the trash was.
        self:target(k:accent(bb, G, by, W - 3 * G - bh, bh, "Remove", { icon = "trash" }), function() self:remove(path) end)
        self:target(k:iconButton(bb, W - G - bh, by, bh, bh, "x"), function() self.removing = false end)
    elseif path then
        local r = k:button(bb, G, by, W - 3 * G - bh, bh, "Open")
        self:target(r, function() self:openBook(path) end)
        self:target(k:iconButton(bb, W - G - bh, by, bh, bh, "trash"), function() self.removing = true end)
    else
        self:target(k:button(bb, G, by, W - 2 * G, bh, "Download"), function() self:download() end)
    end
end

-- Actions -------------------------------------------------------------------------------------------------------------

function Detail:download()
    local book = self.book
    if not book.epub then
        self.message = "No EPUB for this book."
        self:refresh()
        return
    end
    local dir = Store.booksDir()
    if not util.makePath(dir) then
        self.message = "Cannot create " .. dir
        self:refresh()
        return
    end
    local path = dir .. "/" .. Store.freeName(dir, book)
    self.target_path = path
    self.state, self.bytes, self.message = "waiting", 0, nil
    self:refresh()
    Net.whenConnected(function()
        if self.closed or self.state ~= "waiting" then return end
        self.state = "downloading"
        self.job = Net.download(book.epub, path, function(bytes)
            self.bytes = bytes
            self.ticks = self.ticks + 1
            if self.ticks % TICK_EVERY == 0 and not self.closed then self:refresh() end
        end, function(ok, err)
            self.job = nil
            if self.closed then return end
            self:finish(ok, err, path)
        end)
        self:refresh()
    end, function(step)
        if self.closed or self.state ~= "waiting" then return end
        self.wifi_step = step
        self:refresh()
        UIManager:forceRePaint()
    end)
end

function Detail:finish(ok, err, path)
    self.state = "idle"
    if not ok then
        self.message = err and err:match("^http 5") and "Gutenberg is busy, try again later." or "Download failed. Try again."
        self:refresh()
        return
    end
    Store.recordDownload(self.book, path)
    self:saveCover(path)
    self.message = nil
    self:refreshFileManager()
    self:refresh()
end

--- A copy of the cover next to the book ("Author - Title.jpg") for tools that look for one.
function Detail:saveCover(book_path)
    local cover = Store.cover(self.book.id)
    if not cover then return end
    local source = io.open(cover, "rb")
    if not source then return end
    local target = io.open((book_path:gsub("%.epub$", "")) .. ".jpg", "wb")
    if target then
        target:write(source:read("*a"))
        target:close()
    end
    source:close()
end

function Detail:refreshFileManager()
    local FileManager = require("apps/filemanager/filemanager")
    local instance = FileManager.instance
    if instance and instance.file_chooser then instance.file_chooser:refreshPath() end
end

function Detail:cancel()
    if self.job then self.job.cancel() self.job = nil end
    if self.target_path then
        os.remove(self.target_path .. ".part")
        os.remove(self.target_path .. ".err")
    end
    self.state, self.message = "idle", nil
    self:refresh()
end

function Detail:remove(path)
    self.removing = false
    os.remove(path)
    os.remove((path:gsub("%.epub$", "")) .. ".jpg")
    Store.forgetDownload(self.book.id)
    self:refreshFileManager()
end

function Detail:openBook(path)
    local browser = self.browser
    self:close()
    if browser then UIManager:close(browser, "ui") end
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance:openFile(path)
    else
        require("apps/reader/readerui"):showReader(path)
    end
end

function Detail:onCloseWidget()
    if self.job then
        self.job.cancel()
        self.job = nil
        if self.target_path then
            os.remove(self.target_path .. ".part")
            os.remove(self.target_path .. ".err")
        end
    end
    if self.cover_job then self.cover_job.cancel() self.cover_job = nil end
    self.kit:freeImages()
    Page.onCloseWidget(self)
    local browser = self.browser
    if browser and not browser.closed then
        UIManager:nextTick(function() if not browser.closed then browser:refresh() end end)
    end
end

return Detail
