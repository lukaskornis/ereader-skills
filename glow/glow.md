# Glow

KOReader plugin for the Kobo Aura One (any Kobo with red, green and white light strings and no mixer).
Install: copy `glow.koplugin` to `plugins/`, and add `glow = true` to EAGER in `patches/2-lazy-plugins.lua`
(Glow must load at start; a lazy stub would leave the stock light formula in place).

## What it does
- The light colour walks a ramp of stops (white → yellow → orange → red), each a mix of the three strings.
  KOReader's warmth 0..100 is the ramp position; its brightness goes through a gamma 2 curve.
- It replaces `fl.setNaturalBrightness` on the light instance, so every KOReader path (sliders, gestures,
  on/off ramps, suspend) lands in Glow's colours. Only changed strings are written (~6 ms per write).
- Follow the room: scenes dark / lamp / sun are anchors on the sensor's visible count, blended on a log scale.
  Reads only on events: the first input after 30 s quiet and on Resume, 1.5 s later, median of three.
- A change toward the target fades over 3 s (eased, 50 ms ticks), then the result is handed to powerd.
  Turning on or off from a fade sets powerd's state directly: KOReader's own ramps would flash the light.
- Learning: a hand change of brightness (`updateResumeFrontlightState`) or warmth (`setWarmth`) becomes the
  preset of the nearest scene, and auto holds 10 min. Light off by hand stops auto until it is turned on.
- Settings > Device > Glow: Follow the room (hidden without the sensor), Redder when dim.
- Config: `glow` in settings.reader.lua (Logic.defaults() shape plus `auto`); `glow_auto_off` remembers a
  light Glow turned off. The Shelf's own Sensor light mode fights Glow; keep it Off.

## Panel (2026-11-23)
- Opened from the Shelf's Apps tile (bulb) or Settings > Device > Glow > Open Glow. Design: `mock-panel.svg` (round 2), built with the paper kit.
- Main page: room meter (where the reading sits between the scene anchors), scene tiles (tap: this room is it, teaches the anchor and fades to its light; hold: store the current light in that scene), brightness (KOReader's 0..100) and colour steppers: tap the bar to jump; − + step 1, and from the third quick press in a row 5, Follow the room and Redder when dim switches, Colours.
- Colours page: a tab per stop (the light previews that stop at the current brightness, at least 20), segmented stop picker; R G W in the strings' native 0..255, same stepping, Reset to the default ramp. Leaving restores the light.
- Panel changes go through powerd like KOReader's light dialog, so they are learned the same way.

## Files
- `logic.lua`: pure logic, no KOReader requires. `luajit glow/logic_test.lua` checks it against
  `tape.golden` (`GLOW_TAPE=write` rewrites the tape after an intended change).
- `kit.lua`: the paper kit, house-style components; units sized by DPI (351 units = the Kindle's 600 px at 167 dpi), so parts keep their physical size and bigger screens get more room (top bar, raised button, ticked bar, I/O toggle, stop patterns, text on baselines). Shared library candidate for other apps.
- `Kit.Input`: mixin for value controls on a screen's `hits` list. Tap steps 1; rapid taps (< 0.4 s apart) step 5, then 10; holding − or + repeats from 0.4 s down to 0.05 s; touching a bar, or dragging from a bar or its buttons, follows the finger until lift, even off the control. Every repaint after an input goes straight into the screen and refreshes only the pixels that changed (framebuffer diff, 8 pixels at a time): black-and-white boxes with A2, grey boxes (anti-aliased text) with the UI waveform, or A2 at once plus UI every 0.4 s while a control moves. A moving control diffs only its band of rows (~32 ms/frame on the Aura One); a tap diffs the whole screen (~90 ms). A tap whose changes span over a quarter of the screen (a page switch) gets one UI refresh of the whole changed area (~0.13 s, no black flash). A smear map counts refreshes per 32 px cell (A2 1, UI 2, page switch 10); once a cell passes 48, the next page switch flashes instead (about every fifth), and a lift flashes the cells past half the threshold, merged into few rects. At lift, everything the movement drove with A2 gets one UI pass, so A2 trails don't linger. A box over a still-live refresh (A2 200 ms, UI 350 ms, +150 ms after a second idle; measured A2 119-190 ms, 326 ms waking) is not sent and never blocks: it waits in one merged box and goes out the moment that refresh ends, showing the newest pixels. Targets under 36 units get a grown hit area.
- Tests: `luajit glow/logic_test.lua`; `./emu test glow` runs both emu tests below; panel input on the Mac with `./emu eval - < glow/input_emu_test.lua` (virtual time, ~0.2 s). Trails: `./emu eval - < glow/panel_emu_test.lua` (simulated panel, residue after a slow colour-bar drag must be ~0; `panel.md`).
- `panel.lua`: the panel's two pages and their tap targets.
- `main.lua`: hooks, sensor, fade, menu. Hooks wrap originals kept in `_G.GLOW_ORIGINALS`, so `ink reload glow` works.

## Verified (2026-11-23, Aura One)
- Warmth and brightness calls write the ramp's channels; a sensor check faded 60/67 → 10/90 over ~2.5 s;
  off and on through KOReader leave the strings at 0 and back; menu shows under Device.
- Pending by eye: colours, faint dark preset, fades, teaching in three rooms.
