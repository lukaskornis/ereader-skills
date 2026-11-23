--[[--
Books: pure logic with no KOReader requires, so `luajit books/logic_test.lua` checks it on the Mac.
Everything takes already decoded tables (Gutendex JSON) and plain values.
--]]--

local Logic = {}

Logic.API = "https://gutendex.com/books"
-- Second catalogue: Open Library's search, limited to works with a Gutenberg id, so books, covers and EPUBs still
-- come from Gutenberg's files (through the mirror when gutenberg.org is down).
Logic.OL_API = "https://openlibrary.org/search.json"
Logic.OL_FIELDS = "title,author_name,id_project_gutenberg,subject,language,first_publish_year"
Logic.SOURCE_NAMES = { gutendex = "Gutendex", openlibrary = "Open Library" }
-- Official Gutenberg mirror with the same /cache/epub/ paths; tried when www.gutenberg.org fails.
Logic.MIRROR = "https://gutenberg.pglaf.org"
Logic.EPUB_URL = "https://www.gutenberg.org/cache/epub/%d/pg%d-images-3.epub"
Logic.COVER_URL = "https://www.gutenberg.org/cache/epub/%d/pg%d.cover.medium.jpg"
Logic.API_PAGE_SIZE = 32 -- Gutendex returns 32 books a page
Logic.CACHE_TTL = 6 * 3600 -- seconds an API response counts as fresh
Logic.COVER_RETRY = 3600 -- seconds before a failed cover is tried again
Logic.COVER_CAP = 40 * 1024 * 1024 -- bytes of cached covers
Logic.API_CAP = 6 * 1024 * 1024 -- bytes of cached API responses
Logic.MAX_RECENT = 8
Logic.FILENAME_MAX = 120 -- bytes, before the extension

Logic.SORTS = {
    { key = "popular", label = "Popular" },
    { key = "title", label = "Title" },
    { key = "author", label = "Author" },
    { key = "newest", label = "Newest" },
}

Logic.LANGUAGES = {
    { key = "all", label = "All" },
    { key = "en", label = "English" },
    { key = "fr", label = "Français" },
    { key = "de", label = "Deutsch" },
    { key = "es", label = "Español" },
    { key = "it", label = "Italiano" },
    { key = "pt", label = "Português" },
    { key = "nl", label = "Nederlands" },
    { key = "fi", label = "Suomi" },
    { key = "ru", label = "Русский" },
}

Logic.SHELVES = {
    { id = "popular", label = "Popular", icon = "flame", query = { sort = "popular" } },
    { id = "newest", label = "Recently added", icon = "sparkles", query = { sort = "newest" } },
}

Logic.TOPICS = {
    { label = "Fiction", topic = "fiction" },
    { label = "Science fiction", topic = "science fiction" },
    { label = "Mystery", topic = "mystery" },
    { label = "Philosophy", topic = "philosophy" },
    { label = "Poetry", topic = "poetry" },
    { label = "Children", topic = "children" },
    { label = "History", topic = "history" },
    { label = "Adventure", topic = "adventure" },
}

-- Gutendex's own sort has no title or author order, so those sort what is loaded.
local SERVER_SORT = { popular = "popular", newest = "descending" }

--- Gutendex orders only by popularity or id; every other sort reorders what is loaded of the popular listing.
function Logic.serverSortKey(sort)
    return sort == "newest" and "newest" or "popular"
end

