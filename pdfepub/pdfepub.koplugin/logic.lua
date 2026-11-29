-- Pure rules that turn PDF text lines into chapters of headings and paragraphs. No KOReader requires.
-- A page is { width, height, lines = { { x0, y0, x1, y1, words = { { text, x0, x1 } } } } }, in PDF points.
local L = {}

local FURNITURE_BAND = 0.09 -- top and bottom share of a page where running heads and page numbers live
local HEADING_SCALE = 1.12  -- a line this much taller than body text is a heading
local TITLE_SCALE = 1.6     -- and this much taller is a top-level one
local HEADING_WORDS = 12

local function median(values)
    if #values == 0 then return 0 end
    table.sort(values)
    return values[math.ceil(#values / 2)]
end

local function percentile(values, share)
    if #values == 0 then return 0 end
    table.sort(values)
    return values[math.max(1, math.ceil(#values * share))]
end

-- Words whose boxes touch belong together: MuPDF splits "I’m" into "I’" and "m" on some PDFs.
function L.lineText(line)
    local height = line.y1 - line.y0
    local parts = {}
    local previous
    for _, word in ipairs(line.words) do
        if previous and word.x0 - previous.x1 > 0.12 * height then parts[#parts + 1] = " " end
        parts[#parts + 1] = word.text
        previous = word
    end
    return table.concat(parts)
end

local function furnitureKey(text)
    return text:gsub("%d+", "#"):gsub("%s+", " "):lower()
end

local function isPageNumber(text)
    return text:match("^%d+$") or text:lower():match("^[ivxlc]+$") or text:match("^%-? ?%d+ ?%-?$")
end

local function inBand(page, line)
    local band = page.height * FURNITURE_BAND
    return line.y1 <= band or line.y0 >= page.height - band
end

-- Drops page numbers and running heads: short lines near the page edge that are numbers,
-- or whose text (digits ignored) comes back on many pages.
function L.stripFurniture(pages)
    local seen = {}
    for _, page in ipairs(pages) do
        local on_page = {}
        for _, line in ipairs(page.lines) do
            line.text = line.text or L.lineText(line)
            if inBand(page, line) then on_page[furnitureKey(line.text)] = true end
        end
        for key in pairs(on_page) do seen[key] = (seen[key] or 0) + 1 end
    end
    local repeats = math.max(3, math.floor(#pages * 0.3))
    for _, page in ipairs(pages) do
        local kept = {}
        for _, line in ipairs(page.lines) do
            local furniture = inBand(page, line)
                and (isPageNumber(line.text) or seen[furnitureKey(line.text)] >= repeats)
            if not furniture then kept[#kept + 1] = line end
        end
        page.lines = kept
    end
    return pages
end

-- Body text is what most lines look like: their height, left edge and right edge.
function L.metrics(pages)
    local heights, lefts, rights = {}, {}, {}
    for _, page in ipairs(pages) do
        for _, line in ipairs(page.lines) do
            heights[#heights + 1] = line.y1 - line.y0
            lefts[#lefts + 1] = line.x0
            rights[#rights + 1] = line.x1
        end
    end
    local left = percentile(lefts, 0.2)
    local right = percentile(rights, 0.9)
    return { height = median(heights), left = left, right = math.max(right, left + 1) }
end

local function wordCount(text)
    local n = 0
    for _ in text:gmatch("%S+") do n = n + 1 end
    return n
end

local function headingLevel(line, m)
    local height = line.y1 - line.y0
    if height < m.height * HEADING_SCALE or wordCount(line.text) > HEADING_WORDS then return nil end
    return height >= m.height * TITLE_SCALE and 1 or 2
end

local function endsSentence(text)
    return text:match("[%.!%?:]$") or text:match("[%.!%?][\"')%]]$") or text:match("[%.!%?]\226\128[\157\153]$")
end

local function startsUpper(text)
    local first = text:match("^[\"'(%[]?(.)") or ""
    return first:match("[%u%d]") ~= nil or text:match("^\226\128[\156\152]") ~= nil
end

-- Lines that never reach the right margin with at most a few words: a section title page.
-- An epigraph page looks the same but is a sentence, usually in quotes.
local function isTitlePage(page, m)
    if #page.lines == 0 or #page.lines > 4 then return false end
    local words = 0
    for _, line in ipairs(page.lines) do
        if line.x1 > m.right - 3 * m.height then return false end
        words = words + wordCount(line.text)
    end
    local first, last = page.lines[1].text, page.lines[#page.lines].text
    local quoted = first:match("^[\"']") or first:match("^\226\128[\156\152]")
    return words <= 20 and not quoted and not endsSentence(last)
end

-- True when line b starts a new paragraph after line a on the same page.
local function breaksBetween(a, b, m)
    local height = a.y1 - a.y0
    if b.y0 - a.y1 > 0.9 * height then return true end
    if b.x0 > m.left + 0.5 * m.height then return true end
    if a.x1 < m.right - 3 * m.height and endsSentence(a.text) then return true end
    local width = m.right - m.left
    return a.x1 < m.left + 0.6 * width and startsUpper(b.text)
end

-- Joins one line onto a paragraph, mending words hyphenated across the break.
function L.join(text, line)
    if text == "" then return line end
    local stem = text:match("^(.*%a)%-$")
    if stem and line:match("^%l") then return stem .. line end
    if text:match("%-$") then return text .. line end
    return text .. " " .. line
end

-- Turns pages into a flat list of blocks: { kind = "h1" | "h2" | "p", text, page }.
function L.blocks(pages, m)
    local blocks = {}
    local open -- the paragraph still taking lines
    local last_line
    for number, page in ipairs(pages) do
        if isTitlePage(page, m) then
            local parts = {}
            for _, line in ipairs(page.lines) do parts[#parts + 1] = line.text end
            blocks[#blocks + 1] = { kind = "h1", text = table.concat(parts, " "), page = number }
            open, last_line = nil, nil
        else
            for i, line in ipairs(page.lines) do
                local level = headingLevel(line, m)
                local previous_block = blocks[#blocks]
                if level then
                    local same_heading = previous_block and previous_block.kind == "h" .. level
                        and previous_block.page == number and i > 1
                        and line.y0 - page.lines[i - 1].y1 < 0.9 * (line.y1 - line.y0)
                    if same_heading then
                        previous_block.text = previous_block.text .. " " .. line.text
                    else
                        blocks[#blocks + 1] = { kind = "h" .. level, text = line.text, page = number }
                    end
                    open = nil
                else
                    local new_paragraph = open == nil
                    if not new_paragraph and i > 1 then
                        new_paragraph = breaksBetween(page.lines[i - 1], line, m)
                    elseif not new_paragraph then
                        -- First line of a page: carry on unless the last page ended a paragraph or this one indents.
                        new_paragraph = (last_line.x1 < m.right - 3 * m.height and endsSentence(last_line.text))
                            or line.x0 > m.left + 0.5 * m.height
                    end
                    if new_paragraph then
                        open = { kind = "p", text = line.text, page = number }
                        blocks[#blocks + 1] = open
                    else
                        open.text = L.join(open.text, line.text)
                    end
                end
                last_line = line
            end
        end
    end
    return blocks
end

-- Splits blocks into chapters. With a table of contents its top entries start chapters at their pages;
-- otherwise every heading does. Each chapter is { title, blocks }.
function L.chapters(blocks, toc)
    local starts = {}
    for _, entry in ipairs(toc or {}) do
        if entry.depth == 1 then starts[#starts + 1] = entry end
    end
    local chapters = {}
    local function open(title)
        chapters[#chapters + 1] = { title = title, blocks = {} }
        return chapters[#chapters]
    end
    local current
    if #starts > 0 then
        local next_start = 1
        for _, block in ipairs(blocks) do
            while starts[next_start] and block.page >= starts[next_start].page do
                current = open(starts[next_start].title)
                next_start = next_start + 1
            end
            current = current or open(nil)
            table.insert(current.blocks, block)
        end
    else
        for _, block in ipairs(blocks) do
            local heading = block.kind ~= "p"
            -- Stacked headings (a section title page, then a chapter title) open one chapter, not two.
            local only_headings = current and #current.blocks > 0
            if only_headings then
                for _, b in ipairs(current.blocks) do
                    if b.kind == "p" then only_headings = false break end
                end
            end
            if not current or (heading and not only_headings) then current = open(heading and block.text or nil) end
            table.insert(current.blocks, block)
        end
    end
    for i, chapter in ipairs(chapters) do
        chapter.title = chapter.title or ("Part " .. i)
    end
    return chapters
end

-- The whole pipeline from raw pages to chapters.
function L.convert(pages, toc)
    L.stripFurniture(pages)
    local m = L.metrics(pages)
    return L.chapters(L.blocks(pages, m), toc)
end

return L
