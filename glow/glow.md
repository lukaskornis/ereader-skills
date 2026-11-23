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

## Files
- `logic.lua`: pure logic, no KOReader requires. `luajit glow/logic_test.lua` checks it against
  `tape.golden` (`GLOW_TAPE=write` rewrites the tape after an intended change).
- `main.lua`: hooks, sensor, fade, menu. Hooks wrap originals kept in `_G.GLOW_ORIGINALS`, so `ink reload glow` works.

## Verified (2026-11-23, Aura One)
- Warmth and brightness calls write the ramp's channels; a sensor check faded 60/67 → 10/90 over ~2.5 s;
  off and on through KOReader leave the strings at 0 and back; menu shows under Device.
- Pending by eye: colours, faint dark preset, fades, teaching in three rooms.
