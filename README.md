# ereader-skills

Turn an old Kindle or Kobo into a fast, modern reader on [KOReader](https://github.com/koreader/koreader), with a custom home screen (Shelf), speed patches, and a Wi-Fi dev kit (`ink`) that lets you, or Claude Code, screenshot, tap and hot-reload the reader from a Mac with no cables.

Verified on a Kindle Basic 7th gen (KT2, firmware 5.12.2.1.1) and a Kobo Aura ONE (firmware 4.38), both on KOReader v2026.07.1. Other models may work; anything not tested is marked so in the docs.

## What you get
- **Shelf**: a home screen of covers, tiles or names, sorted by recent or newest, with Wi-Fi, front light and battery popups, auto light by schedule or light sensor, power save, and edge swipes for brightness and warmth. Light controls hide on readers without a front light.
- **Speed**: full CPU clock while reading, faster page turns, the stock UI stopped while KOReader runs. Details: [speed.md](speed.md) (Kindle), [speed-kobo.md](speed-kobo.md).
- **Send**: drop a book in a folder on the Mac (Kindle) or send it from your phone through [bookdrop.cc](https://bookdrop.cc) (the Shelf's Send app shows a 4-letter code; no account); the Mac folder is set up in [koreader-install.md](koreader-install.md) step 4; long-press a book and pick "Send to…" to send it to another reader.
- **ink**: a CLI to drive the reader over Wi-Fi (`ink shot`, `ink tap`, `ink reload shelf`). Claude Code uses it through the bundled skill.

## Needs
- A Mac (the dev kit uses `sips`, `launchctl`) with [Homebrew](https://brew.sh), git and Python 3.14 or newer (`brew install git python`).
- The reader on the same Wi-Fi as the Mac.
- A USB cable for the first setup only.

## Steps

### 1. Mac
```bash
git clone <this repository's URL> ereader-skills && cd ereader-skills
./install.sh
downloads/fetch.sh
```
`install.sh` puts `ink` on your PATH, links the Claude Code skill and makes one SSH key per reader. `fetch.sh` downloads KOReader and the Kindle tools and checks their hashes.

### 2a. Kindle: jailbreak, then KOReader
Read [kindle-jailbreak.md](kindle-jailbreak.md) all the way through first. The one rule: **turn on airplane mode before you start and keep it on until OTA updates are blocked.** An automatic update can close the jailbreak hole, and some updates can't be undone.
Then follow [koreader-install.md](koreader-install.md), Kindle part, and keep [kindle.md](kindle.md) at hand: it lists what works on the Kindle and its safety rules.
Once OTA is blocked (jailbreak step 5), turn airplane mode off.

### 2b. Kobo: KOReader
Kobos need no jailbreak. Follow [kobo.md](kobo.md): install KOReader with NickelMenu, then then optionally [koboot](koboot/koboot.md) to boot straight into KOReader.

### 3. Connect ink
1. Start KOReader once (Kindle: open "KOReader" in the library; Kobo: the NickelMenu entry) and join Wi-Fi from its top menu. The first start creates its settings.
2. In KOReader: top menu > settings (gear) tab > Network > SSH server: "Login with key only" on, "Login without password (DANGEROUS)" off, "Start SSH server with KOReader" on.
3. Plug in USB and copy the key `install.sh` made, `~/.ssh/kindle_ed25519.pub` (or `kobo_ed25519.pub`), to `koreader/settings/SSH/authorized_keys` (Kobo: `.adds/koreader/settings/SSH/authorized_keys`). Eject with `sync; diskutil unmount`, never force.
4. Start the SSH server from the same menu (or restart KOReader), then on the Mac:
```bash
ink -d kindle find
ink -d kindle info
ink -d kindle shot
```
`find` scans your Wi-Fi for the reader's SSH port and remembers its address. The first `ink` run writes `~/.config/ink/devices.json` with a `kindle` and a `kobo` entry; `-d` picks one, and without it `ink` uses `kindle`.

### 4. Shelf and the speed patches
```bash
ink -d kindle install
```
Pushes the Shelf plugin and the speed patches, then restarts KOReader. Each patch checks the hardware and skips what your reader lacks. The `ink-eval` patch comes along too: it is what lets `ink eval` and `ink reload` work, and it costs nothing while idle. `install shelf` or `install patches` does one part; running it again changes nothing unless a file differs. Use `-d kobo` for a Kobo.

## Using it with Claude Code
The skill `ereader` loads [_index.md](_index.md), which maps every doc and the dev loop. Ask things like "make the Shelf header bigger on the Kindle" and Claude edits the plugin, hot-reloads it with `ink reload` and checks the screenshot.

## Safety
- Never update the Kindle firmware after jailbreaking unless the jailbreak docs say the version is safe.
- Eject USB with `sync; diskutil unmount`, never force it.
- `ink` only touches KOReader's own files and settings. It never writes firmware.

## License
AGPL-3.0, like KOReader. Third-party installers fetched by `downloads/fetch.sh` keep their own licenses.
