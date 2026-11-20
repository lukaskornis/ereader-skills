# Maze

KOReader plugin: draw your way through a maze with a finger. Tools menu > Maze, or the Maze tile in Shelf > Apps.

## Use
- Home: MAZE tiles, solved count, Continue (thumbnail, size, time), five size rows with a sample maze and the grid size: Tiny 6 wide, Small 10, Medium 16, Large 24, Huge 36. Rows follow the screen's shape.
- Game: ring = start, bullseye = goal. Put a finger near the pen (the dot at the end of the line) and draw. The line follows the finger.
- Walls clamp per axis: pushing diagonally into a wall slides along it; the pen stops a fifth of a cell from any wall and cannot cut a wall's tip.
- Backtrack: draw back over your own line and it erases behind you. Touching the line elsewhere rewinds to that spot.
- Reaching the goal cell shows SOLVED with the time. Header: back chevron (home, saves), Clear (restart the line, keeps the time).
- Pure black and white, no greys.

## Files
- `logic.lua`: no KOReader dependency. Seeded perfect maze (iterative DFS), `free` (where the pen may be), `begin`/`follow` (pen and trail), `pack`/`restore`. Mac check: `luajit maze/logic_test.lua` (perfect-maze invariants over 375 mazes, wild-finger invariant, solution walk wins, backtrack rewinds, save round trip, no steady-state allocation, huge speed).
- `main.lua`: one full-screen widget painting itself with Blitbuffer.

## Rules worth knowing
- Positions are in cell units. A point is free in a cell's inner band, or in an open passage's strip; corners beside walls are blocked (MARGIN 0.2). Steps are 0.1 cell, shorter than the 0.4 blocked zone across a wall, so a fast finger cannot tunnel.
- Trail: points stored every 0.12 cell. The pen within 0.3 cell of an older stretch (not the last 0.6 of line) cuts the trail back to it. Walls keep different corridors at least 0.4 apart, so only real retracing triggers it. After a cut the finger-to-pen offset is kept, so the pen does not chase the finger sideways.
- A fast stroke arrives as a swipe: the pen slides straight from where it is to the swipe's end, still wall-clamped.

## State
- `maze_game` in `G_reader_settings`: size, cols, rows, seed, aspect, trail (flat x, y in cells, 3 decimals), n, pen position, elapsed seconds, done. The walls are rebuilt from the seed. Saved after every stroke, on Menu and on close. `maze_solved`: mazes solved.

## Refresh
- Live line: capsules painted into `Screen.bb`, one A2 refresh per input batch. Erasing repaints the maze background from the cached page plus the trail stretches in that box. Release: frame re-rendered, touched box refreshed with DU. No UIManager repaint, no flash.

## Dev
- Push and reload: `ink -d kobo reload maze maze/maze.koplugin`. First install needs `ink restart`.
