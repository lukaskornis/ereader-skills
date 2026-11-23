# Modernise every Kobo app (plan, 2026-11-23)

Lukas asked (AFK, approves everything, merge each slice to main, keep going endlessly): modernise every app and
interface on the Kobo with the Glow design method; shared component library, shared working top bar, icons, Shelf;
then build Sudoku and Crossword apps.

Worktree `../ereader-modern`, branch `feat/modern-ui` (from main e0cd687). Never touch the main checkout
(`ereader-skills`, on feat/wordsearch-bends, dirty, another session's). Merge a slice to main with
`git merge main` in the worktree (if main moved), then `git fetch . feat/modern-ui:main` (fast-forward; main is
not checked out anywhere). Don't push to origin.

Binding: `ui-style.md` (rulebook), Glow panel as the reference look (`glow/glow.md`), `koreader-apps.md`.

## Shared library: `paperkit/paperkit.koplugin`
- `_meta.lua`, `main.lua`: tiny no-op plugin named paperkit (so it ships and loads like any plugin).
- `paper/kit.lua`: glow's kit moved here (git mv), default icon dir = `paper/icons`.
- `paper/page.lua`: base full-screen widget every app screen extends: Kit.Input mixed in, paints white +
  top bar + `self:paintBody(bb, top)`; `self:target(r, tap, hold)`; live top bar: clock repaints at each minute
  boundary (one scheduled task, not polling), Wi-Fi icon tap opens its card (slice 11) and repaints on
  NetworkConnected/NetworkDisconnected events, battery on charge events, back chevron = `self:onBack()`
  (default close). Optional top-bar action icons (Shelf needs view/history buttons) returning rects.
- `paper/icons/`: union of glow and shelf icons, unprefixed Tabler names.
- `paper/keyboard.lua` (slice 7): own keyboard (numbers line, QWERTY, big keys); Typewriter and Crossword next.
- Consumers bootstrap: pluginloader sets package.path only to the loading plugin during its load (restored after;
  then appends every loaded plugin's path, pluginloader.lua:283), so at the top of a consumer's main.lua:
  `local PLUGINS = debug.getinfo(1, "S").source:match("^@(.*/)[^/]+/[^/]+$")`
  `if not package.path:find("paperkit.koplugin", 1, true) then package.path = PLUGINS .. "paperkit.koplugin/?.lua;" .. package.path end`
  then `require("paper.kit")`, `require("paper.page")`.
- `reload.lua`: also drop `paper.*` from package.loaded so `ink/emu reload X` picks up kit changes.
- Deploy: `emu` now syncs every `*/*.koplugin` (edited, uncommitted). `ink install` only does shelf: add
  paperkit (and note `ink reload paperkit paperkit/paperkit.koplugin`).
- Doc: `paperkit/paperkit.md`, `_index.md` row; ui-style.md "Components" line points to paperkit.

## Slices (each: build, emu check by screenshot, glow emu tests green, commit, merge to main)
1. paperkit library + Glow migrated onto it (glow tests: `luajit glow/logic_test.lua`, `./emu test glow`).
2. Shelf: shared top bar (title, clock, Wi-Fi, battery icon + plain number, its view icons as actions), shared
   icons, Glow-style tiles/bottom nav (raised paper buttons, no rounded corners). Shelf is 1456-line shelfwidget.
3. DONE: Minesweeper on paperkit (themed: mine icon/title; buttons like cells; stat icons). Emu screenshot showed its
   home screen broken at 300 dpi (labels overlapping) — fix by kit units.
4. DONE: Word search on paperkit (mark icon, stat row, Continue button, kit toggles, size tiles, tile SOLVED card).
5. DONE: Books on paperkit (browser, filter and detail are Pages; own kit.lua and icons retired; search still
   KOReader's InputDialog until the shared keyboard).
6. DONE: Typewriter (tools and notes pages), Claude chat (chats list, two-place settings page) and Sleep quote settings on paperkit. Chat view and the typewriter writing surface stay their own canvases; text input dialogs stay stock until slice 7. Kit got Page `menu`/`onMenu` and plus and pencil icons.
7. DONE: Shared keyboard (`paper/keyboard.lua` + pure `paper/keys.lua`, `Keyboard.ask{}`): Books search, Shelf
   search (then KOReader's FileSearcher) and Shelf's Send code use it. Still InputDialog: Typewriter Save as,
   Claude chat opening prompt (multi-line), relay address, rename chat, compose (multi-line, model/effort rows),
   and the Shelf search's results list is KOReader's stock Menu. Multi-line input needs a field that wraps.
8. DONE: Sudoku app (`sudoku/`: seeded unique-solution generator graded by technique, golden tape, notes, undo,
   conflicts, saved game, menu foldout, Shelf tile; kit got sudoku, eraser, arrow-back-up, dots-vertical icons).
9. DONE: Crossword app (`crossword/`: ipuz parser, 9 original bundled minis/midis plus the player's own .ipuz in
   `<data dir>/crosswords`, clue bar, kit letter keys, check/reveal/undo, per-puzzle progress, Shelf tile; kit got the
   `puzzle` key layout, `Keyboard:onKey` hook and the crossword icon).
10. DONE: Last stock InputDialogs replaced. Keyboard got a multi-line mode (wrapping field that grows then scrolls,
   tap-to-cursor, swipe to scroll, newline key; pure `Keys.wrap/lineOf/nearest/scroll` with tests), `layer`, and a
   `choices` foldout (adjustments icon). Typewriter Save as, Claude opening prompt, relay, rename and compose
   (model/effort/reply-length foldout; Long Send became Reply Article) use it. Shelf search results are a paper list
   inside Shelf (`Library.search`), FileSearcher dropped. Keyboard restyled flat: one grid of cells split by thin
   lines, no raised keys (Lukas, 2026-11-23); crossword's letter keys follow. Long press on a letter types its corner alternate (digits on Q..P, common
   symbols below), so the letters layer dropped its numbers line.
11. DONE: Button tiers and indicator cards. Kit: `accent` (flat frame sized to content, centred), flat `iconButton`
   squares and `stepButton`, `dotted` disabled frames (`button`/`accent`/`iconButton` take disabled), `switch` takes word
   labels and wraps into rows in one frame. Page: clock, Wi-Fi and battery open paper cards from every page (Shelf: its
   popups got a clock card and battery state); `paintActions` removed. Claude chats: inline pencil/trash on hold,
   trash confirms in the row. Exclusive choices became switches: Claude settings and compose (model, effort, reply),
   Typewriter tools, Books sort and language. Demoted to accent: Glow Colours/Reset, Books topics, recent searches and
   Details, Menu on game end cards, sleep screen Choose/Reset, −/+ steppers; Books pager chevrons are icon buttons.
   Not touched: sudoku, crossword (other agent); the keyboard field's bare x (keyboard.lua, other agent).
12. DONE: Handwritten digits for Sudoku. Kit: `paper/ink.lua` ($P recognizer, templates as data in `ink_digits.lua`,
   personal samples, scribble test; `paperkit/ink_test.lua`) and `paper/pen.lua` (live A2 ink trail). Sudoku defaults to
   Pen (menu switch Pen/Pad): the pad goes (board already fills the width); digits are read after a 0.45 s rest or when the next
   stroke starts in another cell; zigzag erases; hold a written cell for the other readings, a pick is learnt.
   Golden tape: `sudoku/pen_emu_test.lua`. Next: letters for Crossword (bigger grids without keys).
13. DONE (not committed): Snake app (`snake/`): swipe steering read after 2 mm while the finger is down (pan threshold
   lowered in play), bent strokes queue two turns, tap turns toward the tapped side of the head; per-tick A2 refresh of
   the changed cells only; speed 1-5, Walls/Wrap, seven levels (one switch each in the menu); best per level and mode,
   games and apples as icons; golden tapes `snake/logic_test.lua` and `snake/input_emu_test.lua`; Shelf tile after
   Crossword; kit got snake and apple icons.
14. DONE (not committed): Handwritten letters for Crossword. Kit: `paper/ink_letters.lua` (A-Z, 48 templates), the
   recognizer got a label set (`Ink.new{ labels = Ink.set(...) }`; samples stay shared and are all saved back), each
   point's undirected line direction in the match (D's back vs O's side), a coarse half-point pass that keeps the 8
   best labels for the full match, and a zigzag needing 5 turns among letters (M and W turn 3 times). Synthetic: letters
   96.0% templates / 92.8% hand-like, worst hard pair R as P 7.5%; digits rose to 98.4% / 99.0%; 1.1 ms a letter read
   on the Mac (about 11-22 ms on the Kobo). Crossword defaults to Pen (menu Pen/Pad switch): keys go, the grid takes
   their room; a word can be written across without pauses; zigzag erases every cell under it; hold a written cell for
   the other readings (learnt). Cells never under 30 units (about 8 mm): a bigger grid is a window that follows the
   current word, dashed on the sides that go on. Puzzles 10-11 (two 9x9). Golden tape `crossword/pen_emu_test.lua`.
15. DONE: Swipe typing on the paper keyboard. Kit: `paper/swipe.lua` (SHARK2-style decoder: shape,
   location and end-key channels plus frequency, candidates by first/last key and length; personal words in
   `paper_swipe_words` rank above, learnt only from prose fields (`learn = true`), alphabetic words only; list loads in
   5 ms slices), `paper/words/` (40k SCOWL words by OpenSubtitles frequency, CC BY-SA 4.0, built by
   `paperkit/swipe_words.py`). Keyboard: a touch that leaves its key is a swipe, live A2 trail (`paper/pen.lua`), best
   word typed with auto space, 3 candidates in a strip on the keys (tap swaps), backspace takes the swiped word,
   punctuation pulls the space in. Synthetic accuracy 74% top-1 / 94% top-3 careful, 62% / 87% sloppy; 0.3 ms a
   decode on the Mac. Tests: `paperkit/swipe_test.lua`, swipe cases in `keys_logic_test.lua`, golden tape
   `paperkit/swipe_emu_test.lua`. Not checked on the Kobo yet (feel, load time).
Use opus subagents for per-app migrations, one at a time (emu is one shared instance; parallel runs clash).

## Emu notes
- `./emu` from the worktree (HERE = worktree). Close app windows with
  `./emu eval 'do local U=require("ui/uimanager"); local s=U._window_stack; if #s>1 then U:close(s[#s].widget) end return #s end'`
  — never close everything (KOReader quits).
- Kobo was unreachable (asleep) at 15:12; emu is the test target. Screenshots at 400 px.
