# Kindle

The reference Kindle is a Touch 2014 (KT2, "Basic Bourbon", 600x800, 8 bpp, no front light, one slow core) running KOReader v2026.07.1. Jailbreak and install are in `kindle-jailbreak.md` and `koreader-install.md`; speed in `speed.md`.

## Hooking it into ink (verified 2026-11-16)
1. Put `~/.ssh/kindle_ed25519.pub` (made by `install.sh`) in `koreader/settings/SSH/authorized_keys` over USB. Eject with `sync; diskutil unmount`, never force.
2. `~/.config/ink/devices.json` already has a `kindle` entry from ink's first run.
3. Launch KOReader from the library with `KOReader.sh` (in `documents/`): it sets the `performance` governor and keeps the stock UI off.
4. `ink -d kindle find`, then `info`, `shot`, `install`.
5. `ink awake on` while working, `off` when done: it drains the battery.

## What works (verified 2026-11-16)
- Every ink command, including `eval`, `reload` and `install`. Screenshots are 600x800, tap scale 2.00.
- Touch: KOReader opens only `/dev/input/event1` (zforce2). That node has no EV_MSC, so `ink eval` kicks KOReader through a FIFO instead (see `_index.md`).
- `ink install shelf` then `ink install patches`: Shelf is home, all four patches load. In `ink eval`, plugin modules load by bare name (`package.loaded["profile"]`); `require("plugins/shelf.koplugin/...")` dumps a huge error.
- No front light: `hasFrontlight()` and `hasNaturalLight()` are false, so the Shelf hides the sun icon, the light popup, the edge swipes, and says "Wi-Fi off, slower CPU" in power save.
- Governors: ondemand, userspace, powersave, performance. Power save writes `ondemand`.
- Home folder: KOReader's `Device.home_dir` is `/mnt/us`, which made the Shelf scan KOReader's and the system's folders. `profile.lua` fixes it to `/mnt/us/documents`, the Send folder too.
- Covers: Cover Browser's extraction ran about 5 min of CPU for 59 books, 43 got covers. One-time; until it finishes, covers are blank.
- Every Shelf view at 600x800: covers, tiles, names, sort, Wi-Fi and battery popups, Apps (no Writer tile without the typewriter plugin), History, book long-press menu, page swipe. The header fits at this width.
- Send: code shows, an upload from the Mac arrived in `documents` and showed its card. EPUBs arrive as uploaded (plain UA).
- Page turns: DU text looked jagged on this panel, so Kindle defaults to Quality (reader menu, gear tab, first item; or the "Toggle fast page turns" gesture). The owner confirmed Quality looks good.

## Wi-Fi and sleep (2026-11-21)
- Wi-Fi belongs to the framework. A KOReader scan that finds no networks at all is fixed from the stock home screen: airplane mode off, join the network there, then start KOReader. `auto_restore_wifi` brings it back on later starts.
- This KT2 is Special Offers (`ad_screensaver` blanket module loaded), so stock KOReader leaves sleep to the ad screen and the Sleep screen plugin never draws. `patches/2-kindle-sleep-screen.lua` unloads the module and lets KOReader draw it. Verified 2026-11-21: a `lipc-set-prop -i com.lab126.powerd powerButton 1` sleep reaches `Kindle:intoScreenSaver` (source 2, BUTTON_SUSPEND) through KOReader's `lipc-wait-event` child and the Sleep screen plugin draws its picture and quote; the same call wakes it. KOReader treats this exactly like the real button. One patch only: an earlier duplicate (own-sleep-screen) was removed.
- Sleep screen must be in lazy-plugins' EAGER list, or its Screensaver hook is missing until the plugin is opened.

## Sharpness and speed (2026-11-21)
- The framebuffer is already clean: zoomed screenshots show crisp grayscale text. Turning on FreeType light autohinting for UI text (upvalue `FT_Load_Glyph_flags` in `ffi/freetype.lua`, live via `ink eval`) changed almost nothing. Not worth a patch.
- So the softness is the panel: 167 dpi Pearl against the Kobo's denser screen, and the waveforms KOReader picks on this model: menus and dialogs refresh with GC16_FAST (fewer grey levels), page turns with REAGL, fast with DU, full with GC16. Live map: `ink eval` over `Device.screen.waveform_*`.
- `patches/2-sharp-ui.lua` (2026-11-21): "ui" refreshes use GC16 (owner: "maybe a little better"), and SVG icon alpha goes through a ramp (80..176 -> 0..255), which removed the grey fringe on straight strokes in screenshots. Owner's verdict on icons pending. Owner says stock Kindle is much sharper than KOReader in menus AND books: open question, see the handoff.
- Applied from the Kobo list: `cre_disk_cache_max_size = 256`, `show_bottom_menu = false`. Already on: CPU on demand, lazy plugins, menu prebuild, fast page-turn (Quality default), fewer flashes (`full_refresh_count` kept at 20 for this ghost-prone panel).

- Book text experiments on Noto Serif (2026-11-21, live via `ink eval`, owner judged on the panel): contrast 1.9 + weight +0.5 + native hinting: "was better before". Antialiasing off (`font.antialiasing.mode` 0, crengine property) with native hinting: "too jagged". Reverted to defaults (AA 2, hinting 2, gamma 1.0, weight 0).

## Safety
- Touch only `/mnt/us/koreader` and `/mnt/us/documents`. Never firmware, OTA or `/usr`.
- Never force-eject the USB disk; a force unmount once corrupted KOReader files.
- Never chain taps; never toggle Wi-Fi off from the Mac (it cuts ink).
- Back up `koreader/` before big changes (`tar` over `ink sh`).
- `ink reload` reopens the book if one is open.
