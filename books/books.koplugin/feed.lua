--[[--
Books: the browser's data side, mixed into Browser (browser.lua): which books are loaded, loading a Gutendex page from the
cache or the network, fetching covers for what is on screen, and quietly warming the home strip. A newer request
bumps self.token, so late answers from older ones are dropped.
--]]--

local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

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

local SOURCES = { "gutendex", "openlibrary" }
local RACE_S = 8 -- seconds the first catalogue gets before the second one is asked too
-- Sources that lost a race this session: next time both are asked at once.
local slow = {}

-- Data ----------------------------------------------------------------------------------------------------------------

function Feed:reshow()
    self.shown = Logic.sortBooks(Logic.filterLanguage(self.books, self.lang), self.sort)
end

function Feed:setStatus(kind, source)
    self.status = kind and { kind = kind, source = source } or nil
end

function Feed:cancelLoading()
    self.load_token = (self.load_token or 0) + 1
    local loading = self.loading
    self.loading, self.loading_shown = nil, nil
    if not loading then return end
    if loading.race then UIManager:unschedule(loading.race) end
    for _, j in pairs(loading.jobs) do
        if j.job then j.job.cancel() end
    end
end

function Feed:cancelJobs()
    self.token = self.token + 1
    if self.job then self.job.cancel() self.job = nil end
    if self.cover_job then self.cover_job.cancel() self.cover_job = nil end
    self.cover_progress = nil
    self:cancelLoading()
end

function Feed:queryFor(page)
    return { search = self.query.search, topic = self.query.topic, sort = self.sort, lang = self.lang, page = page }
end

function Feed:openQuery(query)
    self:cancelJobs()
    self.mode = "results"
    self.query = query
    self.books, self.shown, self.next_page, self.total = {}, {}, nil, nil
    self.source = nil
    self.page = 1
    if query.sort then self.sort = query.sort else self.sort = Store.get("sort", "popular") end
    self.server_sort = Logic.serverSortKey(self.sort)
    if query.search then
        Store.set("recent", Logic.pushRecent(Store.get("recent", {}), query.search))
        Store.flush()
    end
    self:load(1)
end

-- Catalogues in the order tried. A query keeps the one its first page came from, so its pages line up.
function Feed:sources()
    if self.source then return { self.source } end
    return SOURCES
end

--- Page n of the current query: from a fresh cache (any source) at once, else over the network. The first source
--- gets RACE_S seconds; then the second one starts too, and whichever answers first is shown. A source that fails
--- hands over at once. Stale copies are shown when offline or when every source failed.
--- advance turns to the next screen when the page lands; quiet is a preload (the screen keeps its content).
function Feed:load(page_no, advance)
    local sources = self:sources()
    local stale
    for _, source in ipairs(sources) do
        local cached = Store.readPage(Logic.sourceUrl(source, self:queryFor(page_no)))
        if cached and cached.fresh then
            self.source = source
            self:applyPage(cached.page, page_no, advance)
            return
        end
        stale = stale or (cached and { page = cached.page, source = source })
    end
    if stale and not Net.isConnected() then
        self.source = stale.source
        self:applyPage(stale.page, page_no, advance, "offline")
        return
    end
    self:cancelLoading()
    local token = self.load_token
    local loading = { page_no = page_no, advance = advance, started = os.time(), jobs = {}, order = sources,
        wifi = not Net.isConnected() }
    self.loading = loading
    self:setStatus("loading")
    self:refresh()

    local function running()
        for _, j in pairs(loading.jobs) do
            if j.job then return true end
        end
        return false
    end
    local start
    local function finish(source, ok)
        if token ~= self.load_token or self.closed then return end
        loading.jobs[source].job = nil
        local fetched = ok and Store.readPage(Logic.sourceUrl(source, self:queryFor(page_no)))
        if fetched then
            if source ~= sources[1] then slow[sources[1]] = true end
            self:cancelLoading()
            self.source = source
            self:applyPage(fetched.page, page_no, loading.advance, source ~= "gutendex" and "source" or nil, source)
            return
        end
        loading.jobs[source].failed = true
        local backup = sources[2]
        if backup and not loading.jobs[backup] then
            start(backup)
            return
        end
        if running() then
            self:loadingTick()
            return
        end
        self:cancelLoading()
        if stale then
            self.source = stale.source
            self:applyPage(stale.page, page_no, loading.advance, "offline")
            return
        end
        self.retry_page = page_no
        self:setStatus("error")
        self:refresh()
    end
    start = function(source)
        if loading.race then UIManager:unschedule(loading.race) loading.race = nil end
        local url = Logic.sourceUrl(source, self:queryFor(page_no))
        local j = { phase = "connect", bytes = 0 }
        loading.jobs[source] = j
        j.job = Net.fetchPage(url, Store.apiPath(url), function(ok) finish(source, ok) end, function(phase, bytes)
            j.phase, j.bytes = phase, bytes
            self:loadingTick()
        end)
        self:loadingTick()
    end
    Net.whenConnected(function()
        if token ~= self.load_token or self.closed then return end
        loading.wifi = false
        loading.started = os.time()
        start(sources[1])
        local backup = sources[2]
        if not backup then return end
        if slow[sources[1]] then
            start(backup)
            return
        end
        loading.race = function()
            loading.race = nil
            if token == self.load_token and not self.closed and not loading.jobs[backup] then start(backup) end
        end
        UIManager:scheduleIn(RACE_S, loading.race)
    end, function(step)
        -- KOReader's Wi-Fi steps in the footer while this load waits for them.
        if token ~= self.load_token or self.closed or not loading.wifi then return end
        loading.wifi = step or true
        self:loadingTick()
        UIManager:forceRePaint()
    end)
