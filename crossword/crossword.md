# Crossword

KOReader plugin: small crosswords made for e-ink. Shelf > Apps > Crossword, or Tools menu > Crossword.

## Use
- One paper-kit `Page` (`paperkit/paperkit.md`): the live top bar with the crossword mark and the puzzle title (a check
  result such as "1 wrong" replaces it until the next change), undo and clue-list icons, the menu at the far right.
- Grid as large as the room above the clue bar (and the keys in Pad mode) allows, centred. Cells never get under
  30 units (about 8 mm): a bigger grid (13x13 and up on the Aura One; any size to 25x25) shows a window of whole cells
  that follows the current word (or, for a word longer than the window, the cursor); its sides that have more grid
  beyond are dashed. Every word is reached by the clue arrows, swipes and the clue list, so no pan gesture is needed;
  pen writing never moves the window (only the cursor is kept in view). Blocks solid black. The current word is
  dotted (numbers and letters sit on white chips so they stay sharp); the cursor cell has a heavy frame (an inverted
  cell would read as a block beside one). Checked wrong letters get a diagonal slash; revealed letters a small corner
  triangle. A solved grid drops the cursor and highlight.
- Tap a cell to put the cursor there; tap the cursor cell again to turn Across/Down (a cell with only one word keeps
  its way). Hold the grid: clue list.
- Clue bar: "5A Glossy black bird" with ‹ › at its ends (previous/next clue). Tap the text to turn the direction,
  hold it for the clue list. A clue too long for one line wraps to two smaller lines. Swipe left/right anywhere on
  the page: next/previous clue.
- Pen (default): write a capital straight onto its cell. Ink shows live; the letter is read 0.45 s after the pen
  rests, or as soon as the next stroke starts in another cell clear of the ink so far, so a word can be written
  across without pausing; it lands in the cell under the middle of its ink (strokes may spill over the borders) and
  the cursor moves there (direction kept; set it by tap as before). A zigzag erases every cell under it (one undo
  step). Ink that reads as no letter leaves a "?". Hold a written cell: a panel by it offers the next best readings; a
  pick replaces the letter and is kept as a personal sample (`paper_ink_samples`, shared with Sudoku). Pen lowers
  KOReader's pan threshold to 10 dp while it is on, restored on close.
- Pad: the menu's Pen/Pad switch brings the kit keyboard's `puzzle` layout back (QWERTY capitals, backspace).
- Typing: the letter goes in the cursor cell, then the cursor skips to the next empty cell of the word (wrapping
  inside the word). The letter that fills a word sends the cursor to the next clue with gaps (NYT style). In a word
  that was already full it steps one cell and stops at the word's end. Revealed letters can't be overwritten.
- Backspace: clears the cursor cell if it has a letter, else steps back one cell in the word and clears that.
- Clue list (top-bar list icon, full refresh): Across and Down side by side, the current clue inverted, a filled
  answer's number struck through. Tap a clue to jump to it; tap elsewhere to close. Long lists (big imported
  puzzles) page with up/down swipes.
- Menu: puzzle stepper (‹ n/N title ›, a check when solved), Pen/Pad switch, Check word, Check all, Reveal letter, Reveal word,
  Reset (one undo step), Next puzzle (next unsolved, with the solved count).
- Undo (top bar): letters, backspaces, reveals and reset, one move at a time.
- Solved: one full refresh, the grid stays, the keys (Pen: the room under the clue bar, over the grid's foot when
  there is none) give way to a card with the time, title, reveals and Next puzzle.

## Puzzles
- Bundled: `crossword.koplugin/puzzles/01..11.ipuz`, eleven original puzzles written for this app (seven 5x5 minis,
  two 7x7 midis, two 9x9 maxis), own grids and clues, free to ship. Every answer is checked against the Mac's dictionary by the test.
- Your own: drop `.ipuz` files into `<KOReader data dir>/crosswords/` (Kobo: `/mnt/onboard/.adds/koreader/crosswords`,
  created on first open). They follow the bundled ones in name order. Convert `.puz` files on the Mac first (puzpy or
  xword-dl). No legal bundleable puzzle source exists (research: xd corpus private, newspapers all rights reserved).
- ipuz support: v1 (JSONP `ipuz(...)`) and v2; dimensions, puzzle, solution (letters, `#`/block, null, `{value}`),
  cell objects, clues as `[num, text]`, plain strings (taken in word order) or `{number, clue}`, direction keys like
  `Across` or `Down:Down`, clue HTML stripped. Numbering is computed from the grid. Checksums, styles, enumerations,
  `saved` and rebus input are ignored (a rebus answer can only be revealed).

## Files
- `logic.lua`: no KOReader requires. JSON decoder, ipuz parser, numbering, cursor and direction, typing and
  backspace rules, next/previous clue, check, reveal, reset, undo, completion, save string, test snapshot.
  No randomness.
- `main.lua`: `CrosswordPage` on paperkit's `Page`; layout in kit units (keys up to 60 units a row, shrinking to 44 only
  when the grid would get under about half the width; none in Pen), the grid window, grid and clue bar painting,
  input, pen (strokes, letter splitting, reads, corrections), state. `Logic.write(g, i, letter)` and
  `Logic.erase(g, cells)` are the pen's moves (undoable).
- `pen_emu_test.lua`: golden tape for pen input (`./emu test crossword`): strokes through the page's gesture handlers
  in virtual time on puzzle 10, checked cells and letters (WAS and CASE written across without pauses, two-stroke E,
  a T spilling into the cell below, zigzag erasing a word, taps, a correction learnt and undone), then a 15x15 grid's
  cell size and window.
- `panels.lua`: the clue list, menu foldout and solved card.
- Mac check: `luajit crossword/logic_test.lua`: every bundled puzzle parses, our numbering equals the file's, every
  word has a clue, is 3+ letters, real (dictionary), not repeated, and every cell is crossed; ipuz variants (v1
  wrapper, string/object clues, HTML, null cell, rebus); a golden tape of 20 steps on puzzle 01 (snapshot after each);
  typing a solution completes it; undo back to empty, reset, and save round-trip on every puzzle.

## State
- `crossword_input`: `pen` or `pad`.
- `crossword_current`: puzzle id (file name; `user/<name>` for your own).
- `crossword_progress`: id → `Logic.serialize` string (shape, cells with lower case = revealed, cursor, direction,
  time, done, checks, reveals, last 200 undo steps). Saved after every change, flushed 0.3 s later, and on close,
  so each puzzle resumes where it was left.
- `crossword_solved`: id → seconds of the first solve.

## Refresh
Every tap repaints through `Kit.Input`, so a letter refreshes only the changed cells, the clue bar and the title.
Opening, the clue list (open and close), a puzzle change, reset and the solve get one full refresh
(`want_full` in `refreshScreen`).

## Dev
- First install: `emu restart` (or push the folder and `ink restart`). After that `./emu reload crossword`,
  `./emu open crossword`; `ink -d kobo reload crossword crossword/crossword.koplugin` on the reader.
- Drive from eval: the page is the top of `UIManager._window_stack`; `w:onKey({kind="char", ch="A"})`,
  `w:stepPuzzle(1)`, `w:check("word")`, then `w:inputRefresh()`.

Verified in the emulator, 2026-11-23: pen letters by injected strokes on a 9x9 (golden tape), typing by real key taps, check marks, clue list, menu, solve card, next puzzle,
7x7 layout, progress across a reload. Not yet on the Kobo.