function Logic.urlEncode(s)
    return (tostring(s):gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

--- query: { search, topic, sort, lang, page }. Parameters come out in a fixed order so URLs (and cache keys) are stable.
function Logic.buildUrl(query)
    query = query or {}
    local parts = {}
    if query.search and query.search ~= "" then parts[#parts + 1] = "search=" .. Logic.urlEncode(query.search) end
    if query.topic and query.topic ~= "" then parts[#parts + 1] = "topic=" .. Logic.urlEncode(query.topic) end
    local sort = SERVER_SORT[query.sort or "popular"]
    if sort then parts[#parts + 1] = "sort=" .. sort end
    if query.lang and query.lang ~= "" and query.lang ~= "all" then
        parts[#parts + 1] = "languages=" .. Logic.urlEncode(query.lang)
    end
    if query.page and query.page > 1 then parts[#parts + 1] = "page=" .. math.floor(query.page) end
    if #parts == 0 then return Logic.API end
    return Logic.API .. "?" .. table.concat(parts, "&")
end

-- Open Library's three-letter codes for the languages offered.
local OL_LANG = { en = "eng", fr = "fre", de = "ger", es = "spa", it = "ita", pt = "por", nl = "dut", fi = "fin", ru = "rus" }
local OL_LANG_BACK = {}
for two, three in pairs(OL_LANG) do OL_LANG_BACK[three] = two end
local OL_SORT = { popular = "readinglog", newest = "new" }

--- The same query on Open Library: only works Gutenberg has, same page size, fixed parameter order.
function Logic.buildOpenLibraryUrl(query)
    query = query or {}
    local q = {}
    if query.search and query.search ~= "" then q[#q + 1] = query.search end
    if query.topic and query.topic ~= "" then q[#q + 1] = 'subject:"' .. query.topic .. '"' end
    q[#q + 1] = "id_project_gutenberg:*"
    local lang = query.lang and OL_LANG[query.lang]
    if lang then q[#q + 1] = "language:" .. lang end
    local parts = { "q=" .. Logic.urlEncode(table.concat(q, " AND ")) }
    parts[#parts + 1] = "sort=" .. (OL_SORT[query.sort or "popular"] or OL_SORT.popular)
    parts[#parts + 1] = "fields=" .. Logic.urlEncode(Logic.OL_FIELDS)
    parts[#parts + 1] = "limit=" .. Logic.API_PAGE_SIZE
    if query.page and query.page > 1 then parts[#parts + 1] = "page=" .. math.floor(query.page) end
    return Logic.OL_API .. "?" .. table.concat(parts, "&")
end

--- The catalogue URL for a source ("gutendex" or "openlibrary").
function Logic.sourceUrl(source, query)
    if source == "openlibrary" then return Logic.buildOpenLibraryUrl(query) end
    return Logic.buildUrl(query)
end

--- The same file on the Gutenberg mirror, or nil when url is not a gutenberg.org file the mirror has.
--- /ebooks/N.epub3.images style links (redirects on the main site) map to their /cache/epub/ files.
function Logic.mirrorUrl(url)
    if type(url) ~= "string" then return nil end
    local path = url:match("^https?://www%.gutenberg%.org(/.*)$") or url:match("^https?://gutenberg%.org(/.*)$")
    if not path then return nil end
    if path:match("^/cache/epub/%d+/") then return Logic.MIRROR .. path end
    local id, kind = path:match("^/ebooks/(%d+)(%.[%w%.]+)$")
    local file = id and ({ [".epub3.images"] = "pg%s-images-3.epub", [".epub.images"] = "pg%s-images.epub",
        [".epub.noimages"] = "pg%s.epub", [".epub"] = "pg%s.epub" })[kind]
    if not file then return nil end
    return Logic.MIRROR .. "/cache/epub/" .. id .. "/" .. string.format(file, id)
end

--- "en_US" or "en-GB" → "en"; anything unknown → "all".
function Logic.languageFromLocale(locale)
    local code = type(locale) == "string" and locale:match("^(%a%a)") or nil
    if not code then return "all" end
    code = code:lower()
    for _, language in ipairs(Logic.LANGUAGES) do
        if language.key == code then return code end
    end
    return "all"
end

local function squash(s)
    return (tostring(s or ""):gsub("[%c]+", " "):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end
Logic.squash = squash

--- "Austen, Jane" → "Jane Austen"; "Doyle, Arthur Conan, Sir" → "Arthur Conan Doyle".
function Logic.displayAuthor(name)
    name = squash(name)
    local last, first = name:match("^([^,]+),%s*([^,]+)")
    if last then return first .. " " .. last end
    return name
end

function Logic.yearsText(author)
    if not author then return nil end
    local born, died = author.birth_year, author.death_year
    if born and died then return born .. "–" .. died end
    if born then return born .. "–" end
    if died then return "–" .. died end
    return nil
end

--- "Pride and Prejudice" stays; "Moby Dick; Or, The Whale" → "Moby Dick" for tight spots.
function Logic.shortTitle(title)
    local short = squash(title):match("^(.-)%s*[;:]") or squash(title)
    if short == "" then return squash(title) end
    return short
end

--- Subjects like "Austen, Jane -- Fiction" and "Fiction": the part after "--" when it is a topic, deduplicated, at most n.
function Logic.cleanSubjects(subjects, n)
    local out, seen = {}, {}
    for _, subject in ipairs(subjects or {}) do
        local parts = {}
        for part in (squash(subject) .. " -- "):gmatch("(.-) %-%- ") do parts[#parts + 1] = part end
        local topic = parts[#parts]
        if #parts == 1 then topic = parts[1] end
        local key = topic and topic:lower()
        if key and key ~= "" and not seen[key] then
            seen[key] = true
            out[#out + 1] = topic
            if n and #out >= n then break end
        end
    end
    return out
end

local EPUB_PREFERENCE = { ".epub3.images", ".epub.images", ".epub.noimages", ".epub" }

--- Best EPUB link in a Gutendex `formats` table: epub3 with images, then epub with images, then no images.
function Logic.pickEpub(formats)
    if type(formats) ~= "table" then return nil end
    local best, best_rank
    for mime, link in pairs(formats) do
        if type(link) == "string" and mime:match("^application/epub%+zip") then
            local rank = #EPUB_PREFERENCE + 1
            for i, suffix in ipairs(EPUB_PREFERENCE) do
                if link:sub(-#suffix) == suffix then rank = i break end
            end
            if not best or rank < best_rank or (rank == best_rank and link < best) then best, best_rank = link, rank end
        end
    end
    return best
end

--- One Gutendex result → a flat record. Returns nil for entries without an id or title.
function Logic.toBook(raw)
    if type(raw) ~= "table" or type(raw.id) ~= "number" or type(raw.title) ~= "string" then return nil end
    local author = raw.authors and raw.authors[1]
    local formats = raw.formats or {}
    return {
        id = raw.id,
        title = squash(raw.title),
        author = author and Logic.displayAuthor(author.name) or "Unknown",
        author_sort = author and squash(author.name):lower() or "~",
        years = Logic.yearsText(author),
        subjects = Logic.cleanSubjects(raw.subjects, 6),
        languages = raw.languages or {},
        downloads = raw.download_count or 0,
        epub = Logic.pickEpub(formats),
        cover = formats["image/jpeg"] or string.format(Logic.COVER_URL, raw.id, raw.id),
        size = raw.size,
    }
end

-- Open Library subjects are a long mixed list; keep plain topic words, not reading levels or tags.
local function olSubjects(subjects)
    local out, seen = {}, {}
    for _, subject in ipairs(subjects or {}) do
        local s = squash(subject)
        local key = s:lower()
        if s ~= "" and #s <= 40 and not s:find("[%d_,/]") and not seen[key] then
            seen[key] = true
            out[#out + 1] = s
            if #out >= 6 then break end
        end
    end
    return out
end

--- One Open Library work → the same record as toBook, keyed by its (lowest) Gutenberg id. nil without one.
function Logic.olToBook(doc)
    if type(doc) ~= "table" or type(doc.title) ~= "string" then return nil end
    local id
    for _, v in ipairs(doc.id_project_gutenberg or {}) do
        local n = tonumber(v)
        if n and (not id or n < id) then id = n end
    end
    if not id then return nil end
    local name = doc.author_name and squash(doc.author_name[1]) or nil
    local languages = {}
    for _, code in ipairs(doc.language or {}) do
        if OL_LANG_BACK[code] then languages[#languages + 1] = OL_LANG_BACK[code] end
    end
    table.sort(languages)
    local last, rest = (name or ""):match("^(.-)%s*(%S+)$")
    return {
        id = id,
        title = squash(doc.title),
        author = name or "Unknown",
        author_sort = name and (rest .. ", " .. last):lower() or "~",
        subjects = olSubjects(doc.subject),
        languages = languages,
        epub = string.format(Logic.EPUB_URL, id, id),
        cover = string.format(Logic.COVER_URL, id, id),
        source = "openlibrary",
    }
end

--- A decoded Open Library search page → { books, count, next_page }.
function Logic.parseOpenLibrary(data)
    if type(data) ~= "table" or type(data.docs) ~= "table" then return nil, "bad response" end
    local books, seen = {}, {}
    for _, doc in ipairs(data.docs) do
        local book = Logic.olToBook(doc)
        if book and not seen[book.id] then seen[book.id] = true books[#books + 1] = book end
    end
    local count = tonumber(data.numFound) or #books
    local start = tonumber(data.start) or 0
    local next_page
    if start + #data.docs < count and #data.docs > 0 then
        next_page = math.floor(start / Logic.API_PAGE_SIZE) + 2
    end
    return { books = books, count = count, next_page = next_page, source = "openlibrary" }
end

--- A decoded catalogue page (Gutendex, or Open Library's search) → { books, count, next_page, source }.
--- next_page is nil on the last page.
function Logic.parsePage(data)
    if type(data) == "table" and type(data.docs) == "table" then return Logic.parseOpenLibrary(data) end
    if type(data) ~= "table" or type(data.results) ~= "table" then return nil, "bad response" end
    local books = {}
    for _, raw in ipairs(data.results) do
        local book = Logic.toBook(raw)
        -- Entries without an EPUB cannot be downloaded here; keep them out of the grid.
        if book and book.epub then books[#books + 1] = book end
    end
    local next_page
    if type(data.next) == "string" then
        local page = data.next:match("[?&]page=(%d+)")
        next_page = page and tonumber(page) or nil
    end
    return { books = books, count = data.count or #books, next_page = next_page, source = "gutendex" }
end

-- Latin letters with accents sort next to their plain letter, not after "z".
local FOLD = {}
do
    local groups = {
        a = "àáâãäåāăą", c = "çćč", e = "èéêëēėęě", i = "ìíîïī", n = "ñńň", o = "òóôõöøō", u = "ùúûüū",
        y = "ýÿ", s = "śšß", z = "źżž", l = "ł", d = "ď",
    }
    for plain, accented in pairs(groups) do
        for ch in accented:gmatch("[\192-\255][\128-\191]*") do FOLD[ch] = plain end
    end
end

local function sortKey(title)
    local key = squash(title):lower():gsub("[\192-\255][\128-\191]*", function(ch)
        -- Latin-1 capitals (C3 80..9E) are the small letters 0x20 lower.
        local b1, b2 = ch:byte(1, 2)
        if b1 == 0xC3 and b2 and b2 >= 0x80 and b2 <= 0x9E and #ch == 2 then ch = string.char(0xC3, b2 + 32) end
        return FOLD[ch] or ch
    end)
    key = key:gsub("^[%p%s]+", "")
    return (key:gsub("^the ", ""):gsub("^an? ", ""))
end

-- Stable: ties fall back to the book's position in the input.
local function stableSort(list, less)
    local indexed = {}
    for i, book in ipairs(list) do indexed[i] = { book = book, i = i } end
    table.sort(indexed, function(a, b)
        if less(a.book, b.book) then return true end
        if less(b.book, a.book) then return false end
        return a.i < b.i
    end)
    local out = {}
    for i, item in ipairs(indexed) do out[i] = item.book end
    return out
end

--- Returns a new list sorted by mode: popular (downloads), title, author (last name first), newest (highest id).
function Logic.sortBooks(books, mode)
    local less
    if mode == "title" then
        less = function(a, b) return sortKey(a.title) < sortKey(b.title) end
    elseif mode == "author" then
        less = function(a, b) return a.author_sort < b.author_sort end
    elseif mode == "newest" then
        less = function(a, b) return a.id > b.id end
    else
        less = function(a, b) return (a.downloads or 0) > (b.downloads or 0) end
    end
    return stableSort(books, less)
end

--- Keeps books that list the language; "all" or nil keeps everything.
function Logic.filterLanguage(books, lang)
    if not lang or lang == "all" then return books end
    local out = {}
    for _, book in ipairs(books) do
        for _, code in ipairs(book.languages) do
            if code == lang then out[#out + 1] = book break end
        end
    end
    return out
end

--- Adds a page of books to a list, dropping ids already present. Returns the merged list.
function Logic.merge(existing, incoming)
    local seen, out = {}, {}
    for _, book in ipairs(existing) do seen[book.id] = true out[#out + 1] = book end
    for _, book in ipairs(incoming) do
        if not seen[book.id] then seen[book.id] = true out[#out + 1] = book end
    end
    return out
end

--- Page math for a list shown per_page at a time. `more` means the server has further pages: then only full screens
--- count, so no half-empty screen shows while the rest is still to come.
function Logic.paginate(total, per_page, page, more)
    per_page = math.max(1, per_page)
    local count = math.max(1, more and math.floor(total / per_page) or math.ceil(total / per_page))
    page = math.min(math.max(1, page), count)
    local first = (page - 1) * per_page + 1
    return {
        page = page,
        count = count,
        first = first,
        last = math.min(total, page * per_page),
        at_end = page == count,
        needs_more = page == count and more == true,
    }
end

-- Windows and macOS both reject these in names; FAT (the Kobo's storage) too.
local function cutUtf8(s, max_bytes)
    if #s <= max_bytes then return s end
    s = s:sub(1, max_bytes)
    -- Drop a partial multibyte character at the cut.
    return (s:gsub("[\192-\255][\128-\191]*$", ""))
end
Logic.cutUtf8 = cutUtf8

--- "Austen, Jane" + "Pride and Prejudice" → "Jane Austen - Pride and Prejudice.epub".
function Logic.fileName(author, title, ext)
    local function clean(s)
        s = squash(s):gsub('[<>:"/\\|%?%*]', ""):gsub("^[%s%.]+", ""):gsub("[%s%.]+$", "")
        return squash(s)
    end
    local a, t = clean(author), clean(Logic.shortTitle(title))
    if t == "" then t = "Book" end
    local base = (a ~= "" and a ~= "Unknown") and (a .. " - " .. t) or t
    base = cutUtf8(base, Logic.FILENAME_MAX):gsub("[%s%.]+$", "")
    return base .. "." .. (ext or "epub")
end

--- A name that does not exist yet: "X.epub", "X (2).epub", … `exists` is a function(name) → bool.
function Logic.uniqueName(name, exists)
    if not exists(name) then return name end
    local base, ext = name:match("^(.*)(%.[^.]+)$")
    for n = 2, 99 do
        local candidate = string.format("%s (%d)%s", base, n, ext)
        if not exists(candidate) then return candidate end
    end
    return name
end

-- FNV-1a over two seeds → 16 hex chars. Cache keys, not security.
function Logic.cacheKey(s)
    local bit = require("bit")
    local function fnv(seed)
        local h = seed
        for i = 1, #s do
            h = bit.bxor(h, s:byte(i))
            -- h * 16777619 as (h << 24) + h * 403, which stays exact in a double.
            h = bit.tobit(bit.lshift(h, 24) + h * 403)
        end
        return bit.tohex(h)
    end
    return fnv(0x811c9dc5) .. fnv(0x1b873593)
end

function Logic.isFresh(mtime, now, ttl)
    if not mtime then return false end
    return now - mtime < (ttl or Logic.CACHE_TTL)
end

--- Whether a cover must be fetched: not on disk, and no recent failure marker.
function Logic.coverWanted(has_file, fail_mtime, now)
    if has_file then return false end
    if fail_mtime and now - fail_mtime < Logic.COVER_RETRY then return false end
    return true
end

--- Which cache files to delete, oldest first, so the rest fits the cap. entries: { path, size, used }.
function Logic.trimList(entries, cap)
    local total = 0
    for _, e in ipairs(entries) do total = total + e.size end
    if total <= cap then return {} end
    local sorted = stableSort(entries, function(a, b) return a.used < b.used end)
    local doomed = {}
    for _, e in ipairs(sorted) do
        if total <= cap then break end
        doomed[#doomed + 1] = e.path
        total = total - e.size
    end
    return doomed
end

function Logic.countText(n)
    n = n or 0
    if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
    if n >= 10000 then return string.format("%dk", math.floor(n / 1000 + 0.5)) end
    if n >= 1000 then return string.format("%.1fk", n / 1000) end
    return tostring(n)
end

function Logic.sizeText(bytes)
    if not bytes or bytes <= 0 then return nil end
    if bytes >= 1048576 then return string.format("%.1f MB", bytes / 1048576) end
    return string.format("%d KB", math.max(1, math.floor(bytes / 1024 + 0.5)))
end

--- Most recent search first, no repeats (case-insensitive), at most MAX_RECENT.
function Logic.pushRecent(list, term)
    term = squash(term)
    if term == "" then return list end
    local out = { term }
    for _, old in ipairs(list or {}) do
        if old:lower() ~= term:lower() and #out < Logic.MAX_RECENT then out[#out + 1] = old end
    end
    return out
end

--- Label for the results header: search term, topic, or the shelf name.
function Logic.queryLabel(query)
    if query.search and query.search ~= "" then return "“" .. query.search .. "”" end
    for _, topic in ipairs(Logic.TOPICS) do
        if topic.topic == query.topic then return topic.label end
    end
    if query.topic then return query.topic end
    for _, shelf in ipairs(Logic.SHELVES) do
        if shelf.query.sort == query.sort then return shelf.label end
    end
    return "Books"
end

return Logic
