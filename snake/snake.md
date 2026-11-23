# Snake

KOReader plugin: Snake made for e-ink. Shelf > Apps > Snake, or Tools menu > Snake.

## Use
- One paper-kit `Page`: the live top bar with the snake as its mark and the apples eaten as title. No home screen: it opens on the saved game (paused) or a new one.
- The board fills the screen under the bar in 24-unit cells (about 6 mm; 18 x 22 on the Aura One, 13 x 16 on the Kindle). Walls mode: a solid frame; Wrap mode: a dotted frame, the snake comes out the other side.
- Steering (default, chosen for intuition): swipe anywhere = that absolute direction. The direction is read after about 2 mm of travel while the finger is still down (KOReader's pan threshold drops from 6 mm to 2 mm while playing and comes back on pause or close), not at lift. One stroke that bends (an L) queues both turns. A tap turns towards the tapped side of the head (above or below it while moving sideways, left or right while moving up or down) — "go there", never a reversal, no left/right-relative thinking. A stroke too short for a direction counts as a tap; a flick that skipped every pan event steers by its swipe direction.
- Up to 2 turns queue ahead; a reversal into itself or a repeat is ignored. An accepted turn repaints the head at once (its eyes look the new way), so every input shows before the snake moves.
- Paused: a raised Play/Resume button below the middle; a tap or stroke anywhere on the board plays (a stroke also steers). The menu, an indicator card, suspend, close or another window on top pause it.
- Look: pure black and white for A2. Body = solid squares bridged to their neighbours; head = the same with two white eyes at the front (crossed on a crash); food = an apple (two rounds, stem, leaf); inner walls = hatched bars outlined at line weight.
- Game over card: apples eaten (apple icon), level and mode, "New best!", stats as icons (star best for this level and mode, apples eaten in all games, games played), Play again (raised, primary).
- Menu (far right, pauses): the stats, speed 1 to 5 (one switch, applies to the running game), Walls / Wrap (one switch), the level (one switch, two rows), New game. Changing mode or level starts a new game.

## Levels
Seven layouts as data in `logic.lua` (`Logic.LEVELS`): Open, Box, Cross, Pillars, Rooms, Corridors, Spiral. Walls are lines between points given as fractions of the board, so every screen size gets the same layout. The snake starts at the run of free cells nearest the centre with room for its body and 3 cells ahead. Food is placed by the seeded generator among cells that are neither wall nor snake.

## Speed
`Logic.SPEEDS` = 0.5, 0.4, 0.32, 0.25, 0.2 s per tick (levels 1 to 5, default 3), each apple 1.5 % faster, never under 60 % of the base.

## Made for e-ink
- Ticks come from `UIManager:scheduleIn` (no polling). A tick paints only the changed cells (new head, old head now body, the vacated tail cell, the new tail cell, a new apple) straight into the screen and refreshes them as A2 rects through `Kit.Input:inputSend` (which holds a rect back while the same pixels are still mid-refresh); touching cells merge into one rect. An apple also refreshes the bar's rows (the score) alone. The full page repaints only on play, pause, menu and game over.
- Measured in the emulator (2026-11-23, Mac): a tick costs 1.9 ms on average (4 ms max) including the paint, about 25 000 px in 1.8 rects (1 % of the screen). The turn handler, gesture to head refresh sent, is under 1 ms; the turn itself lands at the next tick.

## Files
- `logic.lua`: rules with no KOReader dependency: seeded Park-Miller generator, levels, start, turn queue, step (collisions, growth, wrap, tail chasing), interval, serialize. `luajit snake/logic_test.lua`: golden tape (seed + input tape), a driven golden that eats, invariants over 7 levels x 3 board sizes x 2 modes x 20 seeds (food never on the snake or a wall, length = 3 + eaten, occupancy in step), every open cell reachable, the start safe, turn rules, save round-trip.
- `input_emu_test.lua`: `./emu test snake`: strokes and taps through the page's gesture handlers in virtual time (stroke starts and steers, bent stroke queues two turns, reversal ignored, tap and jittered tap toward the head, tick refresh area, menu pauses, save).
- `main.lua`: `SnakePage` on paperkit's `Page`; gesture handlers set after `Page.init`, falling back to `Kit.Input` for the bar, menu and cards.

## State
- `snake_game` in `G_reader_settings`: the running game from `Logic.serialize` (cleared at game over); saved on pause and close. A game saved on another board size starts fresh.
- `snake_speed` (1 to 5), `snake_wrap`, `snake_level`; `snake_best` (`<level>:<walls|wrap>` → apples), `snake_games`, `snake_apples`.

## Dev
- First install: push the folder and `ink restart` (`emu restart`). After that: `ink -d kobo reload snake snake/snake.koplugin`, or `./emu reload snake`.
- Kit: `snake` and `apple` icons in `paperkit/paperkit.koplugin/paper/icons/`.
