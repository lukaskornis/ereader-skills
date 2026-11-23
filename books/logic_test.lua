-- Mac-side checks for the Books logic: `luajit books/logic_test.lua`. Uses books/fixtures/search_page1.json.
local dir = arg[0]:match("(.*/)") or "./"
package.path = dir .. "books.koplugin/?.lua;" .. package.path
local Logic = require("logic")

local fails = 0
local function check(ok, msg)
    if not ok then fails = fails + 1 print("FAIL " .. msg) end
end

-- Tiny JSON decoder: the device has rapidjson, the Mac has nothing.
local function decode(s)
    local pos = 1
    local function ws() pos = s:find("%S", pos) or #s + 1 end
    local value
    local function str()
        local out = {}
        pos = pos + 1
        while true do
            local c = s:sub(pos, pos)
            if c == '"' then pos = pos + 1 break end
            if c == "\\" then
                local e = s:sub(pos + 1, pos + 1)
                local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ["/"] = "/", ["\\"] = "\\", ['"'] = '"' }
                if e == "u" then
                    local cp = tonumber(s:sub(pos + 2, pos + 5), 16)
                    out[#out + 1] = cp < 128 and string.char(cp) or cp < 2048
                        and string.char(192 + math.floor(cp / 64), 128 + cp % 64)
                        or string.char(224 + math.floor(cp / 4096), 128 + math.floor(cp / 64) % 64, 128 + cp % 64)
                    pos = pos + 6
                else
                    out[#out + 1] = map[e] pos = pos + 2
                end
            else
                out[#out + 1] = c pos = pos + 1
            end
        end
        return table.concat(out)
    end
    function value()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            local t = {}
            pos = pos + 1 ws()
            if s:sub(pos, pos) == "}" then pos = pos + 1 return t end
            while true do
                ws() local k = str() ws() pos = pos + 1
                t[k] = value() ws()
                local d = s:sub(pos, pos) pos = pos + 1
                if d == "}" then return t end
            end
        elseif c == "[" then
            local t = {}
            pos = pos + 1 ws()
            if s:sub(pos, pos) == "]" then pos = pos + 1 return t end
            while true do
                t[#t + 1] = value() ws()
                local d = s:sub(pos, pos) pos = pos + 1
                if d == "]" then return t end
            end
        elseif c == '"' then return str()
        elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4 return true
        elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5 return false
        elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4 return nil
        end
        local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
        pos = pos + #num
        return tonumber(num)
    end
    return value()
end

local f = assert(io.open(dir .. "fixtures/search_page1.json", "rb"))
local data = decode(f:read("*a"))
f:close()

local page = assert(Logic.parsePage(data))

-- Entries without an EPUB are dropped, every other record is complete and cleaned.
check(#page.books == #data.results - 1, "only the entry without an epub is dropped")
check(page.next_page == 2, "next page number comes from the next link")
check(page.count == data.count, "total count kept")
local ids = {}
for _, b in ipairs(page.books) do
    ids[b.id] = b
    check(b.epub and b.epub:match("%.epub"), b.id .. " has an epub link")
    check(not b.title:find("[%c]"), b.id .. " title has no control characters")
    check(b.title == b.title:gsub("%s%s+", " "), b.id .. " title spaces collapsed")
    check(b.cover and b.cover:match("^https://"), b.id .. " has a cover link")
    check(#b.author > 0, b.id .. " has an author text")
    local name = Logic.fileName(b.author, b.title, "epub")
    check(not name:find('[<>:"/\\|%?%*%c]'), b.id .. " filename has no illegal characters: " .. name)
    check(name:match("%.epub$") and #name <= Logic.FILENAME_MAX + 5, b.id .. " filename length")
end
check(not ids[100], "book without epub is absent")
check(ids[2701].epub:match("epub%.images$"), "epub.images beats the legacy noimages link")
check(ids[1342].epub:match("epub3%.images$"), "epub3.images preferred")
check(ids[1000].author == "Unknown" and ids[1000].author_sort == "~", "anonymous book handled")
check(ids[1000].cover:match("pg1000%.cover%.medium%.jpg$"), "missing cover link falls back to the standard url")

-- Sorting: a permutation, ordered by the mode's key, stable, input untouched.
for _, mode in ipairs({ "popular", "title", "author", "newest" }) do
    local before = {}
    for i, b in ipairs(page.books) do before[i] = b.id end
    local sorted = Logic.sortBooks(page.books, mode)
    check(#sorted == #page.books, mode .. " keeps every book")
    for i, b in ipairs(page.books) do check(before[i] == b.id, mode .. " leaves the input alone") end
    local seen = {}
    for _, b in ipairs(sorted) do seen[b.id] = true end
    for id in pairs(ids) do check(seen[id], mode .. " keeps " .. id) end
    for i = 2, #sorted do
        local a, b = sorted[i - 1], sorted[i]
        if mode == "popular" then check(a.downloads >= b.downloads, "popular order") end
        if mode == "newest" then check(a.id > b.id, "newest order") end
        if mode == "author" then check(a.author_sort <= b.author_sort, "author order") end
    end
end
local by_title = Logic.sortBooks(page.books, "title")
local order = {}
for _, b in ipairs(by_title) do order[#order + 1] = b.id end
-- Golden: leading articles ignored, accents and punctuation do not jump the queue.
check(table.concat(order, ",") == "1000,69000,5200,158,76000,2701,1342,161",
    "golden title order (articles ignored, accents folded), got " .. table.concat(order, ","))

-- Language filter keeps only books that list it; "all" is a no-op.
local de = Logic.filterLanguage(page.books, "de")
check(#de == 1 and de[1].id == 5200, "german filter")
check(#Logic.filterLanguage(page.books, "all") == #page.books, "all keeps everything")
for _, b in ipairs(Logic.filterLanguage(page.books, "fr")) do check(b.id == 1000, "multi-language book matches fr") end

-- Merge never duplicates and keeps order.
local merged = Logic.merge(page.books, Logic.merge(page.books, page.books))
check(#merged == #page.books, "merge drops repeats")

-- Pagination invariants over many sizes.
for total = 0, 40 do
    for per = 1, 9 do
        local seen = 0
        local count = Logic.paginate(total, per, 1).count
        for p = 1, count do
            local g = Logic.paginate(total, per, p, false)
            check(g.page == p, "page kept")
            if total > 0 then
                check(g.first <= g.last, "slice not empty " .. total .. "/" .. per .. "/" .. p)
                seen = seen + (g.last - g.first + 1)
            end
        end
        check(seen == total, "pages cover every book " .. total .. "/" .. per)
        check(Logic.paginate(total, per, 999).page == count, "page clamps high")
        check(Logic.paginate(total, per, -3).page == 1, "page clamps low")
        check(Logic.paginate(total, per, count, true).needs_more, "last page asks for more when the server has more")
        local more = Logic.paginate(total, per, 1, true)
        check(not more.needs_more or more.count == 1, "first page of many does not")
        -- With more to come, every screen shown is full: no half-empty screen before the next fetch.
        for p = 1, more.count do
            local g = Logic.paginate(total, per, p, true)
            check(total < per or g.last - g.first + 1 == per, "full screens while more is to come")
        end
    end
end

-- URLs: stable parameter order, escaped, client-only sorts add no sort parameter.
check(Logic.buildUrl({ search = "war & peace", lang = "en", sort = "popular", page = 2 })
    == "https://gutendex.com/books?search=war%20%26%20peace&sort=popular&languages=en&page=2", "golden url")
check(not Logic.buildUrl({ sort = "title" }):find("sort="), "title sort is client side")
check(Logic.buildUrl({ sort = "newest", lang = "all" }) == "https://gutendex.com/books?sort=descending", "newest url, all languages")
check(Logic.buildUrl({ search = "a", page = 1 }) == Logic.buildUrl({ search = "a" }), "page 1 adds no parameter")
check(Logic.serverSortKey("title") == "popular" and Logic.serverSortKey("newest") == "newest"
    and Logic.serverSortKey("author") == "popular", "server sort key")
check(Logic.languageFromLocale("en_US") == "en" and Logic.languageFromLocale("xx_YY") == "all"
    and Logic.languageFromLocale(nil) == "all", "locale mapping")

-- Names: unique suffix, UTF-8 cut never splits a character, empty parts fall back.
local taken = { ["A - B.epub"] = true, ["A - B (2).epub"] = true }
check(Logic.uniqueName("A - B.epub", function(n) return taken[n] end) == "A - B (3).epub", "unique name")
local long = Logic.fileName("Ünïcode Author", string.rep("é", 200), "epub")
local function wellFormed(str)
    local pos = 1
    while pos <= #str do
        local c = str:byte(pos)
        local n = c < 128 and 1 or c >= 240 and 4 or c >= 224 and 3 or c >= 192 and 2 or 0
        if n == 0 then return false end
        for k = 1, n - 1 do
            local cont = str:byte(pos + k)
            if not cont or cont < 128 or cont > 191 then return false end
        end
        pos = pos + n
    end
    return true
end
check(wellFormed(long) and #long <= Logic.FILENAME_MAX + 5, "utf-8 cut stays whole")
for cut = 1, 12 do check(wellFormed(Logic.cutUtf8(string.rep("é€", 8), cut)), "cutUtf8 at " .. cut) end
check(Logic.fileName("", "???", "epub") == "Book.epub", "empty name falls back")
check(Logic.fileName(Logic.displayAuthor("Austen, Jane"), "Pride and Prejudice", "epub") == "Jane Austen - Pride and Prejudice.epub",
    "golden file name")
check(Logic.fileName("X", "Moby Dick; Or, The Whale", "epub") == "X - Moby Dick.epub", "subtitle dropped from file name")

-- Cache: keys deterministic and distinct, freshness, cover retry, LRU trim.
local urls = {}
for i = 1, 500 do urls[i] = Logic.buildUrl({ search = "q" .. i }) end
local keys = {}
for i, u in ipairs(urls) do
    local k = Logic.cacheKey(u)
    check(#k == 16 and k == Logic.cacheKey(u), "key stable")
    check(not keys[k], "key collision at " .. i)
    keys[k] = true
end
check(Logic.isFresh(1000, 1000 + Logic.CACHE_TTL - 1) and not Logic.isFresh(1000, 1000 + Logic.CACHE_TTL)
    and not Logic.isFresh(nil, 5), "freshness window")
check(Logic.coverWanted(false, nil, 100) and not Logic.coverWanted(true, nil, 100)
    and not Logic.coverWanted(false, 100, 101) and Logic.coverWanted(false, 100, 100 + Logic.COVER_RETRY),
    "cover retry rule")
for trial = 1, 200 do
    math.randomseed(trial)
    local entries, total = {}, 0
    for i = 1, math.random(0, 30) do
        entries[i] = { path = "f" .. i, size = math.random(1, 100), used = math.random(1, 50) }
        total = total + entries[i].size
    end
    local cap = math.random(0, 1500)
    local doomed = Logic.trimList(entries, cap)
    local gone, left, newest_gone, oldest_kept = {}, 0, -1, math.huge
    for _, p in ipairs(doomed) do gone[p] = true end
    for _, e in ipairs(entries) do
        if gone[e.path] then newest_gone = math.max(newest_gone, e.used)
        else left = left + e.size oldest_kept = math.min(oldest_kept, e.used) end
    end
    check(left <= cap or #doomed == #entries, "trim reaches the cap")
    check(total <= cap and #doomed == 0 or total > cap, "no trim under the cap")
    check(newest_gone <= oldest_kept, "trim removes only the least recently used")
    if #doomed > 0 and #doomed < #entries then
        local last = nil
        for _, e in ipairs(entries) do if e.path == doomed[#doomed] then last = e end end
        check(left + last.size > cap, "trim stops once under the cap")
    end
end

-- Display helpers.
check(Logic.countText(999) == "999" and Logic.countText(1500) == "1.5k" and Logic.countText(61425) == "61k"
    and Logic.countText(2500000) == "2.5M", "count text")
check(Logic.sizeText(nil) == nil and Logic.sizeText(2097152) == "2.0 MB" and Logic.sizeText(500) == "1 KB", "size text")
check(Logic.yearsText({ birth_year = 1775, death_year = 1817 }) == "1775–1817", "years")
check(Logic.displayAuthor("Doyle, Arthur Conan, Sir") == "Arthur Conan Doyle", "author name order")
local subj = Logic.cleanSubjects(data.results[1].subjects, 4)
check(#subj == 3 and subj[1] == "Fiction" and subj[2] == "Domestic fiction", "subjects cleaned")
local recent = Logic.pushRecent({ "emma", "dune" }, "  EMMA ")
check(#recent == 2 and recent[1] == "EMMA" and recent[2] == "dune", "recent searches move to the front")
check(Logic.queryLabel({ topic = "science fiction" }) == "Science fiction" and Logic.queryLabel({ sort = "newest" }) == "Recently added",
    "query labels")

-- Second catalogue (Open Library, a real response) and the Gutenberg mirror.
local f = assert(io.open(dir .. "fixtures/openlibrary_page1.json", "rb"))
local ol = assert(Logic.parsePage(decode(f:read("*a"))))
f:close()
check(ol.source == "openlibrary" and ol.count == 19 and ol.next_page == 2 and #ol.books == 6, "open library page")
local pp = ol.books[1]
check(pp.id == 1342 and pp.title == "Pride and Prejudice" and pp.author == "Jane Austen" and pp.author_sort == "austen, jane"
    and pp.epub == "https://www.gutenberg.org/cache/epub/1342/pg1342-images-3.epub" and pp.downloads == nil,
    "open library record keeps the lowest Gutenberg id")
check(Logic.sortBooks(ol.books, "popular")[1] == pp, "popular sort keeps the server order without counts")
check(Logic.buildOpenLibraryUrl({ topic = "poetry", lang = "fr", sort = "popular", page = 3 })
    == "https://openlibrary.org/search.json?q=subject%3A%22poetry%22%20AND%20id_project_gutenberg%3A%2A%20AND%20language%3Afre"
    .. "&sort=readinglog&fields=title%2Cauthor_name%2Cid_project_gutenberg%2Csubject%2Clanguage%2Cfirst_publish_year&limit=32&page=3",
    "open library golden url")
check(Logic.mirrorUrl("https://www.gutenberg.org/cache/epub/1342/pg1342.cover.medium.jpg")
    == "https://gutenberg.pglaf.org/cache/epub/1342/pg1342.cover.medium.jpg", "mirror cover")
check(Logic.mirrorUrl("https://www.gutenberg.org/ebooks/1342.epub3.images")
    == "https://gutenberg.pglaf.org/cache/epub/1342/pg1342-images-3.epub", "mirror epub3")
check(Logic.mirrorUrl("http://www.gutenberg.org/ebooks/84.epub.noimages")
    == "https://gutenberg.pglaf.org/cache/epub/84/pg84.epub", "mirror epub without images")
check(Logic.mirrorUrl("https://www.gutenberg.org/ebooks/84.kf8.images") == nil and Logic.mirrorUrl("https://gutendex.com/books") == nil
    and Logic.mirrorUrl("https://gutenberg.pglaf.org/cache/epub/1/pg1.epub") == nil, "no mirror for other files")

if fails == 0 then print("books logic: all checks passed") else print(fails .. " failures") os.exit(1) end
