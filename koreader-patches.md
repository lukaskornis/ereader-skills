# Writing KOReader user patches and plugins (learned 2026-11-15)

Applies to the Kindle and the Kobo. Verified on KOReader v2026.07.1.

## Before writing
- Read the on-device Lua, never guess: `ink sh 'grep -n PATTERN /mnt/onboard/.adds/koreader/frontend/...'` (on the Kindle, `/mnt/us/koreader`).
- The device has busybox grep: no `--include`, no `-P`. Use `grep -rn PATTERN dir` or `find … | xargs grep`.

## Patch files
- They live in `<koreader>/patches/N-name.lua`, run in name order, and are logged as "Applying patch" in `ink log`.
- The pack keeps them as `patch-name.lua`; `ink install patches` copies each to `patches/2-name.lua` and restarts.
- The first digit picks the stage: 0 once after an update, 1 early (before the UI), 2 late (UIManager ready, before FileManager or ReaderUI opens), 8 before exit, 9 on exit. Any other digit never runs, with no error (2026-11-15).
- Patch a module by requiring it and replacing a method on the class table. Instances inherit it through the metatable.
- A patch error shows an "Error applying patch" box and the rest of that patch is skipped. Always check `ink log` after `ink restart`.

## Adding a menu item
- Menu tables are rebuilt with `dofile` on every menu setup, and `MenuSorter:mergeAndSort` consumes `menu_items`. A hook after `setUpdateItemTable` finds nothing.
- Hook `MenuSorter.mergeAndSort` instead. Before you call the original, insert into `items.<id>.sub_item_table`. Example: `patch-fast-page-turn.lua`, which adds an item to `screen_eink_opt`.
- `G_reader_settings` is nil at stage 1; a patch that reads settings must be stage 2 (2026-11-15).
- For a checkbox setting with default on, use `G_reader_settings:nilOrTrue(key)` and `flipNilOrTrue(key)`; read it with `isFalse(key)` at the point of use, so the toggle works without a restart.

## Screen refresh
- Refresh types go through `UIManager:_refresh(mode, region, dither)`. Every `full_refresh_count` "partial" refreshes, one is promoted to "full". If you change the mode, keep that counter logic.
- On the Kobo Mk6: partial and ui are AUTO, fast is DU (monochrome), full is GC16. Details in `speed-kobo.md`.
- To change the waveform for one refresh type, replace `Device.screen.refreshUIImp` (or the matching `refresh*Imp`) and call `fb:mech_refresh(is_flashing, waveform, x, y, w, h, dither)`. Check the result on the panel with a phone photo: screenshots read memory, not the panel. GC4 corrupts the Aura ONE's screen.
- Devices without HW dithering (the Kobo Mk6) lose the dither hint in UIManager before the screen sees it. To spot an image view, check the top window's `widget.dithered` instead.
- Probe for speed work: wrap `UIManager.handleInputEvent` (gesture time), `UIManager._repaint` and `Device.screen.mech_refresh` with `ui/time` timers, and log through `logger.info`. Calling `fb:mech_wait_update_complete(fb.marker)` after a refresh adds the panel time. Remove the probe after: the wait blocks the UI.

## Measuring
- `ink time` measures until the framebuffer stops changing, so it covers rendering only. Panel waveform time needs the probe described in `speed-kobo.md`.
- Testing a UI change: `ink restart`, then tap your way to it, then `ink shot` and Read it. Crop with `sips -c H W --cropOffset Y X`, because the Mac Python has no PIL.

## Device shell gotchas
- In busybox 1.31 on the Kobo, `pkill -x` and `pgrep -x` never match. Use `killall NAME` or `pidof NAME`.
- After a restart, KOReader opens whatever was showing on exit: the file browser or the last book.

## Drawing and touch input (learned 2026-11-18, Paint plugin)
- Fast ink: paint straight into `Screen.bb` and refresh only that rect with `Screen:refreshA2(x, y, w, h)`; keep the real picture in your own `Blitbuffer.new(w, h, TYPE_BB8)` and blit it in `paintTo`. One AUTO refresh (`setDirty(widget, "ui", rect)`) about 0.35 s after the last stroke restores gray levels.
- Touch zones for a canvas: `touch` (finger down, with `ges.pos`), `pan` (pos is the current point), `pan_release`, `tap`, `swipe`, `hold`, `two_finger_tap`. Handle all of them or a stroke never ends cleanly. Tapping with two fingers fires `two_finger_tap` (used as undo).
- Real finger data on the Kobo Aura ONE (Elan panel): reports every 11 ms median, stalls to 150 ms, jumps up to 95 px between reports on fast strokes, hand drift 10 to 40 px from a traced shape. A fast line has few points. Draw raw straight segments live (no smoothing: it waves and gaps), then redo the stroke from its points when the finger lifts.
- Anti-aliasing: draw the stroke into a white scratch buffer as three whole-stroke passes (radius R+1 gray 0xC8, R+0.5 gray 0x70, R black), then `canvas:blitFrom(scratch, x, y, 0, 0, w, h, canvas.setPixelMultiply)`. Painting rings per sample instead of per pass lets each ring cover earlier black cores and the line turns gray noise.
- Undo: keep a copy of the canvas per stroke (`bb:copy()`, 2.4 MB each at this size, capped at 8) and blit it back.
- Disc stamping: one `paintRect` per row beats per-pixel code.
- Record real input to tune logic: log `{ms, x, y, is_start}` into a `_G` table from the touch handler, read it with `ink eval`, analyse on the Mac, then replay the same points through the widget with `ink eval - < replay.lua`. Draw guide shapes on screen and have the user trace them; synthetic `ink swipe` lines hide every real problem.

## ink eval, reload and test loop gotchas (2026-11-18)
- `ink eval` code that starts with an assignment (`_G.X = {}`) fails with "'<eof>' expected": start with `local` or `return`.
- A new plugin needs one `ink restart` before `ink reload NAME DIR` works ("plugin not loaded"). Reload leaves the old widget on screen; close it by flag in the same eval (`for _, w in ipairs(UIManager._window_stack) do if w.widget.is_paint then UIManager:close(w.widget) end end`) and open the new one.
- `ink tap` right after a swipe or another tap is sometimes dropped: check the state before trusting a tap test, or call the handler through `ink eval`.
- Do pure logic (stroke cleanup, shape detection, math) on the Mac against a recorded trace; use the tablet only for touch, the panel and how it looks. Chain reload, replay and `ink shot` in one command with no `sleep`: `reload` already returns once painted.
- `ink shot OUT --max 0` is full size; crop with `sips -c H W --cropOffset Y X`.
