# guard: a bad change can never lock ink out

Built 2026-11-21 after `patch-fast-wifi.lua` left the Kobo without Wi-Fi and SSH, and USB was the only way back.
Every change ink makes is undone by the device itself unless ink confirms it worked. The undo needs no Mac, no
network, no USB and no touch.

## Parts
| Here | On the device | Job |
|---|---|---|
| `guard.sh` | `<koreader>/../guard/` (Kobo `.adds/guard`, Kindle `/mnt/us/guard`) | Snapshot, timer, revert, Wi-Fi and SSH bring-up |
| `patch-guard.lua` | `patches/1-0-guard.lua` | Boot guard inside KOReader: runs before every other patch |
| `../koboot/rootfs/koboot-launch.sh` | `/usr/local/koboot/` | Runs `guard.sh boot` and starts `guard.sh keep` once per boot (Kobo), with or without koboot.sh |

Install: `ink guard install` (guard.sh, the boot patch, and on Kobo the launcher and udev rule). `ink install patches`
keeps the boot patch current.

## What protects what
1. A patch that fails to load or throws: KOReader already runs each patch under pcall and skips it. The boot patch
   then moves it to `guard/quarantine/<time>/`, so it can't fail again, and `ink install` reports it.
2. A patch that crashes or hangs KOReader at start: the boot patch counts starts that never settle (10 s of a
   running UI). After two in a row, the next start moves every other patch to quarantine. `ink stop` resets the count.
3. A change that cuts Wi-Fi or SSH: `ink install` (and `ink set` for keys with wifi, network or ssh) first runs
   `guard.sh arm`, which snapshots the paths it is about to touch and starts a detached timer (120 s; 300 s for
   networking changes). ink commits only after KOReader restarted and a screenshot worked; for a change that replaces
   NetworkMgr methods or drives wpa_supplicant or dropbear, also after Wi-Fi off and on through KOReader's own
   NetworkMgr: the device logs each step to `/tmp/ink-wifi-cycle`, and ink needs exactly "off false" (radio really
   down) then "on" within 120 s, then SSH up and steady for 45 s. It judges by that log, not by when SSH drops: a
   check by SSH timing alone once committed a patch whose Wi-Fi-on gave up later. Anything short of that is no commit. No commit: the timer stops KOReader, moves the change to quarantine, restores the
   snapshot, brings Wi-Fi and SSH up, and starts KOReader again.
4. The device reboots before the commit: `guard.sh boot` (koboot launcher) restores the snapshot before KOReader starts.
5. Wi-Fi or SSH lost during development (after a reboot, a wake, a menu tap): `guard.sh keep`, started at boot by
   the launcher and again by the boot patch, checks every 15 s while KOReader runs and is awake, and only within
   60 minutes of ink's last connection (outside that window it sleeps 2 min between looks, 2026-11-21) (every connection touches `guard/dev`). After 60 s down it runs
   `guard.sh net`; while no saved network is in range it retries after 2, 4, then every 8 minutes. It stands aside
   while a change is armed, so a patch that breaks Wi-Fi still fails ink's check and gets reverted. Outside that
   hour it does nothing, and the owner's Wi-Fi off stays off. Wi-Fi turned off by hand in KOReader stays off during
   the hour too: `patch-wifi-auto-off.lua` leaves `guard/wifi-off`, the keeper stands aside while it exists, and the
   next connection removes it. The auto-off (Wi-Fi unused) leaves no marker and never acts within the hour.
6. The owner is told once, on screen, after the next settled start ("Guard: Reverted the last change ...").

ink never blocks on a lost link: after a failed check it waits for the device (rescanning, as the address may
change), reads `guard.sh status`, and exits with "reverted by the guard". The next command just works.

## Wi-Fi bring-up (`guard.sh net`)
Stock path first (`enable-wifi.sh`, wpa_supplicant with its conf, 15 s). If no network completes, every conf
network is enabled in memory (`wpa_cli enable_network all`), KOReader's own networks from `settings/network.lua`
are added (hex SSID, stored PSK), a scan is forced (30 s), then `obtain-ip.sh`. Nothing is written to the conf.
Then dropbear is started if it is not running, as KOReader's SSH plugin starts it. `enable-wifi.sh` needs
`WIFI_MODULE`, read from the running KOReader's environment. A lock keeps the timer and the keeper from running it
twice at once.

