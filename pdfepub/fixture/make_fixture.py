# Builds fixture.pdf: six small pages that hold every case the converter handles.
# Run: python3 -m pip install pymupdf; python3 pdfepub/fixture/make_fixture.py
import os
import pymupdf

HERE = os.path.dirname(os.path.abspath(__file__))
W, H = 432, 648
LEFT, RIGHT, PITCH, SIZE = 72, 360, 21.5, 12
# Base-14 fonts cannot draw curly quotes; macOS Arial can, and its names carry Bold and Italic like real books.
FONT_DIR = "/System/Library/Fonts/Supplemental/"
FILES = {"r": "Arial.ttf", "b": "Arial Bold.ttf", "i": "Arial Italic.ttf"}
FONTS = {"r": "F0", "b": "F1", "i": "F2"}
MEASURE = {k: pymupdf.Font(fontfile=FONT_DIR + f) for k, f in FILES.items()}

doc = pymupdf.open()


def new_page():
    page = doc.new_page(width=W, height=H)
    for k, f in FILES.items():
        page.insert_font(fontname=FONTS[k], fontfile=FONT_DIR + f)
    return page


def width(text, style="r", size=SIZE):
    return MEASURE[style].text_length(text, fontsize=size)


def words(page, x, y, spans, size=SIZE):
    """spans: [(style, text)]; draws them left to right on one baseline."""
    for style, text in spans:
        page.insert_text((x, y), text, fontname=FONTS[style], fontsize=size)
        x += width(text, style, size)


def centred(page, y, text, style="r", size=SIZE):
    page.insert_text(((W - width(text, style, size)) / 2, y), text, fontname=FONTS[style], fontsize=size)


def number(page, n):
    page.insert_text((354, 610), str(n), fontname=FONTS["r"], fontsize=11)


def paragraph(page, y, lines, indent=36):
    """lines: list of span lists; first line indented. Returns the next baseline."""
    for k, spans in enumerate(lines):
        words(page, LEFT + (indent if k == 0 else 0), y, spans)
        y += PITCH
    return y


# 1. Title, dedication.
p = new_page()
centred(p, 100, "Fixture Book", "b", 26)
words(p, LEFT, 180, [("b", "“For everyone who tests with small files.”")], 9)
number(p, 1)

# 2. Section title page: a few short bold lines.
p = new_page()
centred(p, 270, "Section I", "b")
centred(p, 300, "The Power of Small Fixtures", "b")
number(p, 2)

# 3. Epigraph: a quoted sentence alone mid-page.
p = new_page()
words(p, LEFT, 280, [("r", "“A small file that holds every case beats")])
words(p, LEFT, 280 + PITCH, [("r", "a big file that holds a few.”")])
number(p, 3)

# 4. Chapter: heading, styled paragraphs, subheading, centred line, small print, a raster image.
p = new_page()
centred(p, 85, "The First Chapter", "b", 14)
y = paragraph(p, 130, [
    [("r", "This paragraph has a "), ("b", "bold"), ("r", " word and an "), ("i", "italic"), ("r", " one,")],
    [("r", "and a word broken across the line: self-aware-")],
    [("r", "ness should come back whole.")],
])
y += PITCH
words(p, LEFT, y, [("b", "“Random” Thoughts")])
y += PITCH
y = paragraph(p, y, [[("r", "A subheading above, at body size, set in bold.")]])
y += 10
pix = pymupdf.Pixmap(pymupdf.csGRAY, pymupdf.IRect(0, 0, 160, 80), False)
for py in range(80):
    for px in range(160):
        pix.set_pixel(px, py, ((px + py) % 256,))
p.insert_image(pymupdf.Rect(136, y, 296, y + 80), pixmap=pix)
y += 80 + PITCH + 6
centred(p, y, "You are not your thoughts.", "b")
y += PITCH * 1.5
words(p, LEFT, y, [("r", "Small print at the end of the chapter.")], 8)
number(p, 4)

# 5. A vector drawing (a pattern grid with labels inside), with text above and below.
p = new_page()
y = paragraph(p, 90, [[("r", "The grid below is drawn, not an image.")]])
top = y + 10
for row in range(5):
    for col in range(8):
        r = pymupdf.Rect(110 + col * 26, top + row * 26, 132 + col * 26, top + row * 26 + 22)
        p.draw_rect(r, color=(0, 0, 0), fill=(0, 0, 0) if (row + col) % 3 == 0 else None, width=1)
p.insert_text((112 + 26, top + 26 + 14), "Kick", fontname=FONTS["r"], fontsize=8)  # a label inside the drawing
paragraph(p, top + 5 * 26 + 50, [[("r", "Text after the grid carries on as a paragraph.")]])
number(p, 5)

# 6. A scanned page: one full-page image with invisible OCR text over it.
p = new_page()
scan = pymupdf.Pixmap(pymupdf.csGRAY, pymupdf.IRect(0, 0, 216, 324), False)
scan.clear_with(235)
for py in range(40, 60):
    for px in range(36, 180):
        scan.set_pixel(px, py, (20,))
p.insert_image(pymupdf.Rect(0, 0, W, H), pixmap=scan)
p.insert_text((LEFT, 110), "Scanned words nobody can see", fontname=FONTS["r"], fontsize=SIZE, render_mode=3)

doc.subset_fonts()
doc.save(os.path.join(HERE, "fixture.pdf"), garbage=4, deflate=True)
print("fixture.pdf", len(doc), "pages")
