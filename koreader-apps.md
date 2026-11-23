# Building a KOReader app (playbook, 2026-11-18)

Learned from three apps built in one day: Claude chat, Word search, Paint. Read this before starting a new plugin app; drawing and touch details are in `koreader-patches.md`.

## Start
- Read one sibling plugin (`wordsearch` for a full-screen game, `claudechat` for a reader add-on) and the koreader-src files you need in one batch. Word search was written about 4 minutes after that one read.
- Settle anything external first: auth, a Mac relay, a server. The chat's real-reply test sat blocked about 8 minutes across four wrap-ups waiting on login.
- Branch `feat/<app>` from `main`, not from whatever is checked out. If another session owns the main checkout, `git worktree add ../ereader-<app>` and never switch branches there.
- `brew install luajit` up front. Paint ran three slices without it, so nothing could be syntax-checked or replayed on the Mac.
- Shell helper: `k(){ ink -d kobo "$@"; }`. `K="ink -d kobo"; $K shot` fails in zsh ("command not found"), since zsh doesn't word-split.

## Layout (every app ships all of it)
- `<app>/<app>.koplugin/{_meta.lua, main.lua, logic.lua, <data>.lua}`, `<app>/logic_test.lua`, `<app>/<app>.md`, one `_index.md` row.
- `logic.lua` has no KOReader requires: rules, generation, recognition, math. Test it with `luajit <app>/logic_test.lua` (seeded invariants, golden tape). 2400 Word search boards in 0.1 s caught a placement bug before the device.
- Split `main.lua` before ~600 lines. Paint's grew to 1000, and each new chat re-read all of it, about 100K tokens before the first edit.
- Shelf Apps tile by default, not only the Tools menu (he asked "is this in Apps?"). Add a Tabler outline icon (24 px, stroke 2, `currentColor` → `#000000`) as `shelf/shelf.koplugin/icons/shelf.<name>.svg`, then `if self.ui.<app> then tiles[#tiles+1] = self:appTile(size, "<name>", "<Label>", fn) end` in `buildApps`. Shelf may be dirty from another session: check `git status` first.
- State lives in `G_reader_settings` (plain table, flushed after each meaningful change and on close). Home screen offers Continue. Save after the refresh, not before it, so the save never delays the paint.
- The plugin instance from `ink eval`: `(require("apps/filemanager/filemanager").instance or require("apps/reader/readerui").instance).<app>`. FileManager is nil while a book is open, and opening from there can put the app under the book.
- `CHANGELOG.md` and `MERGE-CHECKLIST.md` are gitignored. Don't `git add` them, or the chained commit aborts.

