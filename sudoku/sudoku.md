# Sudoku

KOReader plugin: classic 9×9 Sudoku made for e-ink. Shelf > Apps > Sudoku, or Tools menu > Sudoku.

## Use
- One paper-kit `Page` (`paperkit/paperkit.md`): the live top bar with the sudoku grid as its mark and the difficulty as title ("No mistakes" after a clean Check). No home screen: it opens on the saved puzzle, or a new one in the last difficulty.
- Board fills the width: thin cell lines, heavier box lines. Givens in bold serif, the player's digits in regular serif.
- Pen (default): write a digit straight onto its cell. Ink shows live; the digit is read 0.45 s after the pen
  rests, or as soon as the next stroke starts in another cell, and lands in the cell under the middle of its ink
  (strokes may spill over the borders). Notes mode writes it as a note. A zigzag over a cell erases it. Ink that
  reads as no digit leaves a "?". Hold a written cell: a panel by it offers the next best readings; a pick replaces
  the digit and is kept as a personal sample (`paper_ink_samples`), so that hand reads right next time. Pen lowers
  KOReader's pan threshold to 10 dp while it is on (short strokes would be taps), restored on close.
- Pad: the menu's Pen/Pad switch brings the digit pad back; with Pen the pad's rows go to the board.
- Tap a cell to select it (inverted). Every cell with the same digit gets an inner frame; notes of that digit are inverted.
- The pad (Pad mode): the nine digits in one raised frame. Tap places the digit in the selected cell (tap it again to clear); in notes mode it toggles a pencil note, and the pad shows each digit small where its note sits. Hold a digit for the other mode. A digit with all nine on the board is underlined.
- Tools: notes mode (pencil, inverted when on), erase, undo (entries and notes, one move at a time), reveal (bulb: the selected cell's answer, counted on the win card).
- Hold a cell: fill its candidate notes. Placing a digit removes it from its peers' notes.
- Conflicts (same digit twice in a row, column or box) are underlined. Check (menu) strikes through wrong entries until the next move.
- Menu (far right): solved count and best time for this difficulty, a new game per difficulty (blank, dots, hatch), Pen/Pad, Check, Fill notes (candidates in every empty cell, one undo step).
- Win: paper confetti and a card with the time, difficulty, "New best!" (only without reveals) and the three difficulties for the next puzzle.

## Puzzles
- Easy about 37 clues, solvable by singles. Medium about 27 (24 to 28), needs locked candidates or naked pairs. Hard about 25 (23 to 26, target 24), unique but beyond those techniques. Clues are removed in 180° symmetric pairs.
- Every puzzle has exactly one solution: below Hard the technique solver proves it, on Hard the solver looks for any other solution before a clue goes.
- One greedy carve stops at whatever minimal puzzle its removal order reaches (Hard alone lands near 27), so each seed carves fresh grids, up to an attempt budget per difficulty (Easy 30, Medium 100, Hard 60), and keeps the first that hits the clue target and is too hard for the tier below, else the fewest-clue one that is. Medium keeps carving past 28 while singles still crack it. Deterministic per seed.
- Solver: candidate masks with naked and hidden singles propagated at every node, no tables made per call.

## Files
- `logic.lua`: rules with no KOReader dependency: seeded generator, solution counter, technique grader, moves with undo, conflicts, serialize. Mac check: `luajit sudoku/logic_test.lua` (golden puzzle per difficulty for seed 1; 25 seeds each: unique, givens match the solution, graded right; undo restores the exact state; conflicts; win; save round-trip).
- `pen_emu_test.lua`: golden tape for pen input (`./emu test sudoku`): stroke sequences through the page's gesture handlers in virtual time, checked cell and digit (multi-stroke 4, spill into the cell above, read on the next cell, zigzag erase, notes, taps, correction learnt).
- `main.lua`: `SudokuPage` on paperkit's `Page`; layout in kit units, so the board takes the full width when the pad rows still get 36 units.

## State
- `sudoku_game` in `G_reader_settings`: one string from `Logic.serialize` (difficulty, seed, time, done, checks, reveals, given, solution, entries, notes, the last 300 undo steps). Saved after every move, flushed 0.3 s later, and on close.
- `sudoku_input` (`pen` or `pad`), `sudoku_diff` (last difficulty), `sudoku_solved` (count), `sudoku_best` (difficulty → seconds).

## Generation cost (Mac, luajit, 50 seeds)
Easy 0.2 ms (worst 1), Medium 12 ms (worst 46), Hard 45 ms (worst 63). Assuming the Kobo runs this 10 to 20 times slower: Hard about 0.5 to 0.9 s, worst about 1.3 s; Medium under 0.3 s, worst about 0.9 s. Not measured on the device.

## Dev
- First install: push the folder and `ink restart` (`emu restart`). After that: `ink -d kobo reload sudoku sudoku/sudoku.koplugin`, or `./emu reload sudoku`.

Verified in the emulator, 2026-11-23: board, pad, notes, conflicts, menu, win card, save across close.
