# Paper kit

The shared component library for every paper-style KOReader app (rules in `ui-style.md`). Ships as the plugin
`paperkit.koplugin`, which does nothing on its own; apps require `paper.*` from it.

## Parts
- `paper/kit.lua`: `Kit.new(icon_dir)` — units sized by DPI (351 units = the Kindle's 600 px at 167 dpi), the four
  text sizes (a number in place of a role is a pixel size, for content scaled by its own layout such as board letters), icons (`iconFile(name)` for KOReader widgets), box, patterns, ticked bar, stepper button (a small flat square), toggle, segments, app tile (icon over a label), the top bar, and
  `Kit.Input` (taps and holds get x and y, steps, drags; repaints refresh only changed pixels, A2 for black and white).
- Button tiers (`ui-style.md`), one raised action per screen:
  - primary `button(bb, x, y, w, h, label, sub, on, disabled)`: raised (solid shadow exactly as wide); label centred or
    over a small second line; on = inverted; disabled = dotted frame, no shadow (keeps the shadow's room).
  - accent `accent(bb, x, y, w, h, label, { icon, sub, on, disabled })`: flat frame, no shadow, sized to the label (and
    icon, or the small `sub` line under it: Sleep screen's Choose picture) with G each side, at least the touch size (`square`: side h, for − and +), centred in the space given; returns the frame (the hit rect).
  - icon `iconButton(bb, x, y, w, h, icon, on, disabled)`: a small flat square, side the space's shorter edge,
    centred in it (24-unit icon from 40 units up, else 20).
  - `dotted(bb, x, y, w, h)`: the disabled frame. `raised` and `box` stay for panels and tiles.
  - `switch(bb, x, y, w, h, items, chosen, cols)`: every choice whose states exclude each other (bottom nav, model,
    effort, sort, layout…): one raised frame split into segments, the chosen one inverted. Items are icon names or
    `{ label = text }`; `cols` wraps many options into rows of height h inside the one frame, shared evenly (Books' 10 languages in 4
    columns: 4, 3, 3), so no option sits alone on a full-width row.
  - A bare icon is not a button: give it a frame (accent with an icon, or an icon button) or leave it inert.
- `paper/page.lua`: `Page`, the full-screen base screen. Set `title` (`icon`, a themed mark before it; `actions`, icon names for the bar),
  override `paintBody(bb, top)`, add taps with `self:target(rect, tap, hold)`. `onBack` closes by default;
  `onAction(i)` gets the bar's action taps; `menu` (an icon name) puts a foldout icon at the far right and `onMenu()` gets its tap.
  A page can host a KOReader widget in its body by painting it there (Claude chat's view paints a bare `HtmlBoxWidget` and passes it the body's holds for text selection).
  Row actions go inline in the row (Claude chat's chats: a hold shows pencil and trash icon buttons at the row's right; trash becomes Delete + x), never a popup. Call `Page.init(self)` and `Page.onCloseWidget(self)` from overrides.
  `Kit.Input.mix` copies the input handlers onto the instance, so a page that takes raw gestures (Word search
  strokes) sets its own handlers after `Page.init` and falls back to `Kit.Input.onX` when it doesn't use them.
  Up or down swipes along the left or right edge run the reader's Gestures plugin actions there (frontlight, warmth) on every page (`Page:onGesture` before the page's own handlers); a page whose input is strokes or swipes sets `edge_swipes = false` (Sudoku, Crossword, Word search, Snake, the keyboard).
- `paper/keyboard.lua`: `Keyboard.ask{ title, icon, hint, text, enter, layer, allow_empty, multiline, choices,
  onSubmit(text, picked), onCancel() }`, a Page for text input (KOReader's InputDialog replaced). Field under the bar
  (cursor; tap moves it to the nearest gap, hold clears), with clear beside it as an x icon button (dotted while empty), keys at the bottom filling up to 60 units a
  row: QWERTY with shift and backspace (no numbers line: a long press on a letter types the alternate shown small
  in its top right corner, Q..P = 1..0, A..L = @ # & * - + = ( ), Z..M = ? ! ' " , . /; the symbols layer keeps a
  numbers line and the rarer symbols), `?123`/`ABC` layer key, space, enter (icon `enter`, default
  search; `check` to save, `send` to send). `layer = "symbols"` starts on symbols (addresses). Keys are flat cells
  of one grid split by thin lines (no raised buttons, shadows or gaps; each cell is its whole hit area; a shorter
  row's end cells stretch to the edges while labels stay over their columns).
  `multiline`: the field wraps words in normal-size text, grows a line at a time to as many lines as fit above the
  keys (the keys keep one place, sized once to leave room for three lines), then scrolls to keep the cursor's line
  in view; a tap moves the cursor to the nearest gap on the tapped line, an up or down swipe on the field moves it a
  field's height of lines; the bottom row trades some space bar for a newline key (`corner-down-left`).
  `choices = { { key, label, options = { {id, text} }, value } }`: a line right above the keys shows the picks
  ("Opus · High · Short"); a tap on it or on the `adjustments` icon at the bar's right opens a foldout over the keys
  (the field stays in view) with a row of buttons per choice (the picked one inverted; stays open while picking, a tap
  outside closes it); `onSubmit` gets the picks as `{ [key] = id }` (Claude chat's compose: model, effort, reply length). Holds: a letter types
  its alternate (a capital where it has none), backspace deletes a word, shift locks (lines icon). Back cancels. It closes before calling
  `onSubmit`, so the callback can show the next screen or reopen it (Shelf's send code does on a wrong code).
  Swipe typing (letters layer): a touch that leaves its letter's key is a swipe; the trail shows live (`paper/pen.lua`,
  A2), and on lift `paper/swipe.lua` decodes the path and types the best word with a space after it (and one before
  unless after a blank; shift once capitalises it, lock writes capitals). The 2-3 candidates show in a strip of flat
  cells right on the keys (the typed one inverted; room kept, so nothing moves; only there while the word is open);
  a tap on one swaps it in. Right after a swipe, backspace takes the whole word, space adds no second space, and
  punctuation or enter take the auto space back. A trace that never left its key (or too short to read) is a tap on
  it; a still hold still types the alternate. `learn = true` (prose fields: Claude prompts and rename, Typewriter,
  book searches; not codes or addresses) adds the submitted text's alphabetic words to the personal list
  (`paper_swipe_words`).
  `secret = true` (Wi-Fi passwords): the field draws a dot per character, an eye icon button left of clear shows the
  text (struck eye hides it again), and swipe typing is off.
  Empty or blank text doesn't submit unless `allow_empty`. Refresh: every tap repaints through `Kit.Input`, so the
  diff sends only the changed pixels: a letter is one small UI refresh of the field; shift or a layer change
  refreshes each changed key label separately, nothing else.
- `paper/timepick.lua`: `TimePick.ask{ title, icon, minutes, onSubmit(minutes), onCancel() }`, a Page for a time of
  day (KOReader's DateTimeWidget replaced; Shelf's light timer). Direct input, no spinners: the 24 hours as one kit
  switch in 6 columns, the minutes in fives as a second, then the primary button "Set 07:30" with − and + accent
  squares either side for single minutes (step targets: hold repeats, rapid taps step 5 and 10; wraps past midnight).
  The six switch rows share the screen below the bar, cells at most square. Back cancels; it closes before `onSubmit`.
- `paper/toast.lua`: `Toast.show(text, { timeout, sticky, buttons, onClose })`, a raised card dropped from under the
  top bar, centred, with a white margin of G (KOReader's InfoMessage and small ButtonDialogs replaced). Text wraps in
  normal size, `\n` breaks a line. Without buttons it is a KOReader toast: any input closes it (unless `sticky`) and
  still reaches the screen below. `buttons = { { label, fn } }` adds a row of accent buttons and makes it modal: a
  button closes it, then runs fn; a tap outside closes it. `t:set(text, timeout)` repaints it in place (progress);
  `t:close()`. Rows are `Page.drawCard`'s. Confirms of a row action stay inline in the row (Books' trash), not here.
- `paper/networks.lua`: `Networks.show()`, the Wi-Fi network list (KOReader's NetworkSetting replaced), opened by the
  Wi-Fi card's Networks row. Header: what the list is doing ("5 networks", "Scanning…", "Wi-Fi is off") and a Scan
  accent button (refresh icon; dotted while scanning). One row per name (the strongest access point): signal bars
  (`wifi-0`..`wifi`), name, then fixed slots: a check on the connected one, "Saved" on a known one, the join's progress
  ("Connecting…", "Authenticating…", "Getting an address…") on the joining row only, and a lock when secured. Connected
  first, then strongest, then by name; a footer pager and left/right swipes past one page. A tap joins: open and saved
  networks at once, an unknown secured one opens `Keyboard.ask{ secret = true }` (WPA: 8+ characters, else it reopens
  with a toast), WEP gets a toast. The result is a toast; a typed password that fails is not kept. A hold on a saved or
  connected row puts a trash icon button at its right, which asks Forget + x in the same row (forget disconnects a
  connected one). The device work sits behind `Networks.backend` (`on`, `scan`, `connect`, `forget`): KOReader's
  `NetworkMgr` (`getNetworkList`, `authenticateNetwork`, `obtainIP`, `saveNetwork`, `deleteNetwork`,
  `disconnectNetwork`; their own InfoMessages swallowed and shown in the row instead). Those calls block like
  KOReader's own list; the row paints its state first. On the emulator set `Networks.backend = Networks.fake(list,
  { [ssid] = password }, delay)`. With Wi-Fi off, `Page.showNetworks` lets KOReader turn it on (scan, join a saved
  network) and, for that one call, maps its list module to this page, which then opens with that scan.
- `paper/netlist.lua`: the list's pure parts, no KOReader requires; `luajit paperkit/netlist_test.lua`. `rows(scan)`
  (one per name, hidden dropped, sorted), `bars(quality)` 0-3 (NetworkManager's steps, the two weakest merged),
  `icon`, `secured(flags)`, `known`, `action(net)` (connect, password, unsupported, connected), `markConnected`.
- `paper/keys.lua`: the keyboard's layouts and editing state (UTF-8 characters, cursor, layer, shift), no KOReader
  requires; `luajit paperkit/keys_logic_test.lua`. `Keys.new(text, layer, multiline)`; the multi-line field's pure
  parts: `Keys.wrap(chars, measure, w)` (lines as char ranges; newlines end lines, a wrap space hangs on the earlier
  line, an overlong word splits by characters), `lineOf`, `lineSpan`, `nearest` (tap to cursor) and `scroll`.
  `Keys.new(text, "puzzle")` is capitals plus backspace only. Another page can draw the keys: set `page.keys`,
  `page.paintKey = Keyboard.paintKey` and `page:onKey(key, hold)`, then `Keyboard.paintKeys(page, bb, top)` (Crossword).
- `paper/swipe.lua`: the swipe decoder, no KOReader requires; `luajit paperkit/swipe_test.lua`. SHARK2-style: the
  path (key units: x in key widths, y in rows) and each candidate's key-centre path resample to 32 points and are
  compared by shape (centred, scaled) and location, plus start and end against the word's first and last keys, with
  the word's frequency (Zipf on list rank). Candidates are words whose first and last keys lie near the path's ends
  and whose ideal length fits; the end and frequency terms bound the score, so only a few hundred get the full
  comparison. `Swipe.new(rows)`, `dec:decode(pts, 3)` (best first), `Swipe.learn(word)` (a personal word ranks like
  list rank 50 / uses, and new words become swipeable), `Swipe.personal()` round-trips them. The list,
  `paper/words/en.txt`, is 40,000 words most frequent first (SCOWL words ranked by OpenSubtitles counts, contractions
  rejoined; CC BY-SA 4.0, notices and licences in `paper/words/`; rebuilt by `paperkit/swipe_words.py`); it loads once,
  from the first keyboard's open, in 5 ms CPU slices 20 ms apart (`Swipe.loadSome`; 20 ms in all on the Mac, about
  0.2-0.4 s on the Kobo), so taps never wait; a swipe before then decodes against the part loaded and the personal words. Synthetic set (400 of the 3000
  commonest words, seeded scatter, cut corners, jitter): careful swipes 74% top-1, 94% top-3; sloppy 62% / 87%;
  ideal paths 90% / 100% (the misses share a path: setting/seeing, its/is). 0.3 ms a decode on the Mac warm, worst
  2-4 ms (about 5-60 ms on the Kobo); the first decodes of a bucket build its templates (worst ~10 ms on the Mac).
  Keyboard tape: `paperkit/swipe_emu_test.lua` (`./emu test paperkit`).
- `paper/clock.lua`: whether the device time can be trusted (year guard, then `Clock.check()`, one HEAD comparing
  with bookdrop.cc's `Date`, which Shelf runs once Wi-Fi is up). The top bar hides the clock while it can't be.
- `paper/ink.lua`: handwriting recognition, no KOReader requires; `luajit paperkit/ink_test.lua`. A $P point-cloud
  recognizer: strokes (flat `{x1, y1, x2, y2, ...}`, any units, y down) resample to 32 points, scale by the larger
  side and centre; each point also carries its line's undirected direction (weight `Ink.ANGLE`), so a D's straight
  back and an O's round side differ; stroke order, direction and count still don't matter. `Ink.new{ templates =
  Ink.digits() or Ink.letters(), labels = Ink.set("123456789"), samples }`; `labels` is the reader's own label set
  (the default `allow`), so a digit sample never answers in a letter grid; samples load and save whole, every app's.
  `rec:recognize(strokes, allow, keep)` gives `label` (nil under `Ink.THRESHOLD`), `score`, `second`, `ranked`. 30+
  candidate templates first go through a coarse pass at half the points; its 8 best labels get the full match.
  `rec:add(label, strokes)` teaches a personal sample (4 kept per label, oldest dropped); `rec:samples()` / `samples =`
  round-trip them through settings (`paper_ink_samples`, shared by every app). `Ink.isScribble(strokes, turns)` spots
  an erase zigzag (3+ sharp reversals, ink 2x longer than its size; letters pass `Ink.SCRIBBLE_TURNS_LETTERS` = 5,
  since M and W turn back three times). Templates are data: `paper/ink_digits.lua` holds 0-9 written the common ways
  (1 with and without flag and base, open and closed 4, 7 with bar, three 9s...), `paper/ink_letters.lua` A-Z
  capitals (48: two-stroke and one-stroke shapes alike, G with and without spur, three Ms, serif and plain I...).
  Synthetic set (seeded slant, aspect, shear, wobble, jitter, trimmed and reversed strokes, read against templates
  and a separately written hand-like set): digits 98.4% / 99.0% right, 1/7, 4/9, 5/6, 3/8 confusions at most 1.9%;
  letters 96.0% / 92.8%, hard pairs (O/D/Q, U/V, C/G, I/T/L, E/F, M/N/W, P/R/B, S/Z, H/N, K/X) at most 7.5% (R read
  as P); about 1.1 ms a read on the Mac for either set (about 11-22 ms on the Kobo, more with many personal samples).
- `paper/pen.lua`: a live ink trail for a Page: `Pen.new(page, r)`, `pen:line(x1, y1, x2, y2)` paints a round-ended
  segment straight into the screen and sends the batch's box as one A2 refresh on the next tick; `pen:stop()` drops
  a pending batch. The trail isn't part of the page, so the next Kit.Input repaint diffs it away. KOReader only
  starts a pan after 35 dp, so a page taking pen strokes lowers `Device.input.gesture_detector.PAN_THRESHOLD`
  while it is active and restores it on close (Sudoku, Crossword), and listens for `multiswipe` (a fast stroke that turned).
- `paper/icons/`: Tabler icons, unprefixed names. `Kit.new(dir)` looks in an app's own folder first, then here.

## Live top bar
Back chevron (`{ back = false }` drops it on a home screen), optional icon (`{ icon = name }`) and title; action icons; clock, Wi-Fi, battery icon and
number. `topBar` returns the back, Wi-Fi, battery, menu and action rects; `opts.menu` puts a foldout icon (settings) at the very right; a long title drops to the subtitle size (same baseline) and only then is cut with an ellipsis before the right-hand items. Text helpers: `fit` (ellipsis cut), `wrap` (lines, last one cut), `lineHeight`; `image` paints a picture file fitted in a box (cached; `freeImages` on close). No polling: the clock repaints at
each minute boundary (one scheduled task, dropped on suspend, rescheduled on resume); Wi-Fi and battery repaint on
`NetworkConnected`/`NetworkDisconnected` and `Charging`/`NotCharging`. A repaint only happens while the page is on top.
Indicator cards: a tap on the clock, Wi-Fi or battery (`topBar` returns `clock`, `wifi`, `battery` rects) drops a
raised paper card from under the bar at the right: clock = time, date, uptime (from `/proc/uptime`, hidden where
missing); Wi-Fi = Wi-Fi with an I/O slide toggle and a Networks row (the kit's Networks page, `paper/networks.lua`) on readers with a Wi-Fi
toggle (the emulator has none), and the network name, "Not connected" or "Off"; battery = charge %, Charging / Full /
On battery, and a ticked bar; light (opened by an app's sun action, Shelf) = brightness and warmth bars, tap or drag
sets them. Another indicator tap switches cards, the same one or any tap outside closes it; while open the body takes
no input. Kit.Input's pixel diff refreshes only the card's rect (A2 for its black and white). `Page.card` holds the
open one. `Page.cardLines(ctx)` builds the rows (needs only `ctx.card`, `ctx:refresh()` for async changes and
`ctx:toggleCard()`); row kinds: text, label + toggle, label + chevron, bar (icon, set), kit switch (pick), accent
buttons. An app appends its own rows, then `Page.cardSize(kit, lines, W)` (200 units, wider when a switch's or buttons' words
need it) and `Page.drawCard(kit, bb, x, y, w, h, lines)` paint it and return the tap (and bar drag) targets. Shelf
paints its own bar and uses these for all four cards, adding auto light to the light card and power save to the
battery card.

Pictures and paging: `image` paints a picture fitted in a box from a small cache; `hasImage` / `loadImage` let a grid
paint frames first and decode on the next tick (Sleep screen's picker). `pager(bb, x, y, w, h, label, first, last)` is
the footer pager: "2 / 5" between chevron icon buttons, dotted at an end; returns prev and next rects (nil at the
ends) and the left chevron's x (Books, Sleep picture).

## Using it from an app
While a plugin loads, KOReader's `package.path` holds only that plugin, so the app adds the kit at the top of
`main.lua`:

    local DIR = debug.getinfo(1, "S").source:match("^@(.*/)")
    local PLUGINS = DIR:match("^(.*/)[^/]+/$")
    if not package.path:find("paperkit.koplugin", 1, true) then
        package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path
    end

then `require("paper.page")`. `ink reload <app>` and `emu reload <app>` also drop `paper.*`, so kit edits land.

## Deploy
`ink install shelf` (or `paperkit`) puts it on the device; `emu` syncs every `*/*.koplugin`.
