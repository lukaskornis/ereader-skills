# Paint (Kobo, verified 2026-11-18: draw, sizes, save, clear, round smoothed strokes)

Finger paint on KOReader. Main menu, Tools > Paint.

## Use
- Touch or drag draws. Bottom bar: three pen sizes, Erase (toggle), Clear, Save, Close.
- Save writes a PNG to `/mnt/onboard/paint/<date time>.png` (canvas only, no bar).

## How it works
- A copy canvas (8-bit gray) holds the picture; each stroke step is also painted into the framebuffer and only that rect is refreshed with A2. One second after the last stroke the rect gets an AUTO refresh to clean up.
- Touch zones: `touch` starts a stroke, `pan` extends it, `pan_release` ends it. Touches on the bar never draw.

## Install / reload
`ink -d kobo reload paint paint/paint.koplugin` (pushes into `plugins/`, hot-reloads). First time: also `ink -d kobo restart`.

## To verify
- Stroke latency and gaps on fast drags, A2 ghosting, PNG saves, Save/Clear/Erase buttons.

## Stroke cleanup (verified on a recorded trace, 2026-11-18)
- Live drawing is raw straight segments (no gaps, no waves). 0.35 s after the finger lifts the stroke is redone from its points:
  - one line within 7% of its length: exactly one straight line, snapped to horizontal or vertical within 5 degrees
  - only sharp corners (35 degrees or more, at most 9): polyline; a loop that ends near its start is closed
  - anything else: smooth curve (Catmull-Rom), with turns of 55 degrees or more kept as corners
- Edges are anti-aliased: three gray-to-black disc passes into a scratch buffer, multiplied onto the pre-stroke canvas.
- Real finger data: events every 11 ms median, stalls to 150 ms, jumps up to 95 px between events; hand drift 10 to 40 px off the intended shape.

## Dev tools (eval inside KOReader)
- `_G.PAINT_LOG`: every touch/pan point as {ms, x, y, is_start}. `widget:showGuides()` draws 15 numbered guide shapes, clears the log and stores them in `_G.PAINT_GUIDES` to trace over.
