--[[--
Books: the detail page for one book. Large cover, title, author with years, download count and language; subjects and
the Gutenberg number sit behind a toggle. Download (or Open once saved) and Remove at the bottom. The download runs in a
subprocess (net.lua), so the page stays live and a tap cancels it.
--]]--

local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local FrameContainer = require("ui/widget/container/framecontainer")
local InfoMessage = require("ui/widget/infomessage")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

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

local WHITE, BLACK, GREY = Base.WHITE, Base.BLACK, Base.GREY
local HEADER_U = 22
local PAD_U = 8
local BUTTON_U = 30
local TICK_EVERY = 3 -- polls between progress repaints (0.3 s each)

local Detail = Base:extend{
    name = "books_detail",
    is_books_detail = true,
    book = nil,
    browser = nil,
}

function Detail:init()
    self:setup()
    self.expanded = false
    self.state = "idle" -- idle, waiting, downloading
    self.bytes, self.ticks = 0, 0
    self.message = nil
    self:rebuild()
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

-- Layout --------------------------------------------------------------------------------------------------------------

function Detail:button(label, icon, callback, primary)
    local color = primary and WHITE or BLACK
    local content = HorizontalGroup:new{ align = "center" }
    if icon then
        table.insert(content, self:icon(icon, 13, primary))
        table.insert(content, HorizontalSpan:new{ width = self:px(4) })
    end
    table.insert(content, self:text(label, 12, "bold", nil, color))
    return self:tappable(
        CenterContainer:new{ dimen = Geom:new{ w = self.button_w - 2 * self.line_w, h = self:px(BUTTON_U) - 2 * self.line_w }, content },
        callback, { bordersize = self.line_w, radius = self:px(6), background = primary and BLACK or WHITE })
end