## The Wi-Fi lockout of 2026-11-21 (confirmed on the device)
- KOReader never writes `wpa_supplicant.conf` and never sets `disabled=1`: it keeps its own networks in
  `settings/network.lua` and adds them to wpa_supplicant at run time (`addNetwork`, `enableNetworkByID`), unsaved.
  `disabled=1` comes from Nickel, which saves the conf with only its current network enabled.
- On the device the conf has `spindu` enabled, five others `disabled=1`, and `spinduliukai` (the Mac's network) not
  at all; it lives only in `network.lua`.
- Stock `turnOnWifi` scans and authenticates any network from `network.lua` it sees, so it finds `spinduliukai`.
  `restore-wifi-async.sh` only waits for wpa_supplicant's conf networks, so with only `spindu` enabled and out of
  reach it logs "Failed to connect to preferred AP", runs `disable-wifi.sh` (the 11:08 failure, before the patch)
  and gives up.
- `patch-fast-wifi.lua` routed every Wi-Fi-on through that script, so Wi-Fi could never come back.
- Fix without a patch: connect once from Nickel to the network the Mac uses, or let `guard.sh net` enable all.

## Verified on the Kobo 2026-11-21
- Start settles: `guard/starts` cleared 10 s after start.
- Syntax-error patch and `error("boom")` patch: quarantined at install, notice on screen, Kobo stayed reachable.
- Crash loop (`os.exit(1)` patch): koreader.sh restarts after each crash (15 s pause; after 5 it reboots under
  koboot). The third start moved every patch out and SSH was back in 43 s. Every patch goes, the good ones too:
  remove the bad one from the pack, then `ink install patches` puts the good ones back.
- Timer heal (`guard.sh arm 20 patches` plus a dummy patch): dummy quarantined, KOReader restarted, dropbear up.
- Wi-Fi killer (`patch-fast-wifi.lua`): ink's Wi-Fi check failed with no SSH for 120 s, and at 300 s the guard
  healed: stock path failed, every saved network joined `spinduliukai` in 6–8 s, patches back to the good five.
  An earlier ink judged by SSH timing and committed it; that is why the check now reads the device's own log.
- Harmless patch that only mentions `wpa_cli`: Wi-Fi off and on logged, committed in 91 s.
- Reboot while armed, plus a dummy patch: healed at boot 18 s after the reboot, notice shown once on screen.
  KOReader's own Wi-Fi restore then failed (only Nickel's network is tried); before the keeper that needed a touch.
  With the keeper: SSH back 103 s after the reboot, no touch.
- Wi-Fi turned off by hand in KOReader: the keeper brought it back after 90 s. Changed 2026-11-21 at the owner's
  request: a hand-off now stays off (`guard/wifi-off`).
- Wi-Fi off with `guard/dev` older than an hour: the keeper did nothing for 100 s, as meant.

## Limits
- Kindle: timer and boot patch only; no boot hook, no keeper and no Wi-Fi bring-up (its framework owns Wi-Fi).
  Untested there.
- The keeper only acts while KOReader runs, and only within an hour of ink's last use. In Nickel (boot cancelled,
  or after exit) Nickel owns Wi-Fi. A reboot more than an hour after ink's last use is not rescued.
- With no saved network in range, the keeper scans every 8 minutes while KOReader is awake, which costs battery.
- A change made outside ink (by hand, from the menu) is not armed; only the boot patch covers it.
- A change that breaks the shell itself (busybox, rootfs) or the guard's own files is out of reach.
- The boot hook lives on the rootfs: a firmware update wipes it; `ink guard install` puts it back.
- If no saved network is in range, `guard.sh net` can't help; the guard still restores the files.
- A file deleted over USB while Linux has the vfat cached can still answer `test -f` and `md5sum` (it fooled
  `ink install` into "up to date"). Fix: `sync; echo 2 > /proc/sys/vm/drop_caches`.

## Recovery by hand
`ink guard status`, `ink guard heal`, `ink guard commit`, `ink guard net`. Log: `guard/guard.log`. Quarantined
files stay in `guard/quarantine/` until deleted. With no network at all: KOReader's Tools > More tools > Patch
management turns patches off by touch.
