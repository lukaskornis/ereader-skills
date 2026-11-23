--[[--
Books: everything on disk. API response cache (JSON, fresh for a few hours, stale ones still served offline), cover cache
(JPEG, size-capped, least recently used trimmed), the download folder, and settings in G_reader_settings.
Decisions (freshness, trimming, names) come from logic.lua.
--]]--

local DataStorage = require("datastorage")
local Device = require("device")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")
local util = require("util")

-- Plugin-local modules load by path under their own key: "logic" is also the name of other plugins' modules.
local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
local function mod(name)
    local key = "books_plugin/" .. name
    if package.loaded[key] == nil then package.loaded[key] = dofile(DIR .. name .. ".lua") end
    return package.loaded[key]
end
local Logic = mod("logic")

local Store = {}

local ROOT = DataStorage:getDataDir() .. "/cache/books"
local API_DIR = ROOT .. "/api"
local COVER_DIR = ROOT .. "/covers"

function Store.init()
    util.makePath(API_DIR)
    util.makePath(COVER_DIR)
    -- Once: the failure markers from before the mirror fallback (gutenberg.org answered 503 for days, 2026-11) would
    -- keep those covers blank for an hour each; drop them so they are tried again, through the mirror.
    if not Store.get("fail_markers_cleared") then
        for name in lfs.dir(COVER_DIR) do
            if name:match("%.fail$") then os.remove(COVER_DIR .. "/" .. name) end
        end
        Store.set("fail_markers_cleared", true)
    end
end

-- Settings: plain keys under "books_", flushed when something meaningful changed.
function Store.get(key, default)
    local value = G_reader_settings:readSetting("books_" .. key)
    if value == nil then return default end
    return value
end

function Store.set(key, value)
    G_reader_settings:saveSetting("books_" .. key, value)
end

function Store.flush()
    G_reader_settings:flush()
end

--- "auto" resolves to the device language when Gutenberg has it, else "all".
function Store.language()
    local language = Store.get("language", "auto")
    if language ~= "auto" then return language end
    return Logic.languageFromLocale(G_reader_settings:readSetting("language"))
end

-- API cache ----------------------------------------------------------------------------------------------------------

function Store.apiPath(url)
    return API_DIR .. "/" .. Logic.cacheKey(url) .. ".json"
end

--- Cached page for url: { page, fresh } or nil. Stale pages come back too (fresh = false); the caller picks.
function Store.readPage(url)
    local path = Store.apiPath(url)
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" or attr.size == 0 then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local body = f:read("*a")
    f:close()
    local ok, data = pcall(rapidjson.decode, body)
    if not ok then
        os.remove(path)
        return nil
    end
    local page = Logic.parsePage(data)
    if not page then
        os.remove(path)
        return nil
    end
    return { page = page, fresh = Logic.isFresh(attr.modification, os.time()) }
end

-- Covers -------------------------------------------------------------------------------------------------------------

function Store.coverPath(id)
    return COVER_DIR .. "/" .. id .. ".jpg"
end

--- Path of the cached cover (touched, so trimming keeps what is on screen), or nil.
function Store.cover(id)
    local path = Store.coverPath(id)
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" or attr.size < 200 then return nil end
    lfs.touch(path)
    return path
end

--- Fetch jobs for books whose cover is neither cached nor recently failed.
function Store.coverJobs(books)
    local jobs, now = {}, os.time()
    for _, book in ipairs(books) do
        local path = Store.coverPath(book.id)
        local fail_path = COVER_DIR .. "/" .. book.id .. ".fail"
        local has = lfs.attributes(path, "mode") == "file"
        local fail = lfs.attributes(fail_path)
        if Logic.coverWanted(has, fail and fail.modification, now) then
            os.remove(fail_path)
            jobs[#jobs + 1] = { url = book.cover, path = path, fail_path = fail_path }
        end
    end
    return jobs
end

-- Trimming -----------------------------------------------------------------------------------------------------------

local function trimDir(dir, cap)
    local entries = {}
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            if attr and attr.mode == "file" then
                entries[#entries + 1] = { path = path, size = attr.size, used = attr.modification }
            end
        end
    end
    for _, path in ipairs(Logic.trimList(entries, cap)) do os.remove(path) end
end

function Store.trim()
    trimDir(COVER_DIR, Logic.COVER_CAP)
    trimDir(API_DIR, Logic.API_CAP)
end

-- Downloads ----------------------------------------------------------------------------------------------------------

--- Folder for downloaded books: the "books_dir" setting, else <home>/Books (Kindle: /mnt/us/documents/Books).
function Store.booksDir()
    local custom = Store.get("dir")
    if custom and custom ~= "" then return custom end
    local base
    if Device:isKindle() and lfs.attributes("/mnt/us/documents", "mode") == "directory" then
        base = "/mnt/us/documents"
    else
        base = G_reader_settings:readSetting("home_dir") or Device.home_dir or DataStorage:getDataDir()
    end
    return base .. "/Books"
end

--- Records of what this plugin downloaded: id → { path, title, author }.
function Store.downloads()
    return Store.get("downloaded", {})
end

--- Path of the downloaded file for a book, or nil when it was never downloaded or has been deleted.
function Store.downloadedPath(id)
    local record = Store.downloads()[id]
    if record and lfs.attributes(record.path, "mode") == "file" then return record.path end
    return nil
end

function Store.recordDownload(book, path)
    local all = Store.downloads()
    all[book.id] = { path = path, title = book.title, author = book.author }
    Store.set("downloaded", all)
    Store.flush()
end

function Store.forgetDownload(id)
    local all = Store.downloads()
    all[id] = nil
    Store.set("downloaded", all)
    Store.flush()
end

--- Unused name in dir for the book, "Author - Title.epub" with " (2)" suffixes.
function Store.freeName(dir, book)
    local name = Logic.fileName(book.author, book.title, "epub")
    return Logic.uniqueName(name, function(candidate)
        return lfs.attributes(dir .. "/" .. candidate, "mode") ~= nil
    end)
end

return Store
