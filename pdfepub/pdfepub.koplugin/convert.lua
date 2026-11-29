-- Reads a PDF with MuPDF and writes the EPUB. Runs in a subprocess: no UI, no settings.
local Archiver = require("ffi/archiver")
local BlitBuffer = require("ffi/blitbuffer")
local Jpeg = require("ffi/jpeg")
local Mupdf = require("ffi/mupdf")
local bit = require("bit")
local ffi = require("ffi")

local W = ffi.loadlib("wrap-mupdf")
-- fz_font_name is not exported by KOReader's MuPDF; the name sits right after the refcount.
pcall(ffi.cdef, "typedef struct { int refs; char name[32]; } pdfepub_font;")

-- dofile, not require: other plugins have their own logic.lua on package.path.
local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local Epub = dofile(DIR .. "epub.lua")
local Logic = dofile(DIR .. "logic.lua")

local Convert = {}

local SIZE_CONTEXT = { zoom = 1, rotate = 0 }
local STEXT_OPTIONS = ffi.new("fz_stext_options", { flags = 4 }) -- FZ_STEXT_PRESERVE_IMAGES
local STEXT_BOLD, STEXT_FILLED, STEXT_STROKED = 8, 16, 32
local BLOCK_TEXT, BLOCK_IMAGE = 0, 1
local SCAN_SCALE = 0.75   -- px per pt of the render that finds drawings
local FIGURE_PIXELS = 1264 -- widest figure render, about the Kobo's screen width
local UTF8 = ffi.new("char[8]")
local SOFT_HYPHEN, HYPHEN = 0xAD, 0x2D

local font_styles = {}
local function fontStyle(font)
    local key = tonumber(ffi.cast("uintptr_t", font))
    local style = font_styles[key]
    if style then return style end
    local name = font ~= nil and ffi.string(ffi.cast("pdfepub_font*", font).name) or ""
    style = {
        bold = name:find("Bold") or name:find("Black") or name:find("Heavy") or name:find("Semibold") or name:find("Demi"),
        italic = name:find("Italic") or name:find("Oblique") or name:match("%-It$") or name:match("BoldIt$"),
    }
    style.bold, style.italic = style.bold ~= nil, style.italic ~= nil
    font_styles[key] = style
    return style
end

local function isSpace(c)
    return c <= 32 or c == 0xA0 or (c >= 0x2000 and c <= 0x200B) or c == 0x3000
end

