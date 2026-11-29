-- Builds the files of an EPUB 3 book (with an EPUB 2 toc.ncx for older readers) from chapters.
-- Pure: returns { { name, content } } in zip order; the caller writes the zip. mimetype must stay first and stored.
local E = {}

function E.escape(text)
    -- Control characters other than tab and newline are not allowed in XML at all.
    text = text:gsub("[%z\1-\8\11\12\14-\31]", "")
    return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub("\"", "&quot;"))
end

local CSS = [[
body { margin: 0; }
p { margin: 0; text-indent: 1.2em; text-align: justify; }
h1, h2 { text-align: center; margin: 1.5em 0 1em; page-break-after: avoid; }
h1 { font-size: 1.5em; }
h2 { font-size: 1.2em; }
h1 + p, h2 + p { text-indent: 0; }
]]

local function chapterFile(i) return string.format("ch%03d.xhtml", i) end

-- kepub: Kobo's own reader tracks position by koboSpan ids, one per paragraph here.
local function chapterXhtml(chapter, kepub)
    local out = {
        '<?xml version="1.0" encoding="utf-8"?>',
        '<!DOCTYPE html>',
        '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">',
        '<head><meta charset="utf-8"/><title>' .. E.escape(chapter.title) .. '</title>',
        '<link rel="stylesheet" type="text/css" href="style.css"/></head>',
        '<body>',
    }
    for i, block in ipairs(chapter.blocks) do
        local text = E.escape(block.text)
        if kepub then
            text = string.format('<span class="koboSpan" id="kobo.%d.%d">%s</span>', i, 1, text)
        end
        local tag = block.kind
        out[#out + 1] = string.format("<%s>%s</%s>", tag, text, tag)
    end
    out[#out + 1] = "</body></html>"
    return table.concat(out, "\n")
end

-- book = { title, author, language, id, modified }, chapters = { { title, blocks } }
function E.files(book, chapters, kepub)
    local title = E.escape(book.title or "Untitled")
    local author = E.escape(book.author or "")
    local id = E.escape(book.id)
    local files = {
        { name = "mimetype", content = "application/epub+zip" },
        { name = "META-INF/container.xml", content = [[
<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
]] },
        { name = "OEBPS/style.css", content = CSS },
    }
    local manifest, spine, nav, ncx = {}, {}, {}, {}
    for i, chapter in ipairs(chapters) do
        local file = chapterFile(i)
        files[#files + 1] = { name = "OEBPS/" .. file, content = chapterXhtml(chapter, kepub) }
        manifest[#manifest + 1] = string.format('<item id="c%d" href="%s" media-type="application/xhtml+xml"/>', i, file)
        spine[#spine + 1] = string.format('<itemref idref="c%d"/>', i)
        local name = E.escape(chapter.title)
        nav[#nav + 1] = string.format('<li><a href="%s">%s</a></li>', file, name)
        ncx[#ncx + 1] = string.format(
            '<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/></navPoint>',
            i, i, name, file)
    end
    files[#files + 1] = { name = "OEBPS/nav.xhtml", content = table.concat({
        '<?xml version="1.0" encoding="utf-8"?>',
        '<!DOCTYPE html>',
        '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">',
        '<head><meta charset="utf-8"/><title>' .. title .. '</title></head>',
        '<body><nav epub:type="toc"><ol>',
        table.concat(nav, "\n"),
        '</ol></nav></body></html>',
    }, "\n") }
    files[#files + 1] = { name = "OEBPS/toc.ncx", content = table.concat({
        '<?xml version="1.0" encoding="utf-8"?>',
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">',
        '<head><meta name="dtb:uid" content="' .. id .. '"/></head>',
        '<docTitle><text>' .. title .. '</text></docTitle>',
        '<navMap>', table.concat(ncx, "\n"), '</navMap></ncx>',
    }, "\n") }
    files[#files + 1] = { name = "OEBPS/content.opf", content = table.concat({
        '<?xml version="1.0" encoding="utf-8"?>',
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">',
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">',
        '<dc:identifier id="bookid">' .. id .. '</dc:identifier>',
        '<dc:title>' .. title .. '</dc:title>',
        author ~= "" and ('<dc:creator>' .. author .. '</dc:creator>') or "",
        '<dc:language>' .. E.escape(book.language or "en") .. '</dc:language>',
        '<meta property="dcterms:modified">' .. book.modified .. '</meta>',
        '</metadata>',
        '<manifest>',
        '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
        '<item id="css" href="style.css" media-type="text/css"/>',
        table.concat(manifest, "\n"),
        '</manifest>',
        '<spine toc="ncx">', table.concat(spine, "\n"), '</spine>',
        '</package>',
    }, "\n") }
    return files
end

return E
