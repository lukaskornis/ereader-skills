# Simulated e-ink panel (emulator)

Screenshots read the framebuffer, which is always perfect, so trails and ghosts were invisible to every tool. `panel.lua` keeps a second 8-bit image, the panel, that refreshes reach the way they reach a real e-ink panel. Emulator only.

## Use
- `EMU_BB8=1 emu restart` first: Glow's kit only drives refreshes itself on an 8-bit screen (otherwise it falls back to plain fast refreshes). In that mode the screen is 1408 px wide, so rows are whole 8-byte words like the reader's padded stride.
- `emu panel on`, then drive the app; `emu panel shot [OUT]` writes what the panel shows, `emu panel residue` counts panel pixels still wrong, `emu panel off` unhooks.
- In tests: `local sim = dofile(EMU_HERE .. "/panel.lua").attach()`, then `sim.residue()`, `sim.shot(path)`, `sim.stats` (a2, ui, flash, over: refreshes sent over pixels still updating), `sim.detach()`. Under `replay.lua`'s clock the panel follows virtual time.

## Model
- Hooks the screen's refresh `...Imp` methods (UIManager and the kit both end there); nested Imp calls are one refresh. A2 and fast are A2; UI and partial are UI; flash and full are flash.
- A refresh snapshots its rect at once and lands on the panel when its waveform time ends: A2 165 ms, 360 ms when the panel idled over 1 s, UI 300, flash 300 (Aura One probe, `koreader-redraw.md`).
- A2 maps greys to black or white and keeps 20% of the old value; UI keeps 6% (a light ghost); flash keeps nothing.
- Pixels a refresh covers while an earlier one is still updating are dropped from it: they keep stale content, like the panel's trails.
- Residue: pixels more than 40 grey levels off the framebuffer. A UI ghost stays under it; A2 over grey text and dropped pixels do not.

## Invariants (tests)
- `glow/panel_emu_test.lua` replays Lukas's slow colour-bar drag (`glow/replays/colour-bar-slow.jsonl`) and needs residue under 200 px and no refresh over a live one. Current kit: 0 px. The kit before the lift UI pass (0bd7ef1): 43969 px, 33 over live; its trails are in `screenshots/panel-old-kit-trails.png`.

## Limits
- Constants are fitted to one probe, not to measured ghost strength; it tells clean from dirty, not exactly how dirty.
- Full-screen residue converts the framebuffer each call (~1 s at most); fine for tests, not per frame.
