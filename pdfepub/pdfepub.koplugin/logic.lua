-- Pure rules that turn PDF text lines into chapters of headings and paragraphs. No KOReader requires.
-- A page is { width, height, lines = { { x0, y0, x1, y1, size?, words = { { text, x0, x1, bold?, italic? } } } } },
-- in PDF points, plus figures = { { x0, y0, x1, y1, src, picture? } } once placeFigures has run.
local L = {}

local FURNITURE_BAND = 0.09 -- top and bottom share of a page where running heads and page numbers live
local HEADING_SCALE = 1.12  -- a line this much taller than body text is a heading
local TITLE_SCALE = 1.6     -- and this much taller is a top-level one
local HEADING_WORDS = 12
local SMALL_SCALE, LARGE_SCALE = 0.9, 1.1 -- paragraphs outside this keep their relative size
local DARK = 192            -- raster values below this are ink
local PICTURE_SHARE = 0.4   -- figures covering this much of a page make the whole page a picture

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

local function gapBefore(previous, word, height)
    return previous ~= nil and word.x0 - previous.x1 > 0.12 * height
end

-- Words whose boxes touch belong together: MuPDF splits "I’m" into "I’" and "m" on some PDFs.
function L.lineText(line)
    local height = line.y1 - line.y0
    local parts = {}
    local previous
    for _, word in ipairs(line.words) do
        if gapBefore(previous, word, height) then parts[#parts + 1] = " " end
        parts[#parts + 1] = word.text
        previous = word
    end
    return table.concat(parts)
end

local function appendRun(runs, text, bold, italic)
    local tail = runs[#runs]
    if tail and tail.bold == bold and tail.italic == italic then
        tail.text = tail.text .. text
    else
        runs[#runs + 1] = { text = text, bold = bold, italic = italic }
    end
end

-- The line as styled runs { text, bold, italic }, spaced like lineText.
function L.lineRuns(line)
    local height = line.y1 - line.y0
    local runs = {}
    local previous
    for _, word in ipairs(line.words) do
        if gapBefore(previous, word, height) then runs[#runs].text = runs[#runs].text .. " " end
        appendRun(runs, word.text, word.bold or false, word.italic or false)
        previous = word
    end
    return runs
end

function L.runsText(runs)
    local parts = {}
    for i, run in ipairs(runs) do parts[i] = run.text end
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
            line.runs = line.runs or L.lineRuns(line)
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

-- Body text is what most lines look like: their height, font size, left edge and right edge.
function L.metrics(pages)
    local heights, sizes, lefts, rights = {}, {}, {}, {}
    for _, page in ipairs(pages) do
        for _, line in ipairs(page.lines) do
            heights[#heights + 1] = line.y1 - line.y0
            if line.size then sizes[#sizes + 1] = line.size end
            lefts[#lefts + 1] = line.x0
            rights[#rights + 1] = line.x1
        end
    end
    local left = percentile(lefts, 0.2)
    local right = percentile(rights, 0.9)
    return { height = median(heights), size = #sizes > 0 and median(sizes) or nil,
        left = left, right = math.max(right, left + 1) }
end

-- How big a line is next to body text: by font size when MuPDF gave one, else by box height.
local function lineScale(line, m)
    if line.size and m.size then return line.size / m.size end
    return (line.y1 - line.y0) / m.height
end

local function wordCount(text)
    local n = 0
    for _ in text:gmatch("%S+") do n = n + 1 end
    return n
end

local function headingLevel(line, m)
    local scale = lineScale(line, m)
    if scale < HEADING_SCALE or wordCount(line.text) > HEADING_WORDS then return nil end
    return scale >= TITLE_SCALE and 1 or 2
end

local function isBold(line)
    local any = false
    for _, run in ipairs(line.runs) do
        if run.text:match("%S") then
            if not run.bold then return false end
            any = true
        end
    end
    return any
end

-- Inset from both margins well past a paragraph indent: a centred line.
local function isInset(line, m)
    return line.x0 > m.left + 3 * m.height and line.x1 < m.right - 3 * m.height
end

local function endsSentence(text)
    return text:match("[%.!%?:]$") or text:match("[%.!%?][\"')%]]$") or text:match("[%.!%?]\226\128[\157\153]$")
end

local function startsUpper(text)
    local first = text:match("^[\"'(%[]?(.)") or ""
    return first:match("[%u%d]") ~= nil or text:match("^\226\128[\156\152]") ~= nil
end

local function isQuoted(text)
    return text:match("^[\"']") or text:match("^\226\128[\156\152]")
end

-- Lines that never reach the right margin with at most a few words: a section title page.
-- An epigraph page looks the same but is a sentence, usually in quotes.
local function isTitlePage(page, m)
    if #page.lines == 0 or #page.lines > 4 then return false end
    local words = 0
    for _, line in ipairs(page.lines) do
        if line.x1 > m.right - 3 * m.height and not isBold(line) then return false end
        words = words + wordCount(line.text)
    end
    return words <= 20 and not isQuoted(page.lines[1].text) and not endsSentence(page.lines[#page.lines].text)
end

-- A few quoted lines alone in the middle of a page: an epigraph.
local function isEpigraphPage(page)
    local lines = page.lines
    if #lines == 0 or #lines > 5 then return false end
    return isQuoted(lines[1].text) and lines[1].y0 > 0.25 * page.height and endsSentence(lines[#lines].text) ~= nil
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

-- Joins a line's runs onto a paragraph's, mending words hyphenated across the break.
function L.joinRuns(runs, more)
    local last = runs[#runs]
    if last and more[1] then
        local stem = last.text:match("^(.*%a)%-$")
        if stem and more[1].text:match("^%l") then
            last.text = stem
        elseif not last.text:match("%-$") then
            last.text = last.text .. " "
        end
    end
    for _, run in ipairs(more) do appendRun(runs, run.text, run.bold, run.italic) end
    return runs
end

function L.join(text, line)
    if text == "" then return line end
    return L.runsText(L.joinRuns({ { text = text } }, { { text = line } }))
end

local function copyRuns(runs)
    local copy = {}
    for i, run in ipairs(runs) do copy[i] = { text = run.text, bold = run.bold, italic = run.italic } end
    return copy
end

local function pageRuns(page)
    local runs = {}
    for _, line in ipairs(page.lines) do L.joinRuns(runs, line.runs) end
    return runs
end

-- A standalone bold line at body size: a subheading such as “Random” Thoughts.
local function isSubheading(page, i, m)
    local line, next_line = page.lines[i], page.lines[i + 1]
    if not isBold(line) or wordCount(line.text) > HEADING_WORDS or lineScale(line, m) < 0.95 then return false end
    if line.x1 >= m.right - 3 * m.height then return false end
    return next_line == nil or breaksBetween(line, next_line, m)
end

local function paragraph(kind, line, number, m)
    local block = { kind = kind, runs = copyRuns(line.runs), page = number }
    block.center = isInset(line, m) or nil
    if line.size and m.size then
        local scale = line.size / m.size
        if scale < SMALL_SCALE or scale > LARGE_SCALE then block.size = math.floor(scale * 100 + 0.5) / 100 end
    end
    return block
end

local function figureBlock(figure, page, m)
    local share = (figure.x1 - figure.x0) / (m.right - m.left)
    return { kind = "img", src = figure.src, page = page, picture = figure.picture,
        width = figure.picture and 1 or math.min(1, share) }
end

-- Turns pages into a flat list of blocks: { kind = "h1" | "h2" | "h3" | "p" | "quote" | "img", runs, text, page },
-- p may carry center and size, img carries src, width (share of the text column) and picture.
function L.blocks(pages, m)
    local blocks = {}
    local open -- the paragraph still taking lines
    local last_line
    for number, page in ipairs(pages) do
        local figures = page.figures or {}
        local next_figure = 1
        local function figuresAbove(y)
            while figures[next_figure] and figures[next_figure].y0 < y do
                blocks[#blocks + 1] = figureBlock(figures[next_figure], number, m)
                next_figure = next_figure + 1
                open = nil
            end
        end
        if #page.lines > 0 and isTitlePage(page, m) then
            figuresAbove(math.huge)
            blocks[#blocks + 1] = { kind = "h1", runs = pageRuns(page), page = number }
            open, last_line = nil, nil
        elseif #page.lines > 0 and isEpigraphPage(page) then
            figuresAbove(math.huge)
            blocks[#blocks + 1] = { kind = "quote", runs = pageRuns(page), page = number }
            open, last_line = nil, nil
        else
            for i, line in ipairs(page.lines) do
                figuresAbove(line.y0)
                local level = headingLevel(line, m)
                local previous_block = blocks[#blocks]
                if level then
                    local same_heading = previous_block and previous_block.kind == "h" .. level
                        and previous_block.page == number and i > 1
                        and line.y0 - page.lines[i - 1].y1 < 0.9 * (line.y1 - line.y0)
                    if same_heading then
                        L.joinRuns(previous_block.runs, line.runs)
                    else
                        blocks[#blocks + 1] = { kind = "h" .. level, runs = copyRuns(line.runs), page = number }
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
                    if new_paragraph and isSubheading(page, i, m) then
                        -- Centred and alone at the top of a page, it titles a chapter set at body size.
                        local kind = i == 1 and isInset(line, m) and "h2" or "h3"
                        blocks[#blocks + 1] = paragraph(kind, line, number, m)
                        open = nil
                    elseif new_paragraph then
                        open = paragraph("p", line, number, m)
                        blocks[#blocks + 1] = open
                    else
                        L.joinRuns(open.runs, line.runs)
                    end
                end
                last_line = line
            end
            figuresAbove(math.huge)
        end
    end
    for _, block in ipairs(blocks) do
        if block.runs then block.text = L.runsText(block.runs) end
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
        local function opensChapter(block) return block.kind == "h1" or block.kind == "h2" end
        for _, block in ipairs(blocks) do
            local heading = opensChapter(block)
            -- Stacked headings (a section title page, then a chapter title) open one chapter, not two.
            local only_headings = current and #current.blocks > 0
            if only_headings then
                for _, b in ipairs(current.blocks) do
                    if not opensChapter(b) then only_headings = false break end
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

-- Finds drawings and pictures on a page from a small grey render: ink outside the text lines, grouped into
-- bands of rows, plus the PDF's own image boxes. raster = { width, height, scale (px per pt), data[y * width + x] }.
-- text_rects and images are boxes in points. Returns merged boxes in points.
function L.figures(raster, text_rects, images)
    local w, h, s, data = raster.width, raster.height, raster.scale, raster.data
    local masks = {}
    for _, r in ipairs(text_rects) do
        local a, b = math.floor(r.x0 * s) - 1, math.ceil(r.x1 * s) + 1
        for y = math.max(0, math.floor(r.y0 * s) - 1), math.min(h - 1, math.ceil(r.y1 * s) + 1) do
            masks[y] = masks[y] or {}
            table.insert(masks[y], { a, b })
        end
    end
    local bands, band = {}, nil
    local gap = math.ceil(8 * s)
    for y = 0, h - 1 do
        local spans = masks[y]
        local count, x0, x1 = 0, w, -1
        local row = y * w
        for x = 0, w - 1 do
            if data[row + x] < DARK then
                local masked = false
                if spans then
                    for _, span in ipairs(spans) do
                        if x >= span[1] and x <= span[2] then masked = true break end
                    end
                end
                if not masked then
                    count = count + 1
                    if x < x0 then x0 = x end
                    x1 = x
                end
            end
        end
        if count >= 2 then
            if band and y - band.y1 <= gap then
                band.y1, band.ink = y, band.ink + count
                band.x0, band.x1 = math.min(band.x0, x0), math.max(band.x1, x1)
            else
                band = { x0 = x0, y0 = y, x1 = x1, y1 = y, ink = count }
                bands[#bands + 1] = band
            end
        end
    end
    local regions = {}
    for _, b in ipairs(bands) do
        local bw, bh = b.x1 - b.x0 + 1, b.y1 - b.y0 + 1
        if bw >= 10 * s and bh >= 10 * s and b.ink >= 0.02 * bw * bh then
            regions[#regions + 1] = { x0 = b.x0 / s, y0 = b.y0 / s, x1 = (b.x1 + 1) / s, y1 = (b.y1 + 1) / s }
        end
    end
    for _, image in ipairs(images or {}) do
        local box = { x0 = math.max(0, image.x0), y0 = math.max(0, image.y0),
            x1 = math.min(w / s, image.x1), y1 = math.min(h / s, image.y1) }
        if box.x1 - box.x0 >= 16 and box.y1 - box.y0 >= 16 then regions[#regions + 1] = box end
    end
    local merged = true
    while merged do
        merged = false
        for i = 1, #regions do
            for j = #regions, i + 1, -1 do
                local a, b = regions[i], regions[j]
                if a.x0 <= b.x1 + 4 and b.x0 <= a.x1 + 4 and a.y0 <= b.y1 + 4 and b.y0 <= a.y1 + 4 then
                    a.x0, a.y0 = math.min(a.x0, b.x0), math.min(a.y0, b.y0)
                    a.x1, a.y1 = math.max(a.x1, b.x1), math.max(a.y1, b.y1)
                    table.remove(regions, j)
                    merged = true
                end
            end
        end
    end
    table.sort(regions, function(a, b) return a.y0 < b.y0 end)
    return regions
end

-- True when these boxes cover enough of the page to make it one picture.
function L.isPicture(page, boxes)
    local area = 0
    for _, r in ipairs(boxes) do
        local w = math.min(page.width, r.x1) - math.max(0, r.x0)
        local h = math.min(page.height, r.y1) - math.max(0, r.y0)
        if w > 0 and h > 0 then area = area + w * h end
    end
    return area >= PICTURE_SHARE * page.width * page.height
end

-- Gives the page its figures and drops the text drawn inside them (labels belong to the picture).
-- Figures covering much of the page make it one picture with no text. Figures only in the edge bands are ornaments.
function L.placeFigures(page, regions)
    local band = page.height * FURNITURE_BAND
    local kept = {}
    for _, r in ipairs(regions) do
        if r.y0 < page.height - band and r.y1 > band then kept[#kept + 1] = r end
    end
    if L.isPicture(page, kept) then
        page.figures = { { x0 = 0, y0 = 0, x1 = page.width, y1 = page.height, picture = true } }
        page.lines = {}
        return page
    end
    local lines = {}
    for _, line in ipairs(page.lines) do
        local cx, cy = (line.x0 + line.x1) / 2, (line.y0 + line.y1) / 2
        local inside = false
        for _, r in ipairs(kept) do
            if cx >= r.x0 - 2 and cx <= r.x1 + 2 and cy >= r.y0 - 2 and cy <= r.y1 + 2 then inside = true break end
        end
        if not inside then lines[#lines + 1] = line end
    end
    page.lines, page.figures = lines, kept
    return page
end

-- The whole pipeline from raw pages to chapters.
function L.convert(pages, toc)
    L.stripFurniture(pages)
    local m = L.metrics(pages)
    return L.chapters(L.blocks(pages, m), toc)
end

return L
