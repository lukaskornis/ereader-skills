# Sudoku

KOReader plugin: classic 9×9 Sudoku made for e-ink. Shelf > Apps > Sudoku, or Tools menu > Sudoku.

## Use
- One paper-kit `Page` (`paperkit/paperkit.md`): the live top bar with the sudoku grid as its mark and the difficulty as title ("No mistakes" after a clean Check). No home screen: it opens on the saved puzzle, or a new one in the last difficulty.
- Board fills the width: thin cell lines, heavier box lines. Givens in bold serif, the player's digits in regular serif.
- Tap a cell to select it (inverted). Every cell with the same digit gets an inner frame; notes of that digit are inverted.
- Pad: the nine digits in one raised frame. Tap places the digit in the selected cell (tap it again to clear); in notes mode it toggles a pencil note, and the pad shows each digit small where its note sits. Hold a digit for the other mode. A digit with all nine on the board is underlined.
- Tools: notes mode (pencil, inverted when on), erase, undo (entries and notes, one move at a time), reveal (bulb: the selected cell's answer, counted on the win card).
- Hold a cell: fill its candidate notes. Placing a digit removes it from its peers' notes.
- Conflicts (same digit twice in a row, column or box) are underlined. Check (menu) strikes through wrong entries until the next move.
- Menu (far right): solved count and best time for this difficulty, a new game per difficulty (blank, dots, hatch), Check, Fill notes (candidates in every empty cell, one undo step).
- Win: paper confetti and a card with the time, difficulty, "New best!" (only without reveals) and the three difficulties for the next puzzle.

## Puzzles
- Easy about 37 clues, solvable by singles. Medium about 28, needs locked candidates or naked pairs. Hard about 27, unique but beyond those techniques. Clues are removed in 180° symmetric pairs.
- Every puzzle has exactly one solution (the solver counts to 2 before a clue goes).

## Files
- `logic.lua`: rules with no KOReader dependency: seeded generator, solution counter, technique grader, moves with undo, conflicts, serialize. Mac check: `luajit sudoku/logic_test.lua` (golden puzzle per difficulty for seed 1; 25 seeds each: unique, givens match the solution, graded right; undo restores the exact state; conflicts; win; save round-trip).
- `main.lua`: `SudokuPage` on paperkit's `Page`; layout in kit units, so the board takes the full width when the pad rows still get 36 units.

## State
- `sudoku_game` in `G_reader_settings`: one string from `Logic.serialize` (difficulty, seed, time, done, checks, reveals, given, solution, entries, notes, the last 300 undo steps). Saved after every move, flushed 0.3 s later, and on close.
- `sudoku_diff` (last difficulty), `sudoku_solved` (count), `sudoku_best` (difficulty → seconds).

## Generation cost (Mac, luajit)
Easy under 1 ms, Medium about 20 ms (worst 45), Hard about 11 ms (worst 50). The Kobo is roughly 10 to 20 times slower, so a new Medium or Hard puzzle can take up to about a second there.

## Dev
- First install: push the folder and `ink restart` (`emu restart`). After that: `ink -d kobo reload sudoku sudoku/sudoku.koplugin`, or `./emu reload sudoku`.

Verified in the emulator, 2026-11-23: board, pad, notes, conflicts, menu, win card, save across close.
