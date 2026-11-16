# Merge checklist: feat/kindle-parity

Try each on the device; expected result after the arrow.

## Kobo
1. Shelf opens on start, home folder is Books → library shows, no errors in `ink log`.
2. Settings > Device: CPU speed toggle → governor follows (`ink info`).
3. Page turns on DU, read 20 pages in dim light → no lasting ghosting (still unchecked).
4. Auto light by sensor in a dark room → light comes on at the set threshold (still unchecked).
5. `ink install all` twice → second run says unchanged, no restart.

## Kindle
6. Shelf opens, home is documents, power-save text shows without a light → correct.
7. Reader gear tab, first item Page turns: Fast / Quality → Quality is default; Fast flashes less.
8. Online covers on Wi-Fi → covers fill in for books without one. Verified 2026-11-16: Kindle looked up 61 books in about 4 min, 4 new covers, medium tiles fine. The all-black tile is The Initiates of the Flame, whose scanned cover really is a black binding.
9. All four speed patches apply, `ink eval 1+1` answers 2.

## Both
10. Book long-press > Send to…, enter the other reader's code → progress every 10%, then sent; the other reader receives it. Only Kobo to server was tested, never a real receive on the Kindle.
11. Send to… with a wrong code, with Wi-Fi off, with a file over 50 MB → clear reason each time.

12. Read README top to bottom as a newcomer → every step in order, links work.

## Audit against global rules
- No tests added: Lua plugin on device, verified by use. Fits the Tweak/Feature tiers, but covers.lua (213 lines) has no golden check.
- Device-dependent checks above (3, 4, 10) are not verified — rule "test every feature" not fully met.
- README cold-reader dry run done; 16 findings fixed (Kindle doc linked, one SSH path, no duplicate key or devices.json steps, Kobo install section, jailbreak recovery). The new Kobo install section is not tested from scratch.
- No system doc for covers.lua beyond shelf.md lines; acceptable since it is part of Shelf.
