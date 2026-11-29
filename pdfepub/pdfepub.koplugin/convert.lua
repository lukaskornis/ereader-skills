-- Reads a PDF with MuPDF and writes the EPUB. Runs in a subprocess: no UI, no settings.
local Archiver = require("ffi/archiver")
local Mupdf = require("ffi/mupdf")

-- dofile, not require: other plugins have their own logic.lua on package.path.
local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local Epub = dofile(DIR .. "epub.lua")
local Logic = dofile(DIR .. "logic.lua")

local Convert = {}

local SIZE_CONTEXT = { zoom = 1, rotate = 0 }

local function readPage(doc, number)
    local page = doc:openPage(number)
    local width, height = page:getSize(SIZE_CONTEXT)
    local lines = {}
    for _, raw in ipairs(page:getPageText()) do
        local words = {}
        for i, word in ipairs(raw) do
            words[i] = { text = word.word, x0 = word.x0, x1 = word.x1 }
        end
        lines[#lines + 1] = { x0 = raw.x0, y0 = raw.y0, x1 = raw.x1, y1 = raw.y1, words = words }
    end
    page:close()
    return { width = width, height = height, lines = lines }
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
    local pages = {}
    for number = 1, doc:getPages() do pages[number] = readPage(doc, number) end
    local toc = doc:getToc()
    local meta = doc:getMetadata()
    doc:close()

    local chapters = Logic.convert(pages, toc)
    if #chapters == 0 then return nil, "The PDF has no text." end
    local book = {
        title = bookTitle(meta, chapters, path),
        author = meta.author ~= "" and meta.author or nil,
        id = "urn:pdfepub:" .. path:gsub("[^%w]", ""):sub(-60) .. os.time(),
        modified = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    }

    local tmp = out_path .. ".tmp"
    local zip = Archiver.Writer:new{}
    if not zip:open(tmp, "epub") then return nil, "Cannot write the EPUB." end
    for i, file in ipairs(Epub.files(book, chapters, kepub)) do
        zip:setZipCompression(i == 1 and "store" or "deflate")
        if not zip:addFileFromMemory(file.name, file.content) then
            zip:close()
            os.remove(tmp)
            return nil, "Cannot write the EPUB."
        end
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
