---
name: ereader
description: Make a Kindle or Kobo fast and modern on KOReader, then develop and test on it over Wi-Fi with the `ink` CLI (screenshot, tap, swipe, push, log, restart, get/set settings, shell). Use for jailbreaking a Kindle, installing or speeding up KOReader, Kobo setup, KOReader plugins or custom UI, or anything that drives the e-reader remotely.
---

# E-reader (Kindle + Kobo, KOReader)

The pack is the repo this skill is linked from (`install.sh` links `skill/ereader` into `~/.claude/skills/`). Read its `_index.md` first, then load only the docs the task needs.

- `ink` is on the PATH. Devices are in `~/.config/ink/devices.json`; pick one with `ink -d kobo …`.
- Building a plugin app: read `koreader-apps.md` before the first line of code. Logic in a pure Lua module tested with `luajit` on the Mac; the reader only for touch, panel and look; no sleeps between ink calls.
- Any UI (app, panel, menu, tile, mock): read `ui-style.md` first and follow it exactly. Screens use the shared paper kit; add a missing component to the kit instead of drawing inline. Mocks come from `paperkit_mock.py`.
- Token-lean loop, always: test on the Mac with `emu` first (`emulator.md`; `emu test` runs every emu test); deploy with `ink reload <name> <dir>`; read state with `ink probe`; look with `ink render` before `ink shot`.
- Lukas's own inputs on the reader are recorded (gestures and keys, with the window they hit): before guessing how he used something, or when he says how it should react, pull them with `ink -d kobo inputs [N] --out FILE` and replay them headless on the Mac with `emu replay FILE` (virtual time, holds repeat, no waits); turn the case into a test. To measure refreshes on the device, `ink -d kobo open APP`, then `ink -d kobo replay FILE --count` (run `ink -d kobo probe waveform` first; see `koreader-redraw.md`). Screenshots never show trails or ghosts; on the Mac `emu panel on|shot|residue` simulate the panel so they do (`panel.md`), and a replay with zero residue is the test. Mock device features on the emu (light: `patch-emu-light.lua`) so his manual check is the last step, not the test loop.
- Items in `kobo.md` and `kindle.md` are UNVERIFIED until tested on the device. Mark each one with the date once it works.
- Every feature must work on both readers or hide itself where the hardware lacks it (no front light, no light sensor, no CPU governor). Check `Device:has…()` or the sysfs file, never the model name.
- Firmware rules, never-do lists and the dev loop are in `_index.md` and the docs. Follow them exactly.