end

--- Where the current load is, in words: Wi-Fi, connecting, waiting (seconds), the second source, bytes received.
function Feed:loadingText()
    local loading = self.loading
    if not loading then return nil end
    if loading.wifi then return loading.wifi == true and "Waiting for Wi-Fi…" or loading.wifi end
    local name = function(source) return Logic.SOURCE_NAMES[source] or source end
    for _, source in ipairs(loading.order) do
        local j = loading.jobs[source]
        if j and j.job and j.bytes > 0 then
            return "Receiving from " .. name(source) .. " · " .. (Logic.sizeText(j.bytes) or "1 KB")
        end
    end
    local seconds = os.time() - loading.started
    local first, backup = loading.order[1], loading.order[2]
    local main = loading.jobs[first]
    if backup and loading.jobs[backup] then
        local why = main and main.failed and "unreachable" or (slow[first] and "slow today" or "slow")
        return name(first) .. " " .. why .. " · trying " .. name(backup) .. " · " .. seconds .. " s"
    end
    if not main or main.phase == "connect" then
        return "Connecting to " .. name(first) .. "…" .. (seconds >= 3 and " " .. seconds .. " s" or "")
    end
    return "Waiting for " .. name(first) .. " · " .. seconds .. " s"
end

-- Repaints only when the words changed (about once a second while waiting); the page's diff refreshes just them.
function Feed:loadingTick()
    local text = self:loadingText()
    if text == self.loading_shown then return end
    self.loading_shown = text
    self:refresh()
end

--- Tap while loading: stop, keep what is shown, offer a retry.
function Feed:stopLoading()
    if not self.loading then return end
    self.retry_page = self.loading.page_no
    self:cancelLoading()
    self:setStatus("stopped")
    self:refresh()
end

function Feed:retry()
    self:load(self.retry_page or 1)
end

--- With the next screen not full yet and more on the server, fetch the next catalogue page in the background, so a
--- turn shows it at once.
function Feed:preload()
    if self.mode ~= "results" or self.loading or not self.next_page or not self.paging then return end
    if self.status and (self.status.kind == "error" or self.status.kind == "stopped") then return end
    if self.page < self.paging.count - 1 then return end
    self:load(self.next_page)
end

function Feed:applyPage(page, page_no, advance, status, source)
    if page_no == 1 then self.books = Logic.merge({}, page.books) else self.books = Logic.merge(self.books, page.books) end
    self.next_page, self.total = page.next_page, page.count
    self.loaded_page = page_no
    if status == nil and self.source and self.source ~= "gutendex" then status = "source" end
    self:setStatus(status, source or self.source)
    self:reshow()
    if advance then self.page = self.page + 1 end
    self:refresh()
    self:fetchCovers()
    self:preload()
end

--- Covers for the page on screen and the next one; the screen repaints as they land.
function Feed:fetchCovers()
    if self.cover_job then self.cover_job.cancel() self.cover_job = nil end
    self.cover_progress = nil
    if self.mode ~= "results" or not self.paging then return end
    local wanted = {}
    local first = self.paging.first
    local last = math.min(#self.shown, self.paging.last + self.per_page)
    for i = first, last do wanted[#wanted + 1] = self.shown[i] end
    local jobs = Store.coverJobs(wanted)
    if #jobs == 0 then return end
    local token = self.token
    local progress = { done = 0, total = #jobs }
    self.cover_progress = progress
    local function paintNew()
        if token ~= self.token or self.closed or self.mode ~= "results" then return end
        local done = 0
        for _, job in ipairs(jobs) do
            if lfs.attributes(job.path, "mode") == "file" or lfs.attributes(job.fail_path, "mode") == "file" then
                done = done + 1
            end
        end
        if done ~= progress.done then
            progress.done = done
            self.cover_dirty = true
        end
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
            if self.cover_progress == progress then
                self.cover_progress = nil
                if token == self.token and not self.closed and self.mode == "results" then self:refreshBody() end
            end
            Store.trim()
        end)
    end)
end

--- With Wi-Fi up and no fresh Popular page, quietly fetch it so the home strip has covers next time.
function Feed:warmHome()
    if not Net.isConnected() then return end
    local url = Logic.sourceUrl(slow.gutendex and "openlibrary" or "gutendex", { sort = "popular", lang = self.lang })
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
