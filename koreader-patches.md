# Writing KOReader user patches and plugins (learned 2026-11-15)

Applies to the Kindle and the Kobo. Verified on KOReader v2026.07.1.

## Before writing
- Read KOReader's Lua, never guess: Grep and Read the local `koreader-src/<version>` copy, not `ink sh grep` on the device (that was 80% of ink's token cost).
- On the device shell, busybox grep has no `--include` and no `-P`. Use `grep -rn PATTERN dir` or `find … | xargs grep`.
- Building a whole app: read `koreader-apps.md` first.

## Patch files
- They live in `<koreader>/patches/N-name.lua`, run in name order, and are logged as "Applying patch" in `ink log`.
- The pack keeps them as `patch-name.lua`; `ink install patches` copies each to `patches/2-name.lua` and restarts.
- The first digit picks the stage: 0 once after an update, 1 early (before the UI), 2 late (UIManager ready, before FileManager or ReaderUI opens), 8 before exit, 9 on exit. Any other digit never runs, with no error (2026-11-15).
- Patch a module by requiring it and replacing a method on the class table. Instances inherit it through the metatable.
- The guard (`guard/guard.md`) runs first as `patches/1-0-guard.lua`: a failing patch is quarantined, two unsettled starts in a row quarantine all others, and every `ink install` is reverted by the device unless SSH and a screenshot work after. A patch that touches NetworkMgr, wpa_supplicant or dropbear is refused without the guard and gets a Wi-Fi off/on test.
- `patch-fast-wifi.lua` (Kobo): Wi-Fi on brings the radio up in the background and hands KOReader's saved networks to wpa_supplicant without a scan; stock turnOnWifi takes over after 15 s or on any error. On 8189fs the bring-up skips enable-wifi.sh's fixed sleeps and starts wpa_supplicant with every conf network disabled (enabled again with the rest), so no full scan is running when the networks arrive. Wi-Fi off stops dhcpcd with -x instead of stock's release, so the next on rebinds the lease in 0.1 s; a fresh DISCOVER waits ~3 s for the router's ping check. Connected in 4.4-5.2 s with the UI live, against 11 s for the first version and 33 s frozen on stock (2026-11-21). Caching the last channel (scan_freq) did nothing: wext ignores it. Never route Wi-Fi-on through restore-wifi-async.sh: it only tries Nickel's networks (guard.md, "The Wi-Fi lockout").
- `patch-network-list.lua` (Kobo): the Wi-Fi network list opens at once (11-32 ms) with every known network (KOReader's saved ones, wpa_supplicant's configured ones and its cached scan results); a scan runs in the background and results merge in as they change, redrawing only when something visible changed. Stock showed "Scanning for networks…" and froze the UI until the scan ended (1.8 s on the Aura ONE, up to 20 s). Interactive callers only (Shelf's network list, a long press, fast-wifi's fallback); beforeWifiAction keeps stock. Not associated: the saved networks are handed to wpa_supplicant and the connection is finished from its STATUS, no blocking authenticate. A long press with Wi-Fi off takes fast-wifi's quick path and opens the list at the same time. Polls a fresh wpa client every 0.5 s for 6 s (20 s while connecting): lj-wpaclient binds one reply socket per process, so an attached event client is silently unbound by any other wpa call. Broadcasts `NetworkScanning` (true when the list opens, false when polling stops or it closes) so the Shelf animates its Wi-Fi icon. Holding a known network (saved, or configured in wpa_supplicant) asks "Forget X?"; Forget disconnects it if connected, deletes KOReader's saved entry, removes it from wpa_supplicant at runtime and drops its block from Nickel's wpa_supplicant.conf (`/etc/wpa_supplicant/` on the Aura ONE), so it does not return on the next Wi-Fi on. NetworkItem is reached as an upvalue of NetworkSetting.init. The list can reorder while a scan runs, so the box names the network.
- `patch-lazy-plugins.lua` (any device): plugins load on demand. Only `EAGER` (shelf, claudechat, wordsearch, typewriter, SSH, statistics, autosuspend, autostandby, gestures) and disabled ones go through stock loading; every other plugin gets a stub from its `_meta.lua`, shown under More tools. Tapping it loads the plugin (about 50 ms) into the running UI and turns that same menu item into the plugin's own entry, opening its submenu; calling `open` on it (the Shelf's Paint tile) loads it too. The menu is never rebuilt: a second `setUpdateItemTable` in one session crashes MenuSorter (its order table is consumed). A lazy plugin gets no events, dispatcher actions or background work until loaded; every start is lazy again. Plugin loading at start: 125-131 ms instead of about 480 ms on the Aura ONE (2026-11-21, 28 plugins on demand).
- `patch-wifi-auto-off.lua` (any device with a Wi-Fi toggle): Wi-Fi turns itself off after 2 min with at most 5 packets sent; it builds on stock `auto_disable_wifi` (5 to 30 min checks, off by default, restart to apply). On by default; the switch is Network > "Turn Wi-Fi off when unused" and applies at once. Never within the ink dev hour (`guard/dev` younger than 60 min). Wi-Fi turned off by hand (every `toggleWifiOff` caller is a user action: menu, gesture, Shelf) always clears `wifi_was_on`, so no restore on wake or start, and leaves `guard/wifi-off` so the guard keeper leaves it off; the next connection removes the marker. The auto-off clears neither, so a wake still restores Wi-Fi. Why: Wi-Fi left on was ~80% of idle wakeups on the Aura ONE (2026-11-21).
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
