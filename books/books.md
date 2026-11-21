# Books

KOReader plugin: search and browse public-domain books (Project Gutenberg through the Gutendex API) with covers, and download an EPUB in one tap. Tools menu > Books, or the Books tile in Shelf's Apps. Source: `books.koplugin/`. Mock: `mock.html` (468x624, home, grid, detail).

## Use
- Home: search field (virtual keyboard), recent searches, two shelves (Popular, Recently added), up to four cached popular covers, topic chips (Fiction, Science fiction, Mystery, Philosophy, Poetry, Children, History, Adventure). Language chip top right.
- Results: 3-wide cover grid (title in serif, author, a check when already downloaded) or a list (small cover, title, author, download count). Header: back, view toggle, sort (Popular, Title, Author, Newest), language (default from the device language, All, English, French, German, Spanish, Italian, Portuguese, Dutch, Finnish, Russian). Swipe left/right or footer arrows turn pages; a swipe past the last loaded page fetches the next Gutendex page (32 books). Footer shows "page / pages+" and the total.
- Sorting: Popular and Newest (Gutendex `sort=popular|descending`) are server side and refetch; Title and Author sort the books loaded so far (articles ignored, accents folded, author by last name). The language filter is server side (`languages=`) and checked again client side.
- Detail: large cover, title, author with years, download count, language, size once downloaded. "Details" toggle shows subjects and the Gutenberg number. Download, or Open and a trash icon when saved. A tap on the status line or Cancel stops a download; leaving the page cancels it.
- Download: EPUB link preference `epub3.images`, `epub.images`, `epub.noimages`, any epub. Saved as `Author - Title.epub` (illegal characters dropped, subtitle after `;` or `:` dropped, 120 bytes max, ` (2)` on a clash) in `<home>/Books` (Kindle: `/mnt/us/documents/Books`, or the `books_dir` setting). The cached cover is copied beside it as `Author - Title.jpg`. Gutenberg's own EPUB carries its cover, which Shelf extracts.
- Offline: pages seen in the last 6 hours load from disk at once; older ones are used when offline with "Offline · saved copy" in the footer. Covers come from the cache.

## Files
- `main.lua`: plugin entry. `open()` shows the browser (one instance), `openQuery({search=..})`, Tools menu item. Reload clears the `books_plugin/*` module keys.
- `logic.lua`: pure Lua, no KOReader requires. URL building, Gutendex result to record, EPUB pick, sorting, language filter, merge, pagination, file names, cache key, freshness, cover retry, LRU trim list, number and size text, recent searches, query labels.
- `store.lua`: disk and settings. API cache, cover cache (touch on use, trim), download folder and records.
- `net.lua`: every transfer runs in a forked subprocess (`FFIUtil.runInSubProcess`) writing a `.part` file that is validated (JSON, JPEG, ZIP magic) and renamed; the UI polls every 0.3 s, so a slow server never blocks. Redirects are followed by hand (LuaSocket skips https ones). Timeouts: page 15/40 s, cover 8/20 s, book 20/300 s. Wi-Fi comes up through `NetworkMgr:runWhenConnected`; with Wi-Fi off and a stale copy cached, the copy is shown instead of asking.
- `feed.lua`: mixin for the browser: load a page (cache, then network), merge pages, fetch covers for the page on screen and the next, quiet warm-up of the home strip. Answers from an older request are dropped (`token`).
- `kit.lua`: widget base (mock units, one unit is screen width / 300, hit list, text, cover frame).
- `browser.lua`: home and results. `detail.lua`: the detail page and download.
- `icons/`: fine-line SVGs, stroke 1.5, 24 px, `#000000`; `.on` variants are white.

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
- Written on the Mac without the device, 2026-11-21. gutenberg.org and gutendex.com were down for maintenance (503 and timeouts) all session, so the API shape was not checked live: `fixtures/search_page1.json` is composed by hand from Gutendex's documented schema (id, title, authors with birth/death year, subjects, languages, formats, download_count; `next` is a URL with `page=N`). Replace it with a real response when the API is back and rerun the test. Layout code was run against stubbed widgets only; nothing is verified on the Kobo or Kindle yet.
- Gutendex `sort=descending` is by Gutenberg id, which tracks "recently added" closely but not exactly. Gutendex has no size field, so size shows after the download.
- Plugin-local modules load by path under `books_plugin/<name>` because `logic` is also the name of other plugins' modules.
- Standard Ebooks (OPDS) was left out: its full feeds need a patron login.