-- One stext line as words with style; nil when nothing on it is painted (OCR text under a scan).
local function readLine(mupdf_line)
    local words, word = {}, nil
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    local painted, size_sum, size_count = 0, 0, 0
    local function finish()
        if not word then return end
        word.text = table.concat(word.parts)
        word.bold = word.bold_chars * 2 > word.chars
        word.italic = word.italic_chars * 2 > word.chars
        word.parts, word.chars, word.bold_chars, word.italic_chars = nil, nil, nil, nil
        words[#words + 1] = word
        word = nil
    end
    local ch = mupdf_line.first_char
    while ch ~= nil do
        if isSpace(ch.c) then
            finish()
        else
            local q = ch.quad
            local cx0, cx1 = math.min(q.ul.x, q.ll.x), math.max(q.ur.x, q.lr.x)
            local cy0, cy1 = math.min(q.ul.y, q.ur.y), math.max(q.ll.y, q.lr.y)
            if not word then word = { parts = {}, x0 = cx0, x1 = cx1, chars = 0, bold_chars = 0, italic_chars = 0 } end
            local style = fontStyle(ch.font)
            -- Some fonts map the hyphen to U+00AD; a soft hyphen would hide the break logic.join mends.
            local c = ch.c == SOFT_HYPHEN and HYPHEN or ch.c
            word.parts[#word.parts + 1] = ffi.string(UTF8, W.fz_runetochar(UTF8, c))
            word.x0, word.x1 = math.min(word.x0, cx0), math.max(word.x1, cx1)
            word.chars = word.chars + 1
            if style.bold or bit.band(ch.flags, STEXT_BOLD) ~= 0 then word.bold_chars = word.bold_chars + 1 end
            if style.italic then word.italic_chars = word.italic_chars + 1 end
            if bit.band(ch.flags, STEXT_FILLED + STEXT_STROKED) ~= 0 then painted = painted + 1 end
            size_sum, size_count = size_sum + ch.size, size_count + 1
            x0, y0, x1, y1 = math.min(x0, cx0), math.min(y0, cy0), math.max(x1, cx1), math.max(y1, cy1)
        end
        ch = ch.next
    end
    finish()
    if #words == 0 or painted == 0 or x0 >= x1 or y0 >= y1 then return nil end
    return { x0 = x0, y0 = y0, x1 = x1, y1 = y1, size = size_sum / size_count, words = words }
end

local function render(page, zoom, x0, y0, x1, y1)
    local context = { zoom = zoom, rotate = 0, offset_x = 0, offset_y = 0, gamma = -1, saturation = 1 }
    local ox, oy = math.floor(x0 * zoom), math.floor(y0 * zoom)
    return page:draw_new(context, math.max(1, math.ceil(x1 * zoom) - ox), math.max(1, math.ceil(y1 * zoom) - oy), ox, oy)
end

-- The small grey render as L.figures wants it: data[y * width + x].
local function scanRaster(page, width, height)
    local bb = render(page, SCAN_SCALE, 0, 0, width, height)
    local w, h = bb:getWidth(), bb:getHeight()
    local data = ffi.new("uint8_t[?]", w * h)
    local src = ffi.cast("uint8_t*", bb.data)
    for y = 0, h - 1 do ffi.copy(data + y * w, src + y * bb.stride, w) end
    bb:free()
    return { width = w, height = h, scale = SCAN_SCALE, data = data }
end

-- Whole-page pictures are mostly scans: JPEG is ten times faster to encode than PNG and far smaller.
-- Drawings stay PNG, which keeps their lines sharp.
local function encode(bb, picture, tmp)
    if not picture then
        bb:writePNG(tmp)
        return
    end
    local w, h = bb:getWidth(), bb:getHeight()
    local rgb = BlitBuffer.new(w, h, BlitBuffer.TYPE_BBRGB24)
    rgb:blitFrom(bb)
    Jpeg.encodeToFile(tmp, ffi.cast("uint8_t*", rgb.data), w, h, 3, 70, rgb.stride)
    rgb:free()
end

-- Renders each figure, adds it to the zip and gives the figure its src.
local function writeFigures(page, figures, number, zip, tmp)
    for i, figure in ipairs(figures) do
        local zoom = math.min(3, FIGURE_PIXELS / (figure.x1 - figure.x0))
        local bb = render(page, zoom, figure.x0, figure.y0, figure.x1, figure.y1)
        encode(bb, figure.picture, tmp)
        bb:free()
        local file = io.open(tmp, "rb")
        local data = file and file:read("*a")
        if file then file:close() end
        os.remove(tmp)
        local src = string.format("img/p%03d_%d.%s", number, i, figure.picture and "jpg" or "png")
        if not data or not zip:addFileFromMemory("OEBPS/" .. src, data) then return false end
        figure.src = src
    end
    return true
end

local function readPage(doc, number, zip, tmp_image)
    local page = doc:openPage(number)
    local width, height = page:getSize(SIZE_CONTEXT)
    local lines, images = {}, {}
    local text_page = W.mupdf_new_stext_page_from_page(page.ctx, page.page, STEXT_OPTIONS)
    if text_page == nil then
        page:close()
        return nil
    end
    local block = text_page.first_block
    while block ~= nil do
        if block.type == BLOCK_TEXT then
            local mupdf_line = block.u.t.first_line
            while mupdf_line ~= nil do
                lines[#lines + 1] = readLine(mupdf_line)
                mupdf_line = mupdf_line.next
            end
        elseif block.type == BLOCK_IMAGE then
            local b = block.bbox
            images[#images + 1] = { x0 = b.x0, y0 = b.y0, x1 = b.x1, y1 = b.y1 }
        end
        block = block.next
    end
    W.fz_drop_stext_page(page.ctx, text_page)

    local result = { width = width, height = height, lines = lines }
    -- A page-sized image is a scan or a full-page picture already; skip the render that would find it,
    -- since decoding a scan (often JPEG 2000) is most of the time spent on such a page.
    local regions = Logic.isPicture(result, images) and images
        or Logic.figures(scanRaster(page, width, height), lines, images)
    Logic.placeFigures(result, regions)
    local ok = writeFigures(page, result.figures, number, zip, tmp_image)
    page:close()
    return ok and result or nil
end

local function fileTitle(path)
    return (path:match("([^/]+)%.[^.]+$"):gsub("[_+]", " "))
end

-- A title from the first page's top-level heading beats a file name.
local function bookTitle(meta, chapters, path)
    if meta.title and meta.title:match("%S") then return meta.title end
    local first = chapters[1] and chapters[1].blocks[1]
    if first and first.kind == "h1" and first.page == 1 then return first.text end
    return fileTitle(path)
end

-- Returns the output path, or nil and a reason.
function Convert.run(path, out_path, kepub)
    local ok, doc = pcall(Mupdf.openDocument, path)
    if not ok or not doc then return nil, "Cannot open the PDF." end
    if doc:needsPassword() then
        doc:close()
        return nil, "The PDF is locked."
    end
    local tmp = out_path .. ".tmp"
    local zip = Archiver.Writer:new{}
    if not zip:open(tmp, "epub") then
        doc:close()
        return nil, "Cannot write the EPUB."
    end
    local function fail(reason)
        zip:close()
        os.remove(tmp)
        return nil, reason
    end
    -- mimetype first and stored; figures stream in as pages are read, the text files follow.
    zip:setZipCompression("store")
    if not zip:addFileFromMemory("mimetype", "application/epub+zip") then
        doc:close()
        return fail("Cannot write the EPUB.")
    end
    local pages = {}
    for number = 1, doc:getPages() do
        pages[number] = readPage(doc, number, zip, out_path .. ".img")
        if not pages[number] then
            doc:close()
            return fail("Cannot read page " .. number .. ".")
        end
    end
    local toc = doc:getToc()
    local meta = doc:getMetadata()
    doc:close()

    local chapters = Logic.convert(pages, toc)
    if #chapters == 0 then return fail("The PDF has no text.") end
    local book = {
        title = bookTitle(meta, chapters, path),
        author = meta.author ~= "" and meta.author or nil,
        id = "urn:pdfepub:" .. path:gsub("[^%w]", ""):sub(-60) .. os.time(),
        modified = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    }

    zip:setZipCompression("deflate")
    for i, file in ipairs(Epub.files(book, chapters, kepub)) do
        if i > 1 and not zip:addFileFromMemory(file.name, file.content) then return fail("Cannot write the EPUB.") end
    end
    zip:close()
    os.remove(out_path)
    if not os.rename(tmp, out_path) then return nil, "Cannot write the EPUB." end
    return out_path
end

-- Born-digital PDFs carry text on their first pages; scans carry none (or only OCR).
function Convert.hasText(path)
    local ok, doc = pcall(Mupdf.openDocument, path)
    if not ok or not doc then return false end
    local found = false
    pcall(function()
        for number = 1, math.min(6, doc:getPages()) do
            local page = doc:openPage(number)
            local lines = page:getPageText()
            page:close()
            if #lines > 0 then found = true return end
        end
    end)
    doc:close()
    return found
end

return Convert
