# Books

KOReader plugin: search and browse public-domain books (Project Gutenberg through the Gutendex API) with covers, and download an EPUB in one tap. Tools menu > Books, or the Books tile in Shelf's Apps. Source: `books.koplugin/`. Mock: `mock.html` (468x624, home, grid, detail).

## Use
- Every screen is a paper-kit Page (`paperkit/paperkit.md`, `ui-style.md`): live top bar, one raised primary button per screen (Open or Download on the detail page), the rest flat accent buttons (topics, recent searches, Details) and flat icon buttons (trash, pager chevrons), black and white.
- Home: search field (opens the paper keyboard, `paper/keyboard.lua`; enter searches), two shelf tiles (Popular, Recently added), topic buttons (Fiction, Science fiction, Mystery, Philosophy, Poetry, Children, History, Adventure), one row of recent searches that fit, then up to four cached popular covers in the height left (none when too little is left). The bar's adjustments icon opens the filter page.
- Filter page: Sort (Popular, Title, Author, Newest) and Language (default from the device language, All, English, French, German, Spanish, Italian, Portuguese, Dutch, Finnish, Russian) as kit switches (one frame each; languages wrap four to a row, shared evenly: 4, 3, 3), the chosen one inverted; a tap saves; on close the browser refetches (language, server sort) or reorders (local sort). Swipe right closes.
- Results: title is the query. 3-wide cover grid (rows rounded to fill the body, covers no squatter than 1.2:1; title small on 2 lines, author with a check when downloaded) or a list (small cover, title, author, download count). Bar actions: filter, view toggle. Swipe left/right or the footer chevrons turn pages (a chevron is dotted where it can't go); a swipe right on page 1 goes home; turning past the last loaded page fetches the next Gutendex page (32 books). Footer: status left (Loading…, Offline · saved copy, Couldn't load · tap to retry), "page / pages+" centred, total right.
- Sorting: Popular and Newest (Gutendex `sort=popular|descending`) are server side and refetch; Title and Author sort the books loaded so far (articles ignored, accents folded, author by last name). The language filter is server side (`languages=`) and checked again client side.
- Detail: title in the bar; cover left (0.35 of the width, 2:3), title, author, years and a stat row (downloads, languages, size once downloaded) beside it. "Details" toggle shows subjects and the Gutenberg number. Download, or Open and a trash button when saved; the trash confirms in place (Remove with a trash icon where Open was, x where the trash was; was a ConfirmBox). Errors (no EPUB, folder not creatable) show on the status line. A tap on the status line or Cancel stops a download; leaving the page (back or swipe right) cancels it.
- Download: EPUB link preference `epub3.images`, `epub.images`, `epub.noimages`, any epub. Saved as `Author - Title.epub` (illegal characters dropped, subtitle after `;` or `:` dropped, 120 bytes max, ` (2)` on a clash) in `<home>/Books` (Kindle: `/mnt/us/documents/Books`, or the `books_dir` setting). The cached cover is copied beside it as `Author - Title.jpg`. Gutenberg's own EPUB carries its cover, which Shelf extracts.
- Offline: pages seen in the last 6 hours load from disk at once; older ones are used when offline with "Offline · saved copy" in the footer. Covers come from the cache.

## Files
- `main.lua`: plugin entry. `open()` shows the browser (one instance), `openQuery({search=..})`, Tools menu item. Reload clears the `books_plugin/*` module keys.
- `logic.lua`: pure Lua, no KOReader requires. URL building, Gutendex result to record, EPUB pick, sorting, language filter, merge, pagination, file names, cache key, freshness, cover retry, LRU trim list, number and size text, recent searches, query labels.
- `store.lua`: disk and settings. API cache, cover cache (touch on use, trim), download folder and records.
- `net.lua`: every transfer runs in a forked subprocess (`FFIUtil.runInSubProcess`) writing a `.part` file that is validated (JSON, JPEG, ZIP magic) and renamed; the UI polls every 0.3 s, so a slow server never blocks. Redirects are followed by hand (LuaSocket skips https ones). Timeouts: page 15/40 s, cover 8/20 s, book 20/300 s. Wi-Fi comes up through `NetworkMgr:runWhenConnected`; with Wi-Fi off and a stale copy cached, the copy is shown instead of asking.
- `main.lua` adds `paperkit.koplugin` to `package.path` at load; screens require `paper.page` and `paper.kit`. Icons all come from the paper kit's shared set (no own icons).
- `feed.lua`: mixin for the browser: load a page (cache, then network), merge pages, fetch covers for the page on screen and the next, quiet warm-up of the home strip. Answers from an older request are dropped (`token`). Its `refresh`/`refreshBody` calls are the Page repaint (only while on top; the browser re-paginates first).
- `browser.lua`: home and results (Page). `filter.lua`: sort and language (Page). `detail.lua`: the detail page and download (Page). Each sets its own `onSwipe` on the instance after `Page.init` (the kit's input mix copies one there).

## State (G_reader_settings)
- `books_language`: `auto` (default, resolved from KOReader's `language`), `all` or a code. `books_sort`: popular, title, author, newest. `books_view`: grid or list.
- `books_recent`: last 8 search terms. `books_dir`: optional download folder.
- `books_downloaded`: `{ [gutenberg id] = { path, title, author } }`; Open only shows while the file exists.
- Cache under `<data dir>/cache/books/`: `api/<key>.json` (cap 6 MB, 6 h fresh), `covers/<id>.jpg` (cap 40 MB, least recently used trimmed on open and after a cover batch), `covers/<id>.fail` (retry after 1 h).

## Test
`luajit books/logic_test.lua` runs against `fixtures/search_page1.json`: record parsing and cleaning, EPUB choice, sort permutations and orders, a golden title order, language filter, merge, pagination over many sizes, URL golden, file names (illegal characters, UTF-8 cut, golden), cache key collisions over 500 URLs, freshness, cover retry, LRU trim over 200 random sets.
Syntax: `luajit -bl books/books.koplugin/<file>.lua >/dev/null`.

## Dev
First install needs `ink restart`: `tar cf - books.koplugin | ink -d kobo sh 'cd /mnt/onboard/.adds/koreader/plugins && rm -rf books.koplugin && tar xf -'`. Then `ink -d kobo reload books books/books.koplugin`.
Open from `ink eval`: `(require("apps/filemanager/filemanager").instance or require("apps/reader/readerui").instance).books:open()`; a search: `...books:openQuery({search = "emma"})`; a topic: `...books:openQuery({topic = "poetry"})`.

## Status and gotchas
- Written on the Mac without the device, 2026-11-21. gutenberg.org and gutendex.com were down for maintenance (503 and timeouts) all session, so the API shape was not checked live: `fixtures/search_page1.json` is composed by hand from Gutendex's documented schema (id, title, authors with birth/death year, subjects, languages, formats, download_count; `next` is a URL with `page=N`). Replace it with a real response when the API is back and rerun the test. Paper-kit screens checked in the emulator 2026-11-23 against the fixture page and fake covers (Gutendex still unreachable); nothing is verified on the Kobo or Kindle yet.
- Gutendex `sort=descending` is by Gutenberg id, which tracks "recently added" closely but not exactly. Gutendex has no size field, so size shows after the download.
- Plugin-local modules load by path under `books_plugin/<name>` because `logic` is also the name of other plugins' modules.
- Standard Ebooks (OPDS) was left out: its full feeds need a patron login.
