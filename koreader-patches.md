# Writing KOReader user patches and plugins (learned 2026-11-15)

Applies to the Kindle and the Kobo. Verified on KOReader v2026.07.1.

## Before writing
- Read KOReader's Lua, never guess: Grep and Read the local `koreader-src/<version>` copy, not `ink sh grep` on the device (that was 80% of ink's token cost).
- On the device shell, busybox grep has no `--include` and no `-P`. Use `grep -rn PATTERN dir` or `find … | xargs grep`.
- Building a whole app: read `koreader-apps.md` first.

## Patch files
- They live in `<koreader>/patches/N-name.lua`, run in name order, and are logged as "Applying patch" in `ink log`.
- The pack keeps them as `patch-name.lua`; `ink install patches` copies each to `patches/2-name.lua` and restarts.
- `patch-led-signals.lua` (Kobo with a power LED; hidden elsewhere): the LED blinks while Wi-Fi connects (NetworkConnecting, or restoreWifiAsync on resume; stops on NetworkConnected, Disconnected or an abort, 60 s cap), stays on while Shelf's Send downloads a book (wraps `bookdrop.download` the moment the Shelf first requires it) and while `ink push` copies (hold and release kicks, 120 s cap), and flashes 0.12 s on each `ink eval` and `ink sh`. Afterwards it returns to the charging state (on while charging, as Nickel does) and keeps `Device.charging_led_state` in step. Kicks are EV_MSC/MSC_RAW values on the ink-eval FIFO: "INL" flash, "INH" hold, "INO" release; ink sends them only while KOReader runs. It drives the knob KOReader detects (`ntx_lit_sysfs_knob` or `charging_led_sysfs_knob`), even on the Aura ONE where KOReader leaves the charging LED alone. Settings > Device > LED signals. No timer at idle. Verified 2026-11-21 on the Aura ONE through the driver's `lit_ctl` lines in dmesg (flash, 1 Hz blink during a simulated connect that stops on connect, hold during push, silent when off); the light itself not yet seen by eye.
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

## Plugin lessons (Word search, 2026-11-18)
- Put the rules in a pure Lua module with no KOReader requires and test it on the Mac with Homebrew `luajit` (`brew install luajit`); go to the device only for the final look and feel. 2400 boards checked in 0.1 s.
- Load sibling files with `dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "x.lua")`, not `require`: it survives `ink reload` and never picks up a stale `package.loaded` entry.
- `paintCircle` is per pixel: a board of diagonal markers made of chained circles took 3.8 s to paint. Fill shapes a row at a time with `paintRect(x, y, w, 1)` (stadium span per row): 32 ms.
- Low-latency touch feedback: skip UIManager. Paint only the touched box into an off-screen `Blitbuffer.new(w, h, Screen.bb:getType())`, `Screen.bb:blitFrom` it, then `Screen:refreshA2(box)`; coalesce pan batches with one `nextTick`. 10 to 17 ms a frame on the Aura One. Draw pure black and white for A2, then clean with a "ui" refresh. Only when the widget is top of `UIManager._window_stack`.
- Strokes: register "touch" (finger down, instant), "pan" and "hold_pan" (pos is the current point), "pan_release" and "hold_release", and "swipe" (a fast stroke ends as one; pos is the start, plus direction and distance).
- Time paints with `ink eval` into a scratch Blitbuffer, so the owner's screen is untouched.
- `patch-auto-light.lua` (Kobo with the Si1145 sensor at `/sys/bus/i2c/devices/0-005a/psals_data`; hidden elsewhere): the front light follows the room light. The first field of `psals_data` is the raw visible count (1900 under an evening lamp); the front light does not leak into it (same reading at 0, 50 and 100), and a read costs 2 ms. It reads, median of three, 1.5 s after the first touch following 30 s without one, and on Resume; no timer at idle. Raw counts map to a level by straight lines in log light between points (defaults: 260→6, 1900→21, 6000→10, 15000→0); changes under 3 levels are skipped, 0 turns the light off. Every interactive light change ends in `powerd:updateResumeFrontlightState()` and its own calls never do, so the patch hooks that: the user's level becomes a learned point at the current light (it replaces points within 1.5x) and auto holds 10 min; turning the light off by hand stops auto until it is turned on. `auto_light_off` survives restarts so a light it turned off isn't taken for the user's. Verified 2026-11-21 on the Aura ONE with a faked sensor (bright → off, dim → 7, manual 30 learned) and the menu toggle; a real room-light change not yet seen.