function Detail:statLine(width)
    local book = self.book
    local row = HorizontalGroup:new{ align = "center",
        self:icon("download", 9), HorizontalSpan:new{ width = self:px(2) },
        self:text(Logic.countText(book.downloads), 9, "plain", nil, GREY),
    }
    if #book.languages > 0 then
        table.insert(row, HorizontalSpan:new{ width = self:px(8) })
        table.insert(row, self:text(table.concat(book.languages, " ", 1, math.min(3, #book.languages)):upper(), 9, "bold", nil, GREY))
    end
    local path = self:path()
    local size = Logic.sizeText(book.size or (path and lfs.attributes(path, "size")))
    if size then
        table.insert(row, HorizontalSpan:new{ width = self:px(8) })
        table.insert(row, self:text(size, 9, "plain", nil, GREY))
    end
    return row
end

function Detail:buildTop()
    local book = self.book
    local pad = self:px(PAD_U)
    local cover_w, cover_h = self:px(104), self:px(156)
    local text_w = self.width - 3 * pad - cover_w
    local info = VerticalGroup:new{ align = "left",
        self:box(Logic.shortTitle(book.title), 13, "serif_bold", text_w, 4),
        VerticalSpan:new{ width = self:px(3) },
        self:box(book.author, 10.5, "serif", text_w, 2),
    }
    if book.years then
        table.insert(info, self:text(book.years, 9, "plain", text_w, GREY))
    end
    table.insert(info, VerticalSpan:new{ width = self:px(6) })
    table.insert(info, self:statLine(text_w))
    return HorizontalGroup:new{ align = "top",
        HorizontalSpan:new{ width = pad },
        self:cover(book, cover_w, cover_h),
        HorizontalSpan:new{ width = pad },
        info,
    }
end

function Detail:buildMore()
    local pad = self:px(PAD_U)
    local inner_w = self.width - 2 * pad
    local group = VerticalGroup:new{ align = "left" }
    local toggle = HorizontalGroup:new{ align = "center",
        self:icon(self.expanded and "up" or "down", 11), HorizontalSpan:new{ width = self:px(3) },
        self:text("Details", 9.5, "plain", nil, GREY),
    }
    table.insert(group, HorizontalGroup:new{ HorizontalSpan:new{ width = pad },
        self:tappable(toggle, function() self.expanded = not self.expanded self:refresh() end,
            { pad_x = self:px(2), pad_y = self:px(4) }) })
    if not self.expanded then return group end
    local lines = {}
    for _, subject in ipairs(self.book.subjects) do lines[#lines + 1] = "· " .. subject end
    lines[#lines + 1] = "Project Gutenberg #" .. self.book.id
    for _, line in ipairs(lines) do
        table.insert(group, HorizontalGroup:new{ HorizontalSpan:new{ width = pad },
            self:box(line, 9, "plain", inner_w, 1, "left", GREY) })
    end
    return group
end

function Detail:statusText()
    if self.state == "waiting" then return "Waiting for Wi-Fi…  tap to cancel" end
    if self.state == "downloading" then
        local size = Logic.sizeText(self.bytes) or "0 KB"
        return "Downloading… " .. size .. "  tap to cancel"
    end
    return self.message
end

function Detail:buildActions()
    local pad = self:px(PAD_U)
    self.button_w = self.width - 2 * pad
    local group = VerticalGroup:new{ align = "left" }
    local status = self:statusText()
    local status_h = self:lineHeight(9)
    local status_widget = status and self:text(status, 9, "plain", self.button_w, GREY) or VerticalSpan:new{ width = status_h }
    if self.state ~= "idle" then
        status_widget = self:tappable(status_widget, function() self:cancel() end, { pad_y = self:px(2) })
    end
    table.insert(group, HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, status_widget })
    table.insert(group, VerticalSpan:new{ width = self:px(4) })
    local row = HorizontalGroup:new{ HorizontalSpan:new{ width = pad } }
    local path = self:path()
    if self.state ~= "idle" then
        table.insert(row, self:button("Cancel", "close", function() self:cancel() end, false))
    elseif path then
        local remove_w = self:px(BUTTON_U)
        self.button_w = self.width - 2 * pad - remove_w - self:px(6)
        table.insert(row, self:button("Open", "open", function() self:openBook(path) end, true))
        table.insert(row, HorizontalSpan:new{ width = self:px(6) })
        table.insert(row, self:tappable(
            CenterContainer:new{ dimen = Geom:new{ w = remove_w - 2 * self.line_w, h = self:px(BUTTON_U) - 2 * self.line_w }, self:icon("trash", 13) },
            function() self:confirmRemove(path) end, { bordersize = self.line_w, radius = self:px(6) }))
    else
        table.insert(row, self:button("Download", "download", function() self:download() end, true))
    end
    table.insert(group, row)
    table.insert(group, VerticalSpan:new{ width = self:px(10) })
    return group
end

function Detail:rebuild()
    self.hits = {}
    local hh = self:px(HEADER_U)
    local back = self:tappable(self:icon("back", 13), function() UIManager:close(self, "ui") end,
        { pad_x = self:px(3), pad_y = self:px(3) })
    local header = VerticalGroup:new{ align = "left",
        LeftContainer:new{ dimen = Geom:new{ w = self.width, h = hh },
            HorizontalGroup:new{ align = "center", HorizontalSpan:new{ width = self:px(PAD_U - 3) }, back } },
        self:hline(),
    }
    local content = VerticalGroup:new{ align = "left", header,
        VerticalSpan:new{ width = self:px(8) }, self:buildTop(),
        VerticalSpan:new{ width = self:px(6) }, self:buildMore() }
    local actions = self:buildActions()
    self.status_rect = Geom:new{ x = 0, y = self.height - actions:getSize().h, w = self.width, h = self:lineHeight(9) + self:px(8) }
    self[1] = FrameContainer:new{ padding = 0, bordersize = 0, background = WHITE,
        dimen = Geom:new{ w = self.width, h = self.height },
        OverlapGroup:new{ dimen = Geom:new{ w = self.width, h = self.height }, content,
            BottomContainer:new{ dimen = Geom:new{ w = self.width, h = self.height }, actions } } }
end

function Detail:refresh()
    self:rebuild()
    UIManager:setDirty(self, "ui")
end

-- Actions -------------------------------------------------------------------------------------------------------------

function Detail:download()
    local book = self.book
    if not book.epub then
        UIManager:show(InfoMessage:new{ text = "No EPUB for this book.", timeout = 3 })
        return
    end
    local dir = Store.booksDir()
    if not util.makePath(dir) then
        UIManager:show(InfoMessage:new{ text = "Cannot create " .. dir, timeout = 4 })
        return
    end
    local path = dir .. "/" .. Store.freeName(dir, book)
    self.target = path
    self.state, self.bytes, self.message = "waiting", 0, nil
    self:refresh()
    Net.whenConnected(function()
        if self.closed or self.state ~= "waiting" then return end
        self.state = "downloading"
        self.job = Net.download(book.epub, path, function(bytes)
            self.bytes = bytes
            self.ticks = self.ticks + 1
            if self.ticks % TICK_EVERY == 0 and not self.closed then
                self:rebuild()
                UIManager:setDirty(self, "ui", self.status_rect)
            end
        end, function(ok, err)
            self.job = nil
            if self.closed then return end
            self:finish(ok, err, path)
        end)
        self:refresh()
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
    if self.target then
        os.remove(self.target .. ".part")
        os.remove(self.target .. ".err")
    end
    self.state, self.message = "idle", nil
    self:refresh()
end

function Detail:confirmRemove(path)
    UIManager:show(ConfirmBox:new{
        text = "Remove this book from the device?",
        ok_text = "Remove",
        ok_callback = function()
            os.remove(path)
            os.remove((path:gsub("%.epub$", "")) .. ".jpg")
            Store.forgetDownload(self.book.id)
            self:refreshFileManager()
            self:refresh()
        end,
    })
end

function Detail:openBook(path)
    local browser = self.browser
    UIManager:close(self, "ui")
    if browser then UIManager:close(browser, "ui") end
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance:openFile(path)
    else
        require("apps/reader/readerui"):showReader(path)
    end
end

function Detail:onSwipe(_, ges)
    if ges.direction == "east" then UIManager:close(self, "ui") end
    return true
end

function Detail:onCloseWidget()
    self.closed = true
    if self.job then
        self.job.cancel()
        self.job = nil
        if self.target then
            os.remove(self.target .. ".part")
            os.remove(self.target .. ".err")
        end
    end
    if self.cover_job then self.cover_job.cancel() self.cover_job = nil end
    if self.browser and not self.browser.closed then self.browser:refresh() end
end

return Detail
