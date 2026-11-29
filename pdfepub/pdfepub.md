# Convert to EPUB

Turns a PDF that has a text layer into a reflowable EPUB next to it: `Name.kepub.epub` on Kobo, `Name.epub` elsewhere.
Scans (no text on the first six pages) never show the button.

## Where
- File browser long-press (also History, Collections, search): "Convert to EPUB", via `addFileDialogButtons("pdfepub", …)`.
- Shelf calls `ui.pdfepub:menuRow(path, close, on_done)`; it returns a button row or nil. (Shelf hook pending: see below.)
- Loaded at start (add `pdfepub = true` to EAGER in `patches/2-lazy-plugins.lua` on the device): a lazy stub would have no buttons. Its init only registers the row.

## How
- `convert.lua` runs in a subprocess (`Trapper:dismissableRunInSubprocess`; tap cancels). It reads MuPDF's stext page
  directly (`getPageText` has no fonts): per word bold (char flag 8 or font name), italic (font name), size; lines with no
  painted chars (OCR under a scan) are skipped. Font names come from a struct cast: `fz_font_name` is not exported.
  Figures: a 0.75 px/pt grey render, ink outside text → `L.figures`; a page-sized image skips that render (JPEG 2000
  scans decode in 1–3 s). Figures render at up to 1264 px: PNG for drawings, JPEG for whole-page pictures, streamed into
  the zip after mimetype; text files follow. Zip goes to `.tmp`, renamed.
- `logic.lua` (pure): joins touching words ("I’" + "m"), drops page numbers and running heads (edge band, repeats),
  body metrics (median line height, left/right edges), headings by line height (≥1.12× h2, ≥1.6× h1), short-line
  title pages become h1 (short lines, or all bold), quoted mid-page sentences become epigraphs, paragraphs by gap / indent /
  short line, carry-over across pages, de-hyphenation across styled runs. Headings by font size when known. A short
  standalone bold line at body size is h3 (h2 when centred at a page top). Lines inset on both sides are centred;
  paragraphs outside 0.9–1.1× body size keep their size. Figures sit in reading order; text inside them is dropped;
  figures covering 40% of a page make it one picture. Chapters from top-level TOC entries, else from h1/h2.
- `epub.lua` (pure): EPUB 3 with nav.xhtml and toc.ncx; runs → `<b>`/`<i>`; classes center, epigraph, fig, page;
  images in the manifest; kepub wraps each paragraph in a `koboSpan`.
- `has_text` is cached per path and mtime for the session; the check opens up to six pages.
- Tables become pictures (their rules are ink). On the Aura ONE: 147-page text book 3 s, 6-page fixture under 1 s,
  scans about 2.4 s a page.

## Test
`luajit pdfepub/logic_test.lua` (Mac). Device: `fixture/fixture.pdf` (six pages, every case; rebuild with
`fixture/make_fixture.py`, needs pymupdf) converted standalone with luajit. Real check: long-press a text PDF on the Kobo.

