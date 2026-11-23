# Word search

KOReader plugin: English word search puzzles. Tools menu > Word search.

## Use
- One paper-kit `Page` (`paperkit/paperkit.md`): the live top bar with the word search mark; in a game its title is the theme, found/total (when Show progress is on) and "+N" bonus words. Back goes home from a board, closes from home.
- Home: stat row (words found, puzzles solved, themes complete of 12), Continue (theme, size, found of total), three switches, then the four sizes as raised tiles (that board's dot grid with one word filled, name and size on a paper label).
- Sizes: Small 8×8 with 6 words, Medium 11×11 with 10, Big 14×14 with 15, Huge 18×18 with 22.
- Switches: Diagonal words (new boards place words on all eight lines, else the four straight ones, backwards included), Show progress (found/total in the bar title), Hide word list (the list then shows only found words).
- Easy first: the shortest 40% of a board's words read left to right or top to bottom; the rest go backwards or (when on) diagonal, falling back to any direction only when a crowded board has no room.
- Decoys: 3 to 6 starts of listed words (3 to 5 letters, never the whole word) sit in free lines. No listed word ever reads twice: placements, decoys and filler that would spell a second copy are undone or re-rolled.
- Bonus words: 2 theme words hidden on every board but not listed. A stroke snaps to them like a listed word and they get the same line; the bar title shows "+N" and the win card "Bonus N of 2". They never count toward solving.
- Theme collections: every word found, listed or bonus, is collected under its theme. The win card shows "<Theme> N of 35"; home's star stat counts themes complete.
- Draw across a word: a pencil line follows the finger. On release the trail vanishes and the stroke snaps to the unfound word whose ends best match it, either way round, forgiving max(1.6, 0.3 × length) cells in total end error.
- A find gets a thin black line (radius 4% of a cell, letters stay readable) through its letters shaped like the drawn stroke: the stroke is fitted onto the word (`Logic.fitStroke`), its wobble scaled down only as far as needed to stay within 0.22 cells. In the list the word keeps its font and gets a hand-drawn strike, each a different wobble. All found: paper confetti and a card with SOLVED in square letter tiles, stars (under 20 s a word 3, under 40 s 2), time, theme and bonus counts, Play again and Menu.
- Menu goes back home. Closing (back on home, or KOReader exit through FlushSettings) saves the board.

## Files
- `logic.lua`: rules with no KOReader dependency: seeded board generation, snapping, preview line. Mac check: `luajit wordsearch/logic_test.lua` (invariants over 2400 boards, easy share, each word reads exactly once, determinism, snapping).
- `words.lua`: 12 themes of 35 words; each must fill a Huge board (22 words of 12 letters or fewer).
- `main.lua`: `WordsPage` on paperkit's `Page`; kit text and parts in kit units, so it lays out the same at any dpi. Strokes take touch, pan, release and swipe from the kit's input mixin while a board is open.

## State
- `wordsearch_game` in `G_reader_settings`: plain table (size, n, theme, letters, words with ends and found flags, bonus (same shape, missing in saves from before bonus words), elapsed seconds, done, seed). Saved after every find with a flush, on Menu and on close.
- `wordsearch_diagonals`, `wordsearch_show_left`: switches, default on. `wordsearch_hide_words`: default off.
- A found word stores `path`: flat t, d pairs (along, across the word, in cells), up to 24 points.
- `wordsearch_solved`: puzzles solved (counted from this version on).
- `wordsearch_seen` (set of words) and `wordsearch_seen_count`: unique words found across all games.
- `wordsearch_themes`: { [theme name] = set of words found }. Missing means nothing collected yet; not seeded from `wordsearch_seen`, which has no theme info.

## Refresh and latency
- Pencil: each pan segment is painted straight into `Screen.bb` (row-filled stroke) and its box sent through the kit's `inputSend` as A2, one per input batch, so it never overlaps a live refresh.
- Release, tap, mode change: the kit repaints and refreshes only the pixels that changed (trail gone, word line, list strike, bar count); greys get the UI waveform, a page change one UI or flash refresh.
- Markers are filled row by row (`capsule`). paintCircle is per pixel: one board took 3.8 s with chained circles.

## Dev
- Push and reload: `ink -d kobo reload wordsearch wordsearch/wordsearch.koplugin`. The first install needs `ink restart` to load the plugin.
- `ink tap` takes full-resolution coordinates: multiply screenshot pixels by the printed scale.

Verified on the Kobo Aura One, 2026-11-18: home screen, new board, strokes snapping and the found marker.
