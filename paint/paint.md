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

## Stroke cleanup (verified on device with the golden tape, 2026-11-18)
- Live drawing is midpoint curves. 0.35 s after the last lift each stroke is redone from its points:
  - Shapes on (`shapes.lua`): line, arrow, polyline, triangle, box (rectangle, square when sides match), star-like polygon or ellipse (circle when axes match), drawn exactly; near-axis sides snap within 5 degrees, boxes and ellipses within 8. Corners are sharp turns found on the evenly resampled stroke; a closed stroke without corners is fitted with an ellipse.
  - Not a shape, Smooth on: Catmull-Rom curve, turns of 55 degrees or more kept as corners. Smooth off: the live midpoint path.
- Golden tape: `luajit paint/tests/replay-shapes.lua [out.pgm]` replays `paint/tests/shapes-tape.lua` (seeded hand-like traces of the guide shapes, plus real logged freehand strokes) and fails on a wrong kind.
- Edges are anti-aliased: three gray-to-black disc passes into a scratch buffer, multiplied onto the pre-stroke canvas.
- Real finger data: events every 11 ms median, stalls to 150 ms, jumps up to 95 px between events; hand drift 10 to 40 px off the intended shape.

## Dev tools (eval inside KOReader)
- `_G.PAINT_LOG`: every touch/pan point as {ms, x, y, is_start}. `widget:showGuides()` draws 15 numbered guide shapes, clears the log and stores them in `_G.PAINT_GUIDES` to trace over.
