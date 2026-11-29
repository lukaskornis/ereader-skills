# LocalSend

Books move between the reader and anything on the same Wi-Fi running the LocalSend app (phone, PC, Mac), and between readers with this plugin. Protocol: LocalSend v2 (github.com/localsend/protocol), plain HTTP on our side.

## Files
- `localsend.koplugin/logic.lua`: pure rules. Device info, request-line parsing, one receive session at a time (409 to a second sender, freed after 60 s idle), per-file tokens checked with the sender's IP, safe file names (no paths, no dotfiles, 200 bytes, UTF-8 safe cut), `name (1).ext` on clashes. Tested by `luajit localsend/logic_test.lua` (hostile names, a golden session tape).
- `localsend.koplugin/daemon.lua`: a separate process (`./luajit plugins/localsend.koplugin/daemon.lua /tmp/localsend/config.json`, run from the KOReader folder). Blocks in `socket.select` on the multicast socket (224.0.0.167:53317), the HTTP server (53317) and a localhost control socket (53318); wakes once a minute only to exit when KOReader's pid is gone. Uploads stream to `<inbox>/.localsend.part`, renamed when complete. Sending uses its own small HTTP client, TLS through luasec with no verification (LocalSend apps use self-signed certificates). A receiver that asks its user holds prepare-upload open, so that request waits up to 120 s.
- `localsend.koplugin/main.lua`: starts the helper on NetworkConnected (and at start when connected), kills it on NetworkDisconnected. Kindle: opens 53317 tcp and udp in iptables when `iptables` exists. Toasts on incoming and received, refreshes the file browser and Shelf. Tools > LocalSend: Receive books (on by default), Name (alias other devices see; default Kobo, Kindle or E-reader), Send this book (in a book). File browser long-press: Send nearby….
- `lstest.py`: Mac stand-in for the LocalSend app (`discover [IP]`, `send IP FILE`, `receive [S]`), stdlib only, returns when the expected message arrives.

## Helper ↔ KOReader
- Helper to KOReader: one JSON line appended to `/tmp/localsend/events`, then an EV_MSC/MSC_RAW "LSN" (0x4C534E) input event written to the FIFO `/tmp/localsend/kick`, which the plugin opened as an input device (same trick as `patch-ink-eval.lua`). No polling. Kinds: ready, peers, incoming, received (`last` true at the end of a session), send (steps asking, progress per 10 %, then ok and reason sent, declined, busy, skipped, gone, file, failed).
- KOReader to helper: one UDP datagram to 127.0.0.1:53318: `scan` (clear peers, announce), `send <fingerprint> <path>`, `receive on|off`, `quit`.
- Peers live in `/tmp/localsend/peers.json`, rewritten on change. A device at the same address and port with a new fingerprint replaces the old entry (plain-HTTP apps pick a new random fingerprint each start).
- Receive folder: `<home>/Books`, else `<home>/documents`, else home.
- Fingerprint: random 32 hex, kept in `localsend_fingerprint`.
- Must load at start: listed in `patch-lazy-plugins.lua`'s EAGER.

## Status
- 2026-11-29: the phone app uploads chunked with no Content-Length; read as 0 bytes, files landed empty. Now chunked bodies are read and a file whose size differs from prepare-upload is dropped (400). Both modes md5-checked from the Mac stand-in (`send --chunked`).
- 2026-11-29, Kobo Aura ONE: discovery both ways (the Mac stand-in and a Samsung phone's LocalSend app, https, showed up in the reader's peers), Mac → Kobo upload (468 KB in 0.4 s, md5 equal, both toasts), Kobo → Mac upload (md5 equal).
- Unverified: sending to an https LocalSend app (phone or PC), the Send dialog UI, Kindle (iptables, multicast).
- Wi-Fi auto-off turns Wi-Fi off after 2 idle minutes, which also takes the reader off LocalSend until Wi-Fi is on again.
