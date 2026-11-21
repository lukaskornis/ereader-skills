# Chess

Chess on the reader: a bot with eight levels or two players on one reader. Shelf Apps tile and Tools menu.

- `chess.koplugin/logic.lua`: rules (10x12 mailbox), SAN, save/load, negamax bot bounded by a node budget (deterministic per position, level and seed). No KOReader requires; `luajit chess/logic_test.lua` runs perft, a self-play tape and invariants.
- `chess.koplugin/main.lua`: one full-screen widget. Home (continue with a mini board, levels 1-8, colour, two players) and game (board, captures, latest moves, Undo/Flip/Resign/New strip, promotion picker, end panel with next level).
- Pure black and white: dark squares are a one-in-four pixel dither, so a selection refreshes only the board with DU. Moves refresh with "ui". White pieces are the black glyph painted white under the outline glyph (FreeSerif), so the dither never shows through.
- The bot thinks in a task scheduled 50 ms after the player's move, so the move paints first.
- Settings: `chess_game` (start FEN, UCI moves, state {mode, level, colour, you, seed}, flipped, over), `chess_won` (levels beaten), `chess_colour`.
- Open from `ink eval`: `(require("apps/filemanager/filemanager").instance).chess:open()`.

Verified on the Kobo 2026-11-21: home, level 4 game, e4 answered by Nc6 within a second.
