<div align="center">

```
████████╗███╗   ███╗███████╗██████╗ ██╗█████╗
╚══██╔══╝████╗ ████║██╔════╝██╔══██╗██║██╔══██╗
   ██║   ██╔████╔██║█████╗  ██║  ██║██║███████║
   ██║   ██║╚██╔╝██║██╔══╝  ██║  ██║██║██╔══██║
   ██║   ██║ ╚═╝ ██║███████╗██████╔╝██║██║  ██║
   ╚═╝   ╚═╝     ╚═╝╚══════╝╚═════╝ ╚═╝╚═╝  ╚═╝
```

# tmedia

**Telegram media, formatted `.md` & universal web downloader — native Android app, Windows `.msi`, Linux `.deb`, and terminal CLI.**

![Python](https://img.shields.io/badge/python-3.8%2B-blue) ![Platform](https://img.shields.io/badge/platform-Android%20%7C%20Windows%20%7C%20Linux%20%7C%20Termux-lightgrey) ![License](https://img.shields.io/badge/license-MIT-green) ![Status](https://img.shields.io/badge/release-v1.5.0-cyan)

[Direct Downloads](#direct-downloads-zero-command-installers) · [Features](#features) · [Universal Web Downloader](#universal-web-downloader-v15) · [Zero-login setup](#zero-login-setup) · [Install](#install) · [Usage](#usage) · [CLI](#cli-reference) · [Security](#security--privacy)

</div>

---

## Direct Downloads (Zero-Command Installers)

No Termux, no `git clone`, and no `pip` setup required — pick your platform from [`assets/`](assets/README.md) or [GitHub Releases](https://github.com/jjkh1673-tech/tmedia/releases/latest):

| Platform | Format | Architecture / Scope | Direct Download |
|---|---|---|---|
| **Android** (Modern phones) | `.apk` *(Native Studio UI, 5 themes, no Termux)* | 64-bit (`arm64-v8a`) | [tmedia-1.5.0-android-arm64-v8a.apk](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-arm64-v8a.apk) |
| **Android** (Older 32-bit devices) | `.apk` *(Native Studio UI, 5 themes, no Termux)* | 32-bit (`armeabi-v7a`) | [tmedia-1.5.0-android-armeabi-v7a.apk](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-armeabi-v7a.apk) |
| **Windows** | `.msi` *(CLI setup — bundled `tmedia.exe` + `ffmpeg`)* | Windows x64 | [tmedia-1.5.0-windows-x64.msi](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-windows-x64.msi) |
| **Linux** (Ubuntu / Debian / BackBox) | `.deb` *(CLI setup — `tmedia` command)* | All (`all`) | [assets/tmedia_1.5.0_all.deb](assets/tmedia_1.5.0_all.deb) · [Release .deb](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia_1.5.0_all.deb) |

> Android includes a native Kotlin + Jetpack Compose Studio UI (5 designer themes: *Obsidian Studio*, *Nordic Paper*, *Emerald Console*, *Cinema Noir*, *Amber Atelier*), embedded Python 3.11 + Telethon + `yt-dlp` + FFmpegKit MP3/MP4 muxing, background foreground-service downloads to `Downloads/tmedia/`, Share Sheet receiver, and zero-login `.tar.gz` profile import.
> Windows (`.msi`) and Linux (`.deb`) install the clean terminal `tmedia` CLI directly onto your `PATH`.

---

## Why tmedia?

`curl` / `wget` cannot download a `t.me` **message** link — Telegram media is served
over MTProto, not HTTP. `tmedia` talks to the Telegram API directly with
[Telethon](https://github.com/LonamiWebs/Telethon), streams the raw bytes to
disk, and keeps the **exact original filename, extension and embedded metadata**.

No re-encoding. No `file (1).mkv`. No raw Python tracebacks. No re-login on
every machine you own.

---

## Features

| | |
|---|---|
| 🔐 **Zero-login recovery** | Auto-discovers API credentials and reuses an existing authorised session. Set it up once, use it everywhere. |
| 📦 **Portable profile** | `tmedia --export-profile` → `tmedia --import-profile` moves a login between PCs with **no new code**. |
| 🧭 **Compact `>` guide** | Only when nothing can be recovered; 7 short lines instead of a wall of text. |
| ⚡ **Async + parallel** | Up to `--workers` concurrent 256 KiB MTProto chunk streams, with automatic byte-verified fallback. |
| 🎯 **Exact fidelity** | `DocumentAttributeFilename` verbatim, raw byte stream, message date as `mtime`, atomic commit. |
| 🔗 **Public + private** | `t.me/user/123`, `t.me/s/user/123`, `t.me/c/…/…`, and `tg://` deep links. |
| 🌐 **Universal Web Downloader** | Menu `[4]` & `--web`: downloads PDFs/files directly, lists MP4 resolutions, offers **MP4 vs MP3**, and scans arbitrary webpages for embedded media (`yt-dlp` + HTTP + HTML parser). |
| 📝 **Text-only as `.md`** | `-t / --text` & Menu `[3]` save text as formatted `.md` with context-based filename. |
| 🖥️ **Beautiful CLI** | [Rich](https://github.com/Textualize/rich) banner, panels, speed / ETA / size bars, overall batch tracker. |
| 📂 **Batch mode** | `zenity` file picker with a guaranteed headless fallback; one bad link never aborts the batch. |
| 🛡️ **Human errors** | Invalid URLs, non-member channels, deleted posts, `FloodWait`, network drops → one calm line each. |
| 🧩 **Cross-platform** | Ubuntu/BackBox installer, Windows PowerShell setup, Termux setup. |
| 🧠 **Deep detection** | Single-account MTProto resolver: folders, archived + saved dialogs, Saved Messages forwards, `?comment=` groups, album anchors & web media. |

---

## Zero-login setup

> **This is the answer to "I don't want to log in anywhere again just to get an API key".**

Telegram requires every third-party client to have an `api_id` / `api_hash`
pair (from <https://my.telegram.org>). tmedia obtains them **once** and then
never asks again:

```
  tmedia --doctor
        │
        ├─ 1. ~/.config/tmedia/config.json ............ found → reuse ✔
        ├─ 2. TMEDIA_API_ID / TMEDIA_API_HASH env .... found → reuse ✔
        ├─ 3. local .env / other Telegram tool configs  found → reuse ✔
        └─ 4. nothing found ........................... show compact '>' guide
```

Session recovery runs in parallel:

```
  tmedia  →  ~/.config/tmedia/session.session valid? ── yes ─→ zero login ✔
             └─ no → scan for any authorised Telethon *.session on this
                     machine → copy it (0600) → zero login ✔
```

### Move your existing login from PC-1 to the laptop (recommended)

```bash
# On PC-1 (where tmedia is already logged in):
tmedia --export-profile
# → ./tmedia-profile-20261118-2030.tar.gz   (mode 0600)

# Copy that file to the laptop (USB / scp / encrypted channel), then:
tmedia --import-profile ~/tmedia-profile-20261118-2030.tar.gz
tmedia --doctor     # credentials: config.json | session: valid (no login needed)
```

That is **zero new login, zero new API registration**. The profile contains
`config.json` + `session.session` only.

### Or use environment variables (great for dotfiles / multiple machines)

```bash
# add to ~/.bashrc, ~/.profile or ~/.config/environment.d/tmedia.conf
export TMEDIA_API_ID=12345678
export TMEDIA_API_HASH=0123456789abcdef0123456789abcdef
export TMEDIA_PHONE=+8801XXXXXXXXX          # optional if a session exists
export TMEDIA_DOWNLOAD_DIR="$HOME/Downloads" # optional
```

Accepted aliases: `TELEGRAM_API_ID`, `TG_API_ID`, `API_ID` (and the matching
`*_HASH` / `*_PHONE` keys), plus `.env` files (`export KEY=VALUE` supported).

### Or set them once, non-interactively

```bash
tmedia --api-id 12345678 --api-hash 0123456789abcdef0123456789abcdef --phone +8801XXXXXXXXX
```

### First-ever run, when nothing is recoverable

A small `>` guide appears inline — no full-screen panel, no confusion:

```text
> No API credentials found here. One-time setup (~60s), no new app install:
>   1. https://my.telegram.org  ->  phone login  ->  'API development tools'
>   2. Create an app -> copy App api_id (number) + App api_hash (32 chars)
>   3. Paste below. Saved once; tmedia never asks again.
>   Telegram Desktop detected (/opt/Telegram/Telegram); its encrypted tdata is NOT importable
>   by third-party clients. To reuse PC-1's login with ZERO new login:
>       tmedia --export-profile  ->  copy .tar.gz  ->  tmedia --import-profile <file>
>   Or export TMEDIA_API_ID / TMEDIA_API_HASH (and TMEDIA_PHONE) in your shell.
```

> **Honest technical note.** Telegram Desktop stores its login in encrypted
> `tdata`, a completely different format that **no third-party MTProto client
> can import**. Its bundled official-app `api_id`/`api_hash` are also not
> reused here — using another application's credentials violates Telegram's
> ToS and risks account limits. tmedia therefore recovers what is legitimately
> portable: your own API pair, your own Telethon sessions, and your own
> exported profile. Telegram Desktop is auto-detected only to explain this
> and to point you at the zero-login profile route.

---

## Deep single-account detection (v1.3)

`tmedia` keeps one clean logged-in session (`~/.config/tmedia/session.session`)
and resolves everything that single account can legitimately reach:

1. **Link normalization**: `t.me/<user>/<id>`, `t.me/s/<user>/<id>`,
   `t.me/c/<id>/<id>`, forum topic `/c/<id>/<topic>/<id>`,
   `tg://resolve?domain=...&post=...`, and `tg://privatepost?channel=...&post=...`.
2. **Private peer recovery**: local cache (`-100…`, `PeerChannel`, `PeerChat`),
   `channels.GetChannels(InputChannel(id, 0))`, `messages.GetChats`, custom
   dialog folders (`GetDialogFilters`), active + archived (`folder=1`) dialogs,
   and saved/monoforum dialogs (`GetSavedDialogs`).
3. **Saved Messages fallback**: if a private `/c/` channel post is inaccessible
   directly, scans Saved Messages (`'me'`) for a forwarded copy matching that
   channel + message ID.
4. **Discussion & media inspection**: resolves `?comment=<id>` inside linked
   discussion supergroups, falls back to sibling items when an album's linked
   caption post (`grouped_id`) has no file itself, and extracts documents/photos
   from `MessageMediaWebPage`, `MessageMediaGame`, and unlocked media.

> **Honest Telegram server boundary.** If your logged-in account is **not** a
> member of a private `/c/` channel (and has not forwarded that post to Saved
> Messages), Telegram's servers refuse to return the channel's `access_hash` or
> post data (`CHANNEL_PRIVATE`). No single-account MTProto client can bypass
> server-side membership checks. Join the channel in Telegram with that account
> (or forward the post to Saved Messages) and retry.

---

## Install

### Debian / Ubuntu / BackBox — `.deb` Package (Recommended)

```bash
sudo apt install ./assets/tmedia_1.5.0_all.deb
tmedia --doctor
tmedia
```

Installs the CLI into `/opt/tmedia` with an isolated PEP-668 venv, puts `tmedia` on `/usr/bin/tmedia`, adds a terminal desktop entry, and preserves `~/.config/tmedia/{config.json,session.session}`.

### Linux — script fresh install (Ubuntu / BackBox / Debian)

```bash
chmod +x install_tmedia.sh
sudo bash install_tmedia.sh       # deletes itself on success; keep a copy first
tmedia
```

The installer: escalates with `sudo`, detects `$SUDO_USER` (so `~` is **your**
home, not `/root`), installs only missing `python3 / python3-venv / python3-pip
/ zenity / ffmpeg`, creates a PEP-668-safe venv at `/opt/tmedia/venv` with
`Telethon / rich / yt-dlp / cryptg`, embeds `src/tmedia.py` into `/opt/tmedia/tmedia.py`,
and registers `/usr/local/bin/tmedia`. On success an `EXIT` trap removes all
temp files, the pip cache and the installer itself.

> Keep a copy: `cp install_tmedia.sh ~/install_tmedia.sh && sudo bash ~/install_tmedia.sh`

### Linux — upgrade an already-installed v1.0.x – v1.4.x (your case)

```bash
chmod +x upgrade_tmedia.sh
sudo bash upgrade_tmedia.sh
tmedia --doctor
tmedia
```

It replaces **only** `/opt/tmedia/tmedia.py`, preserves
`~/.config/tmedia/{config.json,session.session}`, rolls back automatically on
failure, and is idempotent. **No new login.**

### Windows

Double-click **[`tmedia-1.5.0-windows-x64.msi`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-windows-x64.msi)** (installs standalone `tmedia.exe` CLI + `ffmpeg` + Start Menu launcher + system `PATH` with no Python install needed), **or** run the PowerShell venv setup:

```powershell
powershell -ExecutionPolicy Bypass -File .\assets\setup_windows.ps1
# reopen the terminal, then:
tmedia --doctor
```

Creates `%LOCALAPPDATA%\tmedia\{venv,tmedia.py,tmedia.cmd}` and adds that
folder to the user `PATH`. `zenity` and `os.pwrite` don't exist on Windows, so
the terminal file-picker fallback and Telethon's `download_media` path are used
automatically — no code changes needed.

### Android — Native App (`.apk`, No Termux Needed)

Install the APK directly for your CPU architecture from [`assets/`](assets/README.md) or [Releases](https://github.com/jjkh1673-tech/tmedia/releases/latest):

- **64-bit (`arm64-v8a`)** — all modern Android devices (2017+)
- **32-bit (`armeabi-v7a`)** — older / 32-bit Android phones

Features: 5 Studio UI themes (*Obsidian Studio*, *Nordic Paper*, *Emerald Console*, *Cinema Noir*, *Amber Atelier*), Share-Sheet link catching, Telegram MTProto single-account engine + `.tar.gz` profile import, MP4 quality selector & FFmpeg MP3 audio extraction, and direct saving into `Downloads/tmedia/`.

### Termux (Android CLI)

```bash
bash assets/setup_termux.sh
termux-setup-storage          # grant shared storage, once
tmedia
```

Installs into `$HOME/.tmedia/venv`, creates `$PREFIX/bin/tmedia`, and points
downloads at `~/storage/downloads` (falls back to `~/Downloads`).

---

## Usage

```text
╭─ Main Menu ───────────────────────────────────────────────────────────╮
│   [1] Download Media via Direct Link (Telegram)                       │
│   [2] Download Media from a Text File (Batch Mode)                    │
│   [3] Download Text Only (Formatted .md File)                         │
│   [4] Download from Any Website / URL (Video, Audio, PDF, File)       │
│   [0] Exit                                                            │
╰───────────────────────────────────────────────────────────────────────╯
```

```bash
tmedia                                          # interactive menu
tmedia --web                                    # standalone Web Downloader menu (no Telegram login)
tmedia -l https://t.me/c/1234567890/42          # one private-channel post
tmedia -l https://youtu.be/VIDEO_ID             # any website/YouTube -> choose MP4 quality or MP3
tmedia -l https://youtu.be/VIDEO_ID --mp3       # extract MP3 audio directly
tmedia -l https://youtu.be/VIDEO_ID --mp4 -q 720  # 720p MP4 directly
tmedia -l https://example.com/report.pdf        # direct PDF / ZIP / file download
tmedia -t -l https://t.me/durov/123             # text only as .md (exact format & context name)
tmedia -t -b ~/links.txt --text-format plain    # batch text export as raw plain .txt
tmedia -b ~/links.txt                           # batch, no GUI picker
tmedia -b ~/links.txt -j 3                      # 3 concurrent links
tmedia -o ~/Videos -w 8                         # custom dir, 8 chunk workers
tmedia --doctor                                 # offline self-diagnosis
```

---

## Universal Web Downloader (v1.5)

Any non-Telegram `http://` / `https://` URL (via Menu `[4]`, `--web`, or `-l <url>`) skips Telegram login completely and inspects the URL automatically:

1. **Direct files (`.pdf`, `.zip`, docs, images, binaries)**: HTTP `HEAD` / `Range GET` reads `Content-Type`, `Content-Length`, and `Content-Disposition` filename, then streams atomically into `~/Downloads`.
2. **Videos & streaming sites (YouTube, Facebook, Instagram, TikTok, Vimeo, direct `.mp4`, `.m3u8`)**: probes available streams via `yt-dlp`, displays a choice between **`[1] Video (MP4)`** and **`[2] Audio Only (MP3)`**, lists every supported resolution (`2160p 4K`, `1080p FullHD`, `720p HD`, `480p`, `360p`, etc.) with estimated sizes, and saves clean MP4 or MP3.
3. **Arbitrary websites (like `ssvid.net`, `fsaved.com`, or pages embedding `<video>` / `<source>` / `og:video` / `.pdf`)**: scans the page HTML/JSON for embedded media and file links and lets you pick which resource(s) to download.

> Tip: Install `ffmpeg` (done automatically by `install_tmedia.sh` / `upgrade_tmedia.sh`) for MP3 conversion and merging 1080p+ adaptive MP4 streams.

Batch file (`examples/links.example.txt`): one link per line; blank lines and
`#` comments are ignored, duplicates are skipped, invalid lines are reported
and the rest still download.

---

## CLI reference

| Flag | Default | Meaning |
|---|---|---|
| `-l, --link URL` | — | Download one link, no menu |
| `-b, --batch FILE` | — | Batch file (skips the GUI picker) |
| `-o, --output DIR` | `$TMEDIA_DOWNLOAD_DIR` or `~/Downloads` | Destination |
| `-j, --jobs N` | `1` | Concurrent links in batch (`1` = sequential) |
| `-w, --workers N` | `4` | Parallel chunk streams per large file |
| `-t, --text` | off | Save post text only as formatted `.md` (context-named file) |
| `--text-format FMT` | `md` | Output format for `--text`: `md` (default), `txt`, or `plain` (raw text) |
| `--web` | off | Standalone Web Downloader mode (never asks for Telegram login) |
| `--mp4` / `--mp3` | ask | Download web video as MP4 or extract audio as MP3 without asking |
| `-q, --quality Q` | best / ask | Preferred MP4 height (`2160`, `1080`, `720`, `480`, `360`, `best`) |
| `--no-parallel` | off | Always use Telethon's single-stream downloader |
| `--overwrite` / `--skip-existing` | ask / skip | Collision policy (never auto-renames) |
| `--api-id`, `--api-hash`, `--phone` | — | Set/save credentials non-interactively |
| `--export-profile [FILE]` | `./tmedia-profile-<date>.tar.gz` | Bundle login for another PC |
| `--import-profile FILE` | — | Restore login with zero new code |
| `--doctor` | — | Offline credentials, session and Telegram Desktop check |
| `--logout` | — | Delete local session + credentials |
| `--no-banner` | off | Suppress ASCII banner |
| `-V, --version` | — | Print version |

Environment: `TMEDIA_CONFIG_DIR`, `TMEDIA_DOWNLOAD_DIR`, `TMEDIA_API_ID`,
`TMEDIA_API_HASH`, `TMEDIA_PHONE` (+ aliases listed above).

---

## Supported links

| Link | Result |
|---|---|
| `https://t.me/durov/123` | Public post |
| `https://t.me/s/durov/123` | Public web-preview post |
| `t.me/durov/123?single` | Public post (scheme optional) |
| `https://t.me/c/1234567890/42` | Private / restricted post |
| `https://t.me/c/1234567890/12/987` | Post inside a forum topic |
| `https://telegram.me/name/9` | Legacy host aliases |
| `https://t.me/c/1234567890/42?thread=12` | Thread / topic hint |
| `https://t.me/durov/123?comment=45` | Discussion reply (incl. linked supergroups) |
| `tg://resolve?domain=durov&post=123` | Desktop/mobile deep link (public) |
| `tg://privatepost?channel=1234567890&post=42` | Desktop/mobile deep link (private) |

Private `/c/` links become the MTProto id `-100…`; tmedia resolves them across
`PeerChannel`, `channels.GetChannels`, `messages.GetChats`, custom dialog
folders, active + archived dialogs, saved/monoforum dialogs, and forwarded
copies in Saved Messages. **Your logged-in account must be a member** (or have
the post forwarded in Saved Messages) — this is a Telegram server rule.

Not supported: invite links (`t.me/+…`, `joinchat`), and Telegram stories
(`t.me/<user>/s/…`). Non-Telegram `http://` / `https://` URLs are handled
automatically by the **Universal Web Downloader (v1.5)**! If a linked Telegram
album anchor (`grouped_id`) carries only text, tmedia automatically picks the
first media neighbour in that album.

---

## Fidelity, speed and errors

* **Bytes**: streamed verbatim from MTProto → hidden `.tmedia-*.part` →
  `os.replace()` atomic commit. EXIF / ID3 / subtitles / container metadata
  survive. No partial files. `mtime`/`atime` = Telegram message date; mode `0644`.
* **Filename**: `DocumentAttributeFilename` untouched except for path
  traversal, NUL/control chars and `NAME_MAX`. Photos (which have no Telegram
  filename) get `photo_YYYY-MM-DD_HH-MM-SS_<msgid>.jpg`.
* **Speed**: asyncio + strided `iter_download` with `os.pwrite` into a
  pre-allocated file; any failure (CDN redirect, expired file reference,
  odd media, Windows, older Telethon) falls back to `download_media()` after a
  byte-count verification. `cryptg` accelerates decryption when available.
* **Errors**: every exception becomes one human line — no tracebacks, ever.
  Batch mode continues past failures and prints a final
  `Downloaded / Skipped / Failed` summary.

---

## Security & privacy

* `~/.config/tmedia/` → `0700`; `config.json`, `session.session*`, exported
  profiles → `0600`.
* **A session file contains a live Telegram auth key.** Never commit, paste or
  share it. `.gitignore` blocks `*.session`, `config.json`, `.env` and
  `*.tar.gz` profiles. Profile archives strictly whitelist member names
  (no path traversal on import).
* `tmedia --logout` deletes local credentials/session. Revoke a device on
  Telegram: *Settings → Privacy and Security → Active Sessions*.
* Only download content your account is authorised to access. Respect
  Telegram's ToS and third-party copyright. This project is not affiliated
  with Telegram.

---

## Repository layout

```
tmedia/
├── README.md                     ← this file
├── LICENSE                       MIT
├── CHANGELOG.md
├── CONTRIBUTING.md
├── .gitignore
├── src/tmedia.py                 canonical, complete Python source
├── install_tmedia.sh             fresh install (embeds src/tmedia.py)
├── upgrade_tmedia.sh             in-place upgrade (embeds src/tmedia.py)
├── assets/
│   ├── setup_windows.ps1
│   └── setup_termux.sh
├── examples/links.example.txt
├── tests/
│   ├── test_v15.py               single-account deep resolution, text-only, zero-login & universal web downloader
│   └── test_engine.py            bytes / batch / menu regression
├── scripts/publish_github.sh     one-command public repo publish (gh CLI)
└── .github/workflows/ci.yml      syntax + sync + two offline test suites
```

The two shell scripts embed `src/tmedia.py` verbatim; CI fails if they drift
out of sync. CI also runs `bash -n`, `ast.parse`, `--version`, `--help`,
`tests/test_v15.py` and `tests/test_engine.py` (no Telegram account needed).

### Publish to GitHub (public)

Arena has no GitHub connector in this session, so push from your own machine:

```bash
cd tmedia-repo
gh auth login                       # once
bash scripts/publish_github.sh      # creates <you>/tmedia --public and pushes
# or: bash scripts/publish_github.sh my-user/my-repo
```

The script refuses to stage any `*.session`, `config.json` or profile archive.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `tmedia: command not found` | Re-run the installer; reopen the terminal (Windows PATH). |
| `tmedia --doctor` says `API credentials: NOT FOUND` | `tmedia --import-profile <file>` or set `TMEDIA_API_ID` / `TMEDIA_API_HASH`, or follow the `>` guide once. |
| `You are not a member of this private channel` | Join with the same account, then retry. |
| Login code rejected / expired | Restart `tmedia`; codes expire quickly. |
| `session is no longer valid` | `tmedia --logout`, then re-import a profile or log in once. |
| GUI file dialog missing | Expected on headless/Windows/Termux → terminal path prompt. |
| Slow downloads | Install `cryptg`, try `-w 8`; avoid very high `-j` (rate limits). |

## Uninstall

```bash
tmedia --logout
sudo rm -rf /opt/tmedia /usr/local/bin/tmedia      # Linux
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Issues, forks and reviews are very
welcome — especially platform fixes, album support and translations.

## License

[MIT](LICENSE) · © 2026 tmedia contributors. Not affiliated with Telegram.
