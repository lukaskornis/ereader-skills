# Minesweeper

KOReader plugin: Minesweeper made for e-ink. Shelf > Apps > Mines, or Tools menu > Minesweeper.

## Use
- Built on the paper kit (`paperkit/paperkit.md`): one `Page`, the live top bar with the mine as its mark.
- Home: stats as icons (boards cleared, streak, mines defused); Continue / Try again button (difficulty, size, mines left); difficulty segments patterned blank, dots, hatch (Easy 12 %, Normal 16 %, Hard 20 % mines); No guessing toggle; four size tiles filling the rest of the screen, each that board's own hidden cells under a paper label with its size or best time for the chosen difficulty.
- Sizes (portrait, the panel's 3:4): Small 8×10, Medium 11×14, Big 14×18, Huge 17×22.
- In a game the bar's title is the mines left; its actions are the mode (shovel digs, flag marks; tap to swap) and the hint bulb. After a mine they turn into Undo and New game; the board stays readable with every mine shown and wrong flags crossed.
- Tap digs; hold marks or unmarks a mine, also before the first dig. Tapping an open number whose flags are all placed digs its other neighbours.
- The first dig is always an opening: no mine in the 3×3 around it.
- No guessing (default on): boards are re-rolled until a solver using only what the player sees (single counts, the subset rule, the mine total) clears them from the first dig.
- Hint: marks a hidden cell that can be proven safe from the open numbers.
- Win: paper confetti, a card with stars (3, minus one per undo or hint, at least 1), time, "New best!" on a record, Play again and Menu.

## Made for e-ink
- No live clock: an idle board never refreshes. Time counts only while the game is on screen.
- Hidden cells are hatched tiles (45° lines at kit line weight, one cached tile per cell size blitted per cell) with a small gap; dots run along every grid line, five per cell edge. Flags and mines are the kit's Tabler icons (`flag-filled`, `bomb`).
- Every move repaints the page and the kit's input refresh sends only the changed pixels (A2 for black and white, UI for digits). A mine or a win changes most of the screen and gets one page refresh.

## Files
- `logic.lua`: rules with no KOReader dependency: seeded mine placement, the no-guess solver, dig, chord, flag, undo, hint, stars. Mac check: `luajit minesweeper/logic_test.lua` (40 seeds per size and difficulty: mine count, first-dig opening, every board logical; three boards per kind solved by hints alone; determinism; chord, boom and undo).
- `main.lua`: one paper-kit `Page`; tap targets are collected while painting (the board is one target that gets the tap's x and y).

## State
- `minesweeper_game` in `G_reader_settings`: plain table (size, diff, rows, cols, mines, seed, bomb set, state string `h`/`o`/`f` per cell, boom, done, undos, hints, hint, elapsed). Saved after every move, flushed 0.3 s later.
- `minesweeper_diff`, `minesweeper_logical`: home choices. `minesweeper_best` (`<size>_<diff>` → seconds), `minesweeper_wins`, `minesweeper_streak`, `minesweeper_defused` (mines on won boards).

## Generation cost (Mac, luajit)
Huge Hard about 29 ms a board with retries, Big Hard 10 ms. The Kobo is roughly 10 to 20 times slower.

## Dev
- First install: push the folder and `ink restart`. After that: `ink -d kobo reload minesweeper minesweeper/minesweeper.koplugin`.
