# E-reader UI rulebook (binding for every KOReader app, panel and patch UI)

Read this before any UI work. Collected from Lukas's reviews, 2026-11-16 to 2026-11-23.

## Components
- Build screens from the paper kit (`paperkit/paperkit.md`): every full screen extends `paper/page.lua`, which brings the live top bar.
- If no component fits well, add one to the kit rather than drawing it inline. The right component is the most elegant and intuitive one, wastes the least space, and is still very easy to understand.
- Every screen the user lands on uses the paper kit, stock KOReader views included (the file browser is Shelf's Folders).
- Any choice whose states exclude each other (bottom nav, model, effort, reply length, sort, language, layout, font) is ONE kit switch: one frame with one raised shadow under the whole switch, the options as segments (icons or words), the current one inverted. Never separate buttons for it.
- Foldouts (settings menus) and search are not places: their icon goes at the very right of the top bar, not in the bottom nav. Left and right swipes move between neighbouring places once a screen has no more pages.
- Top bar icons: one stroke weight (1.5 on the 24 grid), one size (20 units), one gap between every item and a small one only between an icon and its own number.
- Kit parts: top bar, raised button, accent button, icon button, switch, app tile, app tile, bar with ticks, stepper (− bar +), slide toggle, scene tile, ramp patterns, text on a baseline, icons, keyboard (`Keyboard.ask`), time picker (`TimePick.ask`), Wi-Fi network list (`Networks.show`), toast and small button card (`Toast.show`).

## Grid and spacing
- One spacing unit G (12 units on a 351-unit-wide screen). The page margin is G on all four sides. Gaps between elements are G; 2G or 3G splits categories.
- Elements are aligned to each other. Text baselines line up with the bottoms of the elements beside them.
- No wasted space, nothing overlapping, no miniature elements (tiny swatches and mini ramps inside other elements).
- Elements keep their place. Values sit in fixed slots, never follow a marker, so redraws stay small.

## Look
- Paper cuts: no rounded corners.
- One line weight everywhere (borders, ticks, icon strokes). Inside icons and patterns, stroke width equals the gaps and padding.
- Buttons come in tiers by importance: primary = raised (solid bottom shadow exactly as wide as the button); accent/secondary = flat square frame, no shadow, sized to its content and centred in its space; disabled = dotted/dithered. Icon buttons are small flat squares, not chunky raised blocks. A bare icon with no frame is not clickable (at most a tooltip on long press), except top bar indicator icons. Keyboards are the exception: flat cells of one grid split by thin lines, no shadows or gaps, so every cell is all hit area.
- Sliders: dotted ticks inside the bar at line weight, white over the fill, every 10 or 20 %; a solid tick per state when there are few states.
- Toggles: slide switches marked I and O.
- Colour on a greyscale screen: patterns (blank, dots, hatch, solid), never gradients.
- Fonts: bold serif, four sizes only (title 22, subtitle 16, normal 14, small 11 units), the same in every app, so text weighs like the lines. Themed apps may use another fitting font at the same sizes.
- Icons: the usual smooth icon set (Tabler style), one size and stroke per row. Don't hand-draw angular icons. App tiles and large art may be richer, but in the same style. The Glow tile is the Tabler bulb.
- Status icons sit on the same baseline as their numbers (battery icon bottom = number baseline).
- Top bar on every non-fullscreen app: back chevron, app name, time, Wi-Fi, battery icon with a plain number (no %). Its icons are the same size as each other.
- Top bar indicators (clock, Wi-Fi, battery, light) are always tappable from any app and open a card with more context and the related controls.

## Behaviour
- Every control offers each way of using it that fits, not just a tap. Value controls (steppers, sliders, bars): tap steps once; holding − or + repeats and speeds up the longer it is held; rapid taps step bigger; dragging the bar or a button tracks the finger live and keeps tracking outside the control until the finger lifts. New components ship with these from the start.
- Every tap target is at least 36 units (about 9 mm); a smaller visual gets a bigger invisible hit area around it.
- Minimal: show only what matters now. Icons, with a word when needed, over text.
- No hints about what a tap does; the control must say it.
- A2 black and white by default; menus react at once with the smallest possible refresh.
- Row actions (rename, delete…) appear inline in that row as small icon buttons (pencil, trash) on a long press or tap; only that row redraws, never a popup that pushes or repaints the rows below. Confirm destructive ones in the same row.
- Long press: tooltip or more options (remove, share…). Use taps, long presses, swipes, pinches, two-finger swipes and rotations where they fit.
- Never frozen, never silent: every input is acknowledged. Long jobs run off the UI thread and show their state (changing icon, bar or toast). Network failures fall back to a simple substitute, get logged and shown, and never freeze or crash.
- Network content has at least two sources; fall back automatically and say which one is in use.
- Lists fill the screen with as many entries as fit (no awkward blank space) and preload the next page so paging is instant.
- The frontlight edge swipes (up or down along the left or right edge) work on every screen, except where strokes or swipes are the screen's main input (games, keyboard); paper Pages get it from the kit (`edge_swipes = false` opts out).
- LED (RGB): red for errors, orange for autonomous dev traffic, faint green while charging, a periodic green blink when full, cyan for downloads, blue for sync.
- Own shared keyboard, never KOReader's: letters (QWERTY, digits and common symbols on a long press, shown small in each key's corner) or full; big simple keys for imprecise touch, drawn as a flat grid. Long text gets the multi-line field (wraps, grows, scrolls; newline key); extra choices for the text (model, effort) sit in a foldout behind the bar's adjustments icon.
- Swipe typing on the paper keyboard: the trail shows live in A2, the best word types itself with its space, the other candidates sit in a thin strip of flat cells on the keys (only while that word is open); backspace right after takes the whole word.
- Prefer direct input over input chrome: draw a digit or letter straight onto a cell (handwriting recognition) instead of a key pad, so grids get the whole screen; swipe typing on the keyboard.
- Play to e-ink's strengths: avoid real-time motion. When motion is needed, fake fluidity with style and predictive, smoothed touch. Use one-pass A2 animations: letter-by-letter text, a noise dissolve, ripples, random time offsets.
- Content text is selectable like a book: copy, highlight, dictionary, Claude explain.
- Themed apps are built from their own elements (Minesweeper: the game's mine is the icon and title; buttons look like cells).
- Games show a stat that builds investment, as icons (fields finished, mines defused, cells opened).

## Process
- Research the best examples of the kind of app first (a sonnet subagent; conclusions only). Take the best idea from each.
- Mock first as an SVG file in the repo, then get an OK before wiring. Draw it with the kit's numbers (same G, line weight, sizes), so the mock and the code match.
- Test on the Mac where possible. The reader is for the final manual check.

## Token-lean UI iterations
- Mocks: `paperkit_mock.py` has the kit's components with the kit's numbers. A mock is `<app>/mock.py`, a few calls on `Screen`; each review round edits only those calls and numbers, then `render([...], "<app>/mock.svg", png="<scratchpad>/m.png", width=400)`. Look at the PNG once, send the SVG with SendUserFile, and never hand-write SVG or load the visualize guide.
- Deploy: `ink reload <name> <plugin dir>` pushes the whole folder and hot-reloads it (~140 ms). Never push files one by one or restart.
- State as one line: `ink probe light|sensor|stack` (scripts in `probes/`; add one for any check you repeat).
- Look without touching the reader: `ink render` paints the top window off screen into a 400 px PNG. `ink shot` only when the real panel matters.
- Mac first: `emu` (see `emulator.md`) runs the same checks in a KOReader on the Mac; the reader is for the final manual check.
- Code: change files with small Edit patches, never rewrite whole files. Read KOReader sources with narrow `grep -n` plus `sed -n` line ranges.
- Clear after every slice and after each mock round that ends in an OK. The handoff names the mock file, the kit and this rulebook, not their contents.