## UI rules he set
- Mock first (HTML or SVG, saved in the repo, path named in the handoff) and get an OK before wiring. For looks (a logo, icons), render 2 or 3 variants for him to pick.
- Calm, slim icon strip; options in a popover per tool, rare actions (Save, Open, Clear) behind one menu.
- Input apps react on finger-down with no full repaints. Pure black and white: threshold every frame, so A2 shows it exactly and nothing flashes. Pencil-like live strokes. Keep the shape of the user's stroke when snapping (move it onto the target, straighten only as needed).
- Progress as shapes that fill (hollow squares), not a bar plus "N left".
- Network never blocks the UI: every request, download and upload runs in a subprocess (`FFIUtil.runInSubProcess`, polled with `scheduleIn`; see `Bookdrop.*Async` in the Shelf or the Books app's `net.lua`). The screen always says in words what it is doing and why it waits: "Turning on Wi-Fi…", "Getting a code…", "Downloading X… 1.2 MB", "Can't reach X. Retrying in 5 s." Never a screen that looks frozen. KOReader's own Wi-Fi start blocks a few seconds: show the status and `forceRePaint` before it (2026-11-22).
- On an open question he usually types a message instead of answering a picker: pick the default, say it in one line, go.

### House style (2026-11-23, binding for every app and panel)
- Research the best examples of the kind of app first; take the best idea from each.
- Paper cuts: no rounded corners. One stroke width for icons and one border width everywhere.
- A2 black and white by default; menus react at once, with the least possible redraw.
- Buttons look raised: a solid bottom shadow. Sliders: small dotted ticks every 10 or 20 %, or a solid tick per step when there are few states.
- No wasted space, nothing overlapping. Elements aligned to each other, one padding and margin scale, text baselines aligned with the elements beside them. Icons, with a word when needed, over text. Show only what matters now. Elements keep their place, so redraws stay small.
- Fonts: serif, four sizes only (title, subtitle, normal, small), the same in every app. Themed apps may use a fitting font, same sizes.
- Non-fullscreen apps share one top bar: back arrow, app name, time, indicator icons. Long press on an item: tooltip or more options (remove, share…). Use taps, long presses, swipes, pinches, two-finger swipes and rotates where they fit.
- Themed apps are built from their own elements (Minesweeper: the game's mine is its icon and title, buttons look like cells). Games show a stat that builds investment, as icons (fields finished, mines defused, cells opened).
- App icons and larger art: rich detail, not bare minimal SVGs.
- Own shared keyboard, never KOReader's: numbers (one compact line), letters (QWERTY) or full; big simple keys for imprecise touch.
- Play to e-ink: avoid real-time motion; when needed, fake fluidity (style, predictive smoothed touch). Animations that render in one A2 pass: letter-by-letter text, noise dissolve, ripples, random time offsets.
- Content text (long texts) is selectable like a book: copy, highlight, dictionary, Claude explain.
- Never frozen, never silent: every long job runs off the UI thread and shows state (changing icon, bar or toast); every input is acknowledged. No internet or a dead provider must not break anything: fall back to a simple substitute, log the error, show it, keep the UI alive.
- Details (2026-11-23 review): button shadow exactly as wide as the button; bold serif so text weighs like the 2 px lines; slider ticks inside the bar as dotted lines of line weight (white over the fill); toggles are slide switches marked I and O; top-bar icons (back chevron, Wi-Fi, battery) one size and stroke; stroke width equals the gaps and padding inside icons; no miniature or overlapping elements; no hints about what a tap does, the control must say it.
- Size parts by physical density, not screen width: the Kindle's sizes are right, the Kobo's 300 dpi needs the same millimetres. Steppers step 1, then 5 on a quick run; values in the native range (0..255 for light strings). Picker rows are one segmented element, not separate buttons. Short labels (W Y O R) where words crowd.
- Component library: `glow/glow.koplugin/kit.lua` (paper kit) holds the house-style parts; new apps start from it, and it moves to a shared place when a second app uses it.
- LED (RGB): red error, orange autonomous dev traffic, faint green charging, periodic green blink when full, cyan downloading, blue syncing.
- Test on the Mac in the KOReader emulator; the reader only for the final manual check.

## Dev loop
- Pure logic on the Mac, the reader only for touch, panel and look. "Why are you testing every time on the real tablet?"
- One shell line per check: push or `ink reload`, `ink eval` setup, input, one `ink shot` at the end. No `sleep`: reload, time and eval return once settled. Paint kept adding `sleep 1.5` after he complained.
- Push one file: `ink sh "cat > <koreader>/plugins/<app>.koplugin/main.lua" < file`, then `ink reload <app>` (about 140 ms).
- Lua syntax check: `luajit -bl file.lua >/dev/null`, or after a reload `ink log 40 | grep -iE "error|traceback"`.
- `ink eval` code must not start with an assignment (`_G.X = {}` gives "'<eof>' expected"): start with `local`, `return`, or wrap it in `do … end`. Multi-line code: `ink eval - <<'EOF'`.
- `ink eval` output can carry an extra line: quote it, and pick fields with `head -1`, before passing it to `ink tap`.
- Test a handler by calling it directly (`ui.claudechat:onSteer("example")`). If the call works but the tap doesn't, something sits on top. List `UIManager._window_stack` before chasing the bug: a leftover Paint widget ate the chat's taps, and another session's book kept closing Paint.
- To debug a hook, wrap it so it appends to a `_G` log, then `ink eval 'table.concat(_G.LOG," ")'`; restore the original afterwards.
- Don't end a test with `ui:onClose()` or `ink restart` after closing KOReader yourself: with no file manager underneath, KOReader quits and the Kobo drops off Wi-Fi (several rescans). Close your widgets, delete test files, leave the reader open.
- Backends: a 20-line Python mock server that writes the last prompt to a file lets the whole UI be tested without the real service. Wait on the backend's log or page count, never a fixed 20 to 30 s sleep (a real reply takes about 4 s).
- For human-only checks (feel, multitouch), write `<app>/checklist-sliceN.md`: short, numbered, expected results.

## Seeing the screen cheaply
- Mocks: send the SVG itself to the panel (SendUserFile, render). qlmanage crops an SVG thumbnail to a square and cost three rounds (2026-11-20).
- Pulling a device file with `ink sh cat` under an agent stops at 150 lines: prefix `INK_ALL=1`. Check the device copy of Shelf before overwriting it: it can be newer than the branch.
- Check state as text first: `ink eval` returning page numbers, a mode, a window-stack name list. One line, against an image.
- Find tap targets by probing, not by reading pixels: scan `ui.link:getLinkFromGes({pos = Geom:new{x=…, y=…, w=0, h=0}})` over a grid and return "x y".
- Pixel questions: `bb:getPixel(x, y):getColor8().a` in hex settles it in one call where a zoomed shot stays ambiguous.
- Cut table dumps: `| cut -c1-600`. A `pairs(widget)` dump of ReaderUI is hundreds of keys.
- No PIL on the Mac: crop and zoom with `sips -c H W --cropOffset Y X` and `sips -Z`.
- When the owner is reading, render the app off screen: `paintTo` a `Blitbuffer.new(w, h, Screen.bb:getType())`, write a PNG, pull it.

## Handoffs between slices
- Carry: plan path, branch and worktree, mock file path, settings schema, function anchors for the big files ("`onPan` near line 410"), the next step, and which checks still need him.
- Write lessons into this pack at the end of each slice, not once at the end of the app.

## KOReader extension points found
- In-book links: a custom scheme (`<a href="claude:deeper">`) caught by wrapping the instance's `ReaderLink.onGotoLink`. `showLinkBox` is never reached for it. Check a hook landed with `rawget(ui.link, "onGotoLink")`.
- Selection buttons: `ui.highlight:addToHighlightDialog(id, fn)` and `ReaderDictionary:addToDictButtons`. Ids sort alphabetically, so prefix an index (`"claude_" .. i .. "_" .. id`).
- crengine HTML: state in a leading `<!--app {json}-->` comment survives renames. `page-break-inside: avoid` keeps a button row on one page. `white-space: nowrap; hyphens: none` keeps link labels whole. Jump with `doc:getPageFromXPointer("#id")`.
- `JSON.decode(s:gsub(…))` passes gsub's count as a second argument and fails silently: put the gsub result in a local first.
- No `drawNow` on widgets: force a repaint with `UIManager:setDirty("all", "full")`.
- Cut UTF-8 safely: `s:gsub("[\192-\255][\128-\191]*$", "")`.
- Pan events arrive duplicated, and "touch" and "tap" both fire: draw once per `nextTick`, not once per event.
- Raw multitouch: set `Device.input.gesture_detector.feedEvent` as an instance field to see contacts before gestures, pass non-canvas contacts to the class method, clear the field on close. Map coordinates with `translateCoordinates` and `Screen:getTouchRotation()`; fake events need the same transform. The Aura One panel tracks only 2 contacts: a third finger takes the second's slot.
- A2 can't show greys: light ink is invisible while drawing. Draw it black live and let the clean-up pass turn it grey.
- Bucket fill: FFI scanline over the BB8 `data` pointer, walls at 0x80 so anti-aliased edges hold.
- Icons: `ImageWidget` renders the SVG into a white BB8 tile; cache the tile per widget.

## Mac helpers
- A LaunchAgent can't read `~/Documents`: `install` copies the script to `~/.local/bin` and the agent runs that copy.
- `claude setup-token` headless: Python `pty.fork()` fed by a FIFO (`script -q` fails on a socket). Its token wraps across lines: after stripping newlines, cut at "Store" and check the length. A 401 with a token that looks fine means glued text.
- SVG on the device goes through NanoSVG: `clipPath` is ignored and its shape is filled black. Clip in the generator instead, and check vector art rendered on the device before approval (sleep screen eye, 2026-11-21).
- Drive dialogs in checks with `ink eval` calling a button's `callback`; blind taps after a widget closes land on the library and open books.
