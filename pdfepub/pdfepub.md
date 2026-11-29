# Convert to EPUB

Turns a PDF that has a text layer into a reflowable EPUB next to it: `Name.kepub.epub` on Kobo, `Name.epub` elsewhere.
Scans (no text on the first six pages) never show the button.

## Where
- File browser long-press (also History, Collections, search): "Convert to EPUB", via `addFileDialogButtons("pdfepub", …)`.
- Shelf calls `ui.pdfepub:menuRow(path, close, on_done)`; it returns a button row or nil. (Shelf hook pending: see below.)
- Loaded at start (add `pdfepub = true` to EAGER in `patches/2-lazy-plugins.lua` on the device): a lazy stub would have no buttons. Its init only registers the row.

## How
- `convert.lua` runs in a subprocess (`Trapper:dismissableRunInSubprocess`; tap cancels). MuPDF `getPageText` per page,
  TOC and metadata, then `logic.lua`, then `epub.lua`, zipped with `ffi/archiver` (mimetype first, stored) to `.tmp`, renamed.
- `logic.lua` (pure): joins touching words ("I’" + "m"), drops page numbers and running heads (edge band, repeats),
  body metrics (median line height, left/right edges), headings by line height (≥1.12× h2, ≥1.6× h1), short-line
  title pages become h1 (not quoted epigraphs), paragraphs by gap / indent / short line, carry-over across pages,
  de-hyphenation. Chapters from top-level TOC entries, else from headings (stacked headings open one chapter).
- `epub.lua` (pure): EPUB 3 with nav.xhtml and toc.ncx; kepub wraps each paragraph in a `koboSpan`.
- `has_text` is cached per path and mtime for the session; the check opens up to six pages.
- Text only: images and tables are not carried over. A 147-page book converts in about 2 s on the Aura ONE.

## Test
`luajit pdfepub/logic_test.lua` (Mac). Real check: long-press a text PDF on the Kobo.

## Pending
- Shelf (modern UI) hold grid: a convert icon, in place of the X or the reset icon (Lukas to pick).
