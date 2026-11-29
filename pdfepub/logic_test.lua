-- luajit pdfepub/logic_test.lua
local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local L = dofile(DIR .. "pdfepub.koplugin/logic.lua")
local E = dofile(DIR .. "pdfepub.koplugin/epub.lua")

local fails = 0
local function check(cond, msg)
    if not cond then
        fails = fails + 1
        print("FAIL " .. msg)
    end
end

-- A line of words laid out left to right, 6 pt per character, one space between words.
local function line(x0, y0, height, text)
    local words, x = {}, x0
    for word in text:gmatch("%S+") do
        words[#words + 1] = { text = word, x0 = x, x1 = x + 6 * #word }
        x = x + 6 * #word + 4
    end
    return { x0 = x0, y0 = y0, x1 = x - 4, y1 = y0 + height, words = words }
end

-- Body lines 14 pt tall on a 21.5 pt pitch, left margin 72, full lines ending near 355, like a real 6x9 book.
local FULL = "the quick brown fox jumps over the lazy dog again ok"
local function page(lines) return { width = 432, height = 648, lines = lines } end

-- The SAYSA PDF splits "I’m" into touching "I’" and "m"; spaces only where boxes have a gap.
local touching = { x0 = 0, y0 = 0, x1 = 30, y1 = 14, words = {
    { text = "I\226\128\153", x0 = 0, x1 = 6.5 }, { text = "m", x0 = 6.5, x1 = 16.7 }, { text = "not", x0 = 20, x1 = 30 } } }
check(L.lineText(touching) == "I\226\128\153m not", "touching words join: " .. L.lineText(touching))

check(L.join("self-aware-", "ness grows") == "self-awareness grows", "hyphen mended before lowercase")
check(L.join("see Section-", "Two") == "see Section-Two", "hyphen kept before uppercase")
check(L.join("one", "two") == "one two", "plain join")

local function book()
    local pages = {}
    for n = 1, 6 do
        local lines = { line(354, 600, 12, tostring(n)), line(150, 30, 9, "Stop Abusing Awareness " .. n) }
        if n == 5 then
            -- An epigraph page: short lines too, but a quoted sentence, so not a title.
            lines[#lines + 1] = line(72, 261, 14, "\226\128\156 Telling an overthinker to")
            lines[#lines + 1] = line(72, 283, 14, "just stop being addicted.\226\128\157")
        elseif n == 2 then
            -- A section title page: a few short centred lines.
            lines[#lines + 1] = line(165, 258, 14, "Section I")
            lines[#lines + 1] = line(108, 291, 15, "The Power of Awareness")
        else
            if n == 3 then lines[#lines + 1] = line(126, 73, 16, "The Prerequisite Thoughts") end
            lines[#lines + 1] = line(108, 120, 14, FULL)           -- indented first line
            lines[#lines + 1] = line(72, 141.5, 14, FULL)
            lines[#lines + 1] = line(72, 163, 14, "short last line.") -- paragraph ends
            lines[#lines + 1] = line(108, 184.5, 14, FULL)
            lines[#lines + 1] = line(72, 206, 14, FULL)
            lines[#lines + 1] = line(72, 227.5, 14, FULL .. " runs on") -- carries over to the next page
        end
        pages[n] = page(lines)
    end
    -- Page 2 is the title page, so page 3's first paragraph is fresh; make page 4 continue page 3 unindented.
    pages[4].lines[3] = line(72, 120, 14, FULL)
    return pages
end

local pages = L.stripFurniture(book())
for n, p in ipairs(pages) do
    for _, l in ipairs(p.lines) do
        check(not l.text:match("^%d+$"), "page number dropped on page " .. n)
        check(not l.text:match("^Stop Abusing"), "running head dropped on page " .. n)
    end
end

local m = L.metrics(pages)
check(m.height == 14 and m.left == 72, "body metrics " .. m.height .. " " .. m.left)
local blocks = L.blocks(pages, m)
local kinds = {}
for i, b in ipairs(blocks) do kinds[i] = b.kind end
-- p1: 2; p2: title page; p3: heading + 2; p4: continues p3, then 1; p5: epigraph, carried on from p4; p6: 2.
check(table.concat(kinds, " ") == "p p h1 h2 p p p p p",
    "block kinds: " .. table.concat(kinds, " "))
for _, b in ipairs(blocks) do
    check(not (b.kind ~= "p" and b.text:find("Telling", 1, true)), "an epigraph page is not a title")
end
check(blocks[3].text == "Section I The Power of Awareness", "title page joined: " .. blocks[3].text)
check(blocks[6].text:match("runs on the quick") ~= nil, "paragraph runs across the page break")

local chapters = L.chapters(blocks, {})
check(#chapters == 2, "two chapters: front matter and the section " .. #chapters)
check(chapters[2].title == "Section I The Power of Awareness", "stacked headings open one chapter")
check(chapters[1].title == "Part 1", "untitled front matter gets a name")

local by_toc = L.chapters(blocks, { { depth = 1, page = 1, title = "One" }, { depth = 2, page = 2, title = "skip" },
    { depth = 1, page = 4, title = "Two" } })
check(#by_toc == 2 and by_toc[1].title == "One" and by_toc[2].title == "Two", "TOC top entries split chapters")
check(by_toc[2].blocks[1].page == 4, "TOC chapter starts on its page")

-- The EPUB must keep mimetype first, escape text, and give Kobo one koboSpan per paragraph.
local files = E.files({ id = "x", title = "A & B", modified = "2026-11-29T00:00:00Z" },
    { { title = "<One>", blocks = { { kind = "p", text = "x < y\1" } } } }, true)
check(files[1].name == "mimetype" and files[1].content == "application/epub+zip", "mimetype first")
local chapter
for _, f in ipairs(files) do if f.name == "OEBPS/ch001.xhtml" then chapter = f.content end end
check(chapter and chapter:find('<p><span class="koboSpan" id="kobo.1.1">x &lt; y</span></p>', 1, true),
    "kepub span and escaping")
check(chapter and chapter:find("<title>&lt;One&gt;</title>", 1, true), "title escaped")

if fails == 0 then print("ok") else print(fails .. " failed") os.exit(1) end
