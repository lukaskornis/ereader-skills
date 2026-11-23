# KOReader emulator on the Mac

Test plugins on the Mac first; the Kobo is only for the final manual check. `emu` drives a hidden KOReader shaped like the Aura One, with the same checks as `ink`.

## Setup (done once, 2026-11-23)
- No stable release ships a Mac build. The nightly does: `gh release download ota -R koreader/koreader -p 'koreader-macos-11.0-arm64-*.7z'`, unpack with `7zz x` (`brew install sevenzip`), move `KOReader.app` to `~/Applications`, then `xattr -dr com.apple.quarantine`. Installed: v2026.07.2-351 (2026-11-21); the reader runs v2026.07.1.
- `~/.local/bin/emu` is a small wrapper that runs `emu` from the main checkout, or from the glow worktree until `feat/glow` is merged.
- `emu start` sets up the rest on every run: its own data folder (`~/Library/Application Support/koreader-emu`, through `KO_HOME`, so the desktop KOReader's settings are untouched), `books/` as home, the Shelf and Glow plugins, and `patch-emu-eval.lua` as `patches/2-emu-eval.lua`. Put test books in that `books/` folder.

## Commands
`emu <command>`; all return the moment KOReader has answered, no sleeps.

| Command | What it does |
|---|---|
| `emu start` | Launch hidden (no Dock focus, no window), return once the first screen is up. 0.5 s |
| `emu stop`, `emu restart` | Quit KOReader (it saves settings), or quit and start |
| `emu shot [OUT] [--max N]` | Screenshot, default `/tmp/emu_shot.png`, 400 px on the long side like `ink`; prints the tap scale (4.68). 0.2 s |
| `emu eval CODE` | Run Lua inside KOReader; same rules as `ink eval` (bare expression prints its value, `-` reads stdin). 0.1 s |
| `emu reload NAME` | Copy the repo's plugins in again and hot-reload plugin NAME with `reload.lua`. No push step |
| `emu tap X Y` | Tap in full-res pixels (screenshot pixels times the scale), sent as a KOReader gesture event |
| `emu swipe X1 Y1 X2 Y2 [MS]` | Real finger drag (default 300 ms, a frame every 15 ms); prints the gestures it made, e.g. `touch, pan x19, swipe` |
| `emu hold X Y [MS]` | Long-press and lift (default 800 ms): `touch, hold, hold_release` |
| `emu stroke FILE\|-\|x,y,ms ...` | Finger strokes as points `x y ms` (ms from the start), one per line; a blank line or `/` lifts. For handwriting, swipe typing, steering with the finger down |
| `emu panel on\|shot [OUT]\|residue\|off` | Simulated e-ink panel: shows trails and ghosts screenshots can't (`panel.md`) |
| `emu test [NAME]` | Reload and run every `*_emu_test.lua` (or NAME's); one line each, fails unless all PASS |
| `emu log [N]` | Tail of KOReader's stdout log (`emu.log` in the data folder) |
| `emu show`, `emu hide` | Show the window to look or click by hand, hide it again; the choice survives `start` and `restart` |

## How it works
- Screen: the window is a small stand-in (macOS clips windows to the display and doubles them on Retina). The patch sizes the screen itself to 1404x1872 at 300 dpi (`EMULATE_READER_DPI`) and redoes it after any window resize. `EMULATE_BW_SCREEN` turns colour off. The screen is 8-bit (`EMULATE_BB_TYPE=BB8`), like the panel; Glow's own refreshes (and `panel.md`) need it. It is 1408 wide so rows are whole 8-byte words like the reader's padded stride; an RGB or 1404-wide screen made Glow's kit silently fall back to plain refreshes.
- Eval: the SDL build has no input fds, so `ink`'s FIFO trick can't work. `emu` writes the code to `/tmp/emu-eval.lua`, then `open -g -a KOReader.app /tmp/emu-kick.txt`; macOS delivers that as an SDL drop-file event, which the patch catches by name (it arrives as `/private/tmp/...`) and runs the code on the next tick. Nothing polls. A kick sent before the patch is loaded would open the .txt as a book, so `emu start` waits for `/tmp/emu-ready`, written by the patch after the first paint.
- Touch: `swipe`, `hold` and `stroke` go through `touch.lua`, which wraps the SDL input backend's `waitForEvent` and hands `Input:waitEvent` evdev frames (ABS_MT_SLOT, TRACKING_ID, POSITION_X/Y, SYN_REPORT) timestamped on the UI clock, so GestureDetector makes touch, pan, swipe, multiswipe, hold and the releases as on the reader, and the apps' raw pan streams see every point. Real time: the backend's poll wakes when the next frame is due, as a touch fd would, so hold timers fire in between; a short stroke ends in `swipe` (or `multiswipe` if it turned), a stroke over 0.9 s in `pan_release`. Code that answers later returns `EMU.wait()` and calls `EMU.answer(text)`; the touch commands answer once the last lift's gestures are handled and painted. Apps that read after a pause (pen digits and letters) answer that pause later: check again with `emu eval`.
- Plugins are copied, not linked: KOReader opening a file through a link into `~/Documents` blocks on a macOS privacy prompt (the app hung in `fopen`). They go into the app's own `Contents/koreader/plugins`, as on the reader, because Shelf finds Cover Browser beside itself. The app is ad-hoc signed and not quarantined, so changing its bundle is safe; a new download needs `emu start` once to copy them back.

## What it can't test
- The device model is `macOS` (Desktop), not a Kobo: no light sensor, no LED, no battery driver (it shows the Mac's), no suspend. `patch-emu-light.lua` (installed as `patches/2-emu-light.lua`) fakes a natural light whose R/G/W writes land in `/tmp/emu-light/`, so Glow and its panel run here; only the real light and e-ink feel need the Kobo.
- E-ink: no real waveforms; `panel.lua` simulates their timing, residue and trails (`panel.md`), fitted to one probe. `ink time` measurements have no twin. Speed is the Mac's, far faster than the reader.
- Multi-touch (pinch, two-finger swipes) has no command yet; `touch.lua` drives slot 0 only.
- Wi-Fi is faked off; patches that touch device files (`/sys`, `/dev`) do nothing.
- Rendering is RGB greyed, not the 8-bit panel; covers and dithering can look slightly different.

## Lukas's inputs
- `patch-input-log.lua` (on the reader as `patches/2-input-log.lua`) appends every gesture and key he makes to `inputs.jsonl` in KOReader's folder, with the window it hit; 2 MB, then rotated to `.1`. ink's own taps are skipped (ink touches `/tmp/ink-driving`, anything within 2 s is its own).
- `ink -d kobo inputs [N] [--out FILE]` pulls the last N. `emu replay FILE` plays them into the emulator in virtual time; `replay.lua` gives tests `load`, `play` and `clock` (virtual scheduleIn and time.now). On the device, `ink -d kobo replay FILE --count` plays them in real time and prints frames, A2/UI refreshes, refreshes over a still-live one and blocking waits; its Screen hooks come off when it ends.
- `emu open NAME` / `ink open NAME` open a plugin's main window (its `open()`), e.g. `glow`.
