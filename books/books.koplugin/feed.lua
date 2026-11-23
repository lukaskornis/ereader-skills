--[[--
Books: the browser's data side, mixed into Browser (browser.lua): which books are loaded, loading a Gutendex page from the
cache or the network, fetching covers for what is on screen, and quietly warming the home strip. A newer request
bumps self.token, so late answers from older ones are dropped.
--]]--

local UIManager = require("ui/uimanager")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end
local Logic = mod("logic")
local Net = mod("net")
local Store = mod("store")

local Feed = {}

-- Data ----------------------------------------------------------------------------------------------------------------

function Feed:reshow()
    self.shown = Logic.sortBooks(Logic.filterLanguage(self.books, self.lang), self.sort)
end

function Feed:setStatus(kind)
    self.status = kind and { kind = kind } or nil
end

function Feed:cancelJobs()
    self.token = self.token + 1
    if self.job then self.job.cancel() self.job = nil end
    if self.cover_job then self.cover_job.cancel() self.cover_job = nil end
end

function Feed:queryFor(page)
    return { search = self.query.search, topic = self.query.topic, sort = self.sort, lang = self.lang, page = page }
end

function Feed:openQuery(query)
    self:cancelJobs()
    self.mode = "results"
    self.query = query
    self.books, self.shown, self.next_page, self.total = {}, {}, nil, nil
    self.page = 1
    if query.sort then self.sort = query.sort else self.sort = Store.get("sort", "popular") end
    self.server_sort = Logic.serverSortKey(self.sort)
    if query.search then
        Store.set("recent", Logic.pushRecent(Store.get("recent", {}), query.search))
        Store.flush()
    end
    self:load(1)
end

--- Page n of the current query: from a fresh cache at once, else over the network (stale copy when offline).
function Feed:load(page_no, advance)
    local url = Logic.buildUrl(self:queryFor(page_no))
    local cached = Store.readPage(url)
    if cached and cached.fresh then
        self:applyPage(cached.page, page_no, advance)
        return
    end
    if cached and not Net.isConnected() then
        self:applyPage(cached.page, page_no, advance, "offline")
        return
    end
    self.token = self.token + 1
    local token = self.token
    self:setStatus("loading")
    self:refresh()
    Net.whenConnected(function()
        if token ~= self.token or self.closed then return end
        self.job = Net.fetchPage(url, Store.apiPath(url), function(ok)
            if token ~= self.token or self.closed then return end
            self.job = nil
            local fetched = ok and Store.readPage(url)
            if fetched then
                self:applyPage(fetched.page, page_no, advance)
            elseif cached then
                self:applyPage(cached.page, page_no, advance, "offline")
            else
                self.retry_page = page_no
                self:setStatus("error")
                self:refresh()
            end
        end)
    end)
end

function Feed:retry()
    self:load(self.retry_page or 1)
end

function Feed:applyPage(page, page_no, advance, status)
    if page_no == 1 then self.books = Logic.merge({}, page.books) else self.books = Logic.merge(self.books, page.books) end
    self.next_page, self.total = page.next_page, page.count
    self.loaded_page = page_no
    self:setStatus(status)
    self:reshow()
    if advance then self.page = self.page + 1 end
    self:refresh()
    self:fetchCovers()
end

--- Covers for the page on screen and the next one; the screen repaints as they land.
function Feed:fetchCovers()
    if self.cover_job then self.cover_job.cancel() self.cover_job = nil end
    if self.mode ~= "results" or not self.paging then return end
    local wanted = {}
    local first = self.paging.first
    local last = math.min(#self.shown, self.paging.last + self.per_page)
    for i = first, last do wanted[#wanted + 1] = self.shown[i] end
    local jobs = Store.coverJobs(wanted)
    if #jobs == 0 then return end
    local token = self.token
    local function paintNew()
        if token ~= self.token or self.closed or self.mode ~= "results" then return end
        for i = self.paging.first, self.paging.last do
            local book = self.shown[i]
            if book and not self.painted_covers[book.id] and Store.cover(book.id) then
                self.painted_covers[book.id] = true
                self.cover_dirty = true
            end
        end
        if self.cover_dirty then
            self.cover_dirty = false
            self:refreshBody()
        end
    end
    self.painted_covers = self.painted_covers or {}
    Net.whenConnected(function()
        if token ~= self.token or self.closed then return end
        self.cover_job = Net.fetchCovers(jobs, paintNew, function()
            self.cover_job = nil
            paintNew()
            Store.trim()
        end)
    end)
end

--- With Wi-Fi up and no fresh Popular page, quietly fetch it so the home strip has covers next time.
function Feed:warmHome()
    if not Net.isConnected() then return end
    local url = Logic.buildUrl({ sort = "popular", lang = self.lang })
    local cached = Store.readPage(url)
    if cached and cached.fresh then return end
    local token = self.token
    self.job = Net.fetchPage(url, Store.apiPath(url), function(ok)
        self.job = nil
        if token ~= self.token or self.closed or not ok then return end
        local fetched = Store.readPage(url)
        if not fetched then return end
        local top = Logic.sortBooks(Logic.filterLanguage(fetched.page.books, self.lang), "popular")
        local list = {}
        for i = 1, math.min(4, #top) do list[i] = top[i] end
        local jobs = Store.coverJobs(list)
        if #jobs == 0 then
            if self.mode == "home" then self:refresh() end
            return
        end
        self.cover_job = Net.fetchCovers(jobs, nil, function()
            self.cover_job = nil
            if token == self.token and self.mode == "home" and not self.closed then self:refresh() end
        end)
    end)
end

return Feed
