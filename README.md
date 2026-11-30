<div align="center">

<pre>
████████╗███╗   ███╗███████╗██████╗ ██╗█████╗
╚══██╔══╝████╗ ████║██╔════╝██╔══██╗██║██╔══██╗
   ██║   ██╔████╔██║█████╗  ██║  ██║██║███████║
   ██║   ██╔██╔╝██║██╔══╝  ██║  ██║██║██╔══██║
   ██║   ██║ ╚═╝ ██║███████╗██████╔╝██║██║  ██║
   ╚═╝   ╚═╝     ╚═╝╚══════╝╚═════╝ ╚═╝╚═╝  ╚═╝
</pre>

# tmedia

**Byte-exact Telegram MTProto media, formatted Markdown, and universal web downloader for Android, Windows, and Linux.**

[![CI](https://github.com/jjkh1673-tech/tmedia/actions/workflows/ci.yml/badge.svg)](https://github.com/jjkh1673-tech/tmedia/actions/workflows/ci.yml)
[![Release Installers](https://github.com/jjkh1673-tech/tmedia/actions/workflows/release.yml/badge.svg)](https://github.com/jjkh1673-tech/tmedia/actions/workflows/release.yml)
[![Release](https://img.shields.io/github/v/release/jjkh1673-tech/tmedia?label=release&color=0969da)](https://github.com/jjkh1673-tech/tmedia/releases/latest)
[![Python](https://img.shields.io/badge/python-3.8%2B-3776ab)](https://www.python.org/)
[![License](https://img.shields.io/badge/license-MIT-2da44e)](LICENSE)

[Downloads](#downloads) · [Overview](#overview) · [Installation](#installation) · [Authentication](#authentication--portable-profiles) · [Capabilities](#capabilities) · [CLI Reference](#cli-reference) · [Security](#security-model) · [Building](#building-from-source)

</div>

---

## Downloads

Pre-built installers for all supported targets are published on [GitHub Releases](https://github.com/jjkh1673-tech/tmedia/releases/latest) and indexed in [`assets/`](assets/README.md).

| Platform | Target / Format | Scope | Download |
|---|---|---|---|
| **Android** (64-bit, modern devices) | `arm64-v8a` `.apk` | Native Compose UI + embedded engine | [`tmedia-1.5.0-android-arm64-v8a.apk`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-arm64-v8a.apk) |
| **Android** (32-bit, legacy devices) | `armeabi-v7a` `.apk` | Native Compose UI + embedded engine | [`tmedia-1.5.0-android-armeabi-v7a.apk`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-armeabi-v7a.apk) |
| **Windows** (64-bit) | `x64` `.msi` | Standalone CLI (`tmedia.exe` + `ffmpeg`) | [`tmedia-1.5.0-windows-x64.msi`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-windows-x64.msi) |
| **Linux** (Debian / Ubuntu / BackBox) | `all` `.deb` | System CLI (`/usr/bin/tmedia`) | [`tmedia_1.5.0_all.deb`](assets/tmedia_1.5.0_all.deb) · [Release](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia_1.5.0_all.deb) |
| **Checksums** | `SHA256SUMS.txt` | Artifact verification | [`SHA256SUMS.txt`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/SHA256SUMS.txt) |

Verify any downloaded release artifact against [`SHA256SUMS.txt`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/SHA256SUMS.txt):

```bash
sha256sum -c SHA256SUMS.txt --ignore-missing
```

---

## Overview

Standard HTTP clients such as `curl` and `wget` cannot fetch `t.me` post links because Telegram serves files over the MTProto binary protocol rather than public HTTP endpoints. `tmedia` communicates directly with Telegram via [Telethon](https://github.com/LonamiWebs/Telethon) to stream raw files to disk while preserving original filenames, extensions, embedded metadata, and message timestamps.

For general web links, `tmedia` switches to an independent HTTP / `yt-dlp` / HTML pipeline that requires no Telegram account or credentials.

### Architecture Highlights

- **Exact file fidelity** — Preserves Telegram `DocumentAttributeFilename`, streams raw bytes to `.tmedia-*.part`, commits atomically via `os.replace()`, and restores the post's timestamp to `mtime`/`atime`.
- **Single-account deep resolution** — Resolves public links, private `/c/` channels, forum topics, linked `?comment=` threads, custom dialog folders, active/archived/saved dialogs, Saved Messages forwards, `grouped_id` albums, and unwrapped `WebPage` / `Game` / `PaidMedia` payloads using one authorized session.
- **Parallel MTProto transfer** — Splits large Telegram documents across `--workers` concurrent strided 256 KiB chunk streams via `os.pwrite`, falling back automatically to single-stream download on CDN redirects or restricted environments.
- **Formatted Markdown export** — Reconstructs Telegram UTF-16 styling entities into CommonMark `.md` (`**bold**`, `*italic*`, `~~strike~~`, `||spoiler||`, fenced code blocks with language tags, multi-line blockquotes, hyperlinks) with context-derived filenames.
- **Universal web downloader** — Handles direct HTTP binaries (`HEAD` + `Range GET` + `Content-Disposition`), multi-resolution MP4 / MP3 extraction via `yt-dlp` + `ffmpeg`, and HTML embedded-resource discovery.
- **Portable session profiles** — Moves credentials and sessions between desktop and Android using mode-`0600` `.tar.gz` archives (`--export-profile` / `--import-profile`).

---

## Installation

### Android (Native App, No Termux Required)

Install the APK matching your device CPU (`arm64-v8a` for 64-bit devices, `armeabi-v7a` for 32-bit devices).

- **Embedded runtime**: Chaquopy Python 3.11 + Telethon + `yt-dlp` + `FFmpegKit 6.1` (MP3 encoding and adaptive MP4 muxing).
- **Storage & background transfer**: Writes directly to public `Downloads/tmedia/` via `MediaStore`, monitors long downloads in a foreground notification, and accepts links from the Android Share Sheet.
- **Themes & UI**: Four-tab Jetpack Compose interface (*Download*, *Tasks*, *Telegram*, *Studio*) with five selectable themes (*Obsidian Studio*, *Nordic Paper*, *Emerald Console*, *Cinema Noir*, *Amber Atelier*), built-in `.md` reader, interactive album/caption sheet, and `.tar.gz` profile import/export.

<details>
<summary>Alternative: Termux CLI setup on Android</summary>

```bash
bash assets/setup_termux.sh
termux-setup-storage
tmedia
```

Installs into `$HOME/.tmedia/venv`, adds `$PREFIX/bin/tmedia`, and defaults output to `~/storage/downloads`.

</details>

### Windows (CLI Only)

Run [`tmedia-1.5.0-windows-x64.msi`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-windows-x64.msi) to install the standalone `tmedia.exe` CLI, bundled `ffmpeg.exe` / `ffprobe.exe`, system `PATH` registration, and a Start Menu shortcut under `Program Files\tmedia`.

<details>
<summary>Alternative: PowerShell virtual environment setup</summary>

```powershell
powershell -ExecutionPolicy Bypass -File .\assets\setup_windows.ps1
# Open a new terminal window, then verify:
tmedia --doctor
```

Installs into `%LOCALAPPDATA%\tmedia\{venv,tmedia.py,tmedia.cmd}` and updates the user `PATH`.

</details>

### Linux (CLI Only)

#### Debian / Ubuntu / BackBox (`.deb` package)

```bash
sudo apt install ./assets/tmedia_1.5.0_all.deb
tmedia --doctor
```

Installs `src/tmedia.py` into `/opt/tmedia` with an isolated PEP-668 virtual environment, exposes `/usr/bin/tmedia`, registers a terminal desktop entry, and leaves `~/.config/tmedia` untouched across upgrades and removals.

<details>
<summary>Alternative: Standalone shell installer & in-place upgrader</summary>

Fresh install (keeps a local backup copy before running because the installer removes itself upon completion):

```bash
cp install_tmedia.sh ~/install_tmedia.sh
chmod +x ~/install_tmedia.sh
sudo bash ~/install_tmedia.sh
```

In-place upgrade from `v1.0.x – v1.4.x` (updates `/opt/tmedia/tmedia.py` with automatic rollback and preserves existing login/credentials):

```bash
chmod +x upgrade_tmedia.sh
sudo bash upgrade_tmedia.sh
tmedia --doctor
```

</details>

---

## Authentication & Portable Profiles

Telegram requires third-party MTProto clients to supply an `api_id` and `api_hash` from [my.telegram.org](https://my.telegram.org). Web-only downloads (`--web`, `-l <http_url>`, or `-b <web_urls.txt>`) do not require Telegram credentials.

### Credential & Session Resolution Order

```text
tmedia --doctor
  ├── 1. ~/.config/tmedia/config.json           found -> reuse
  ├── 2. TMEDIA_API_ID / TMEDIA_API_HASH env    found -> reuse
  ├── 3. local .env / compatible Telethon cfg   found -> reuse
  └── 4. none found                             inline 6-line setup prompt

Session check
  ├── ~/.config/tmedia/session.session valid    found -> zero login
  └── scan existing Telethon *.session files    copy (0600) -> zero login
```

### Transferring a Login Between Machines (Desktop ↔ Android)

Export a self-contained profile bundle from an already authenticated installation and import it on a new workstation or inside the Android app's **Telegram** tab:

```bash
# On the authenticated machine:
tmedia --export-profile
# Output: ./tmedia-profile-YYYYMMDD-HHMM.tar.gz (mode 0600; contains config.json + session.session)

# On the target machine:
tmedia --import-profile ~/tmedia-profile-YYYYMMDD-HHMM.tar.gz
tmedia --doctor
```

### Environment Variables & Non-Interactive Provisioning

```bash
export TMEDIA_API_ID=12345678
export TMEDIA_API_HASH=0123456789abcdef0123456789abcdef
export TMEDIA_PHONE=+8801XXXXXXXXX
export TMEDIA_DOWNLOAD_DIR="$HOME/Downloads"
```

Accepted aliases include `TELEGRAM_API_ID`, `TG_API_ID`, `API_ID` (and matching `*_HASH` / `*_PHONE` variables) as well as `.env` files. Credentials can also be persisted directly via CLI flags:

```bash
tmedia --api-id 12345678 --api-hash 0123456789abcdef0123456789abcdef --phone +8801XXXXXXXXX
```

> **Technical boundaries:**
> 1. **Telegram Desktop (`tdata`)** uses an encrypted proprietary database incompatible with Telethon, and official client keys are not reused to avoid Terms of Service violations. Use `--export-profile` / `--import-profile` to migrate sessions across `tmedia` installations.
> 2. **Private channels (`CHANNEL_PRIVATE`)** enforce server-side membership checks. If the authenticated account has neither joined the private channel nor forwarded the message to **Saved Messages**, Telegram's servers refuse access.

---

## Capabilities

### Quick Usage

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
# Interactive menu
tmedia

# Telegram media & albums
tmedia -l https://t.me/c/1234567890/42
tmedia -l https://t.me/durov/123 -o ~/Videos -w 8

# Telegram formatted text (.md by default; context-named file)
tmedia -t -l https://t.me/durov/123
tmedia -t -b ~/links.txt --text-format plain

# Universal web downloader (no Telegram login required)
tmedia --web
tmedia -l https://youtu.be/VIDEO_ID
tmedia -l https://youtu.be/VIDEO_ID --mp4 -q 720
tmedia -l https://youtu.be/VIDEO_ID --mp3
tmedia -l https://example.com/report.pdf

# Resume interrupted / power-loss downloads & view incomplete queue
tmedia --incomplete
tmedia --resume

# Concurrent batch processing & diagnostics
tmedia -b ~/links.txt -j 3
tmedia --doctor
```

### Universal Web Pipeline

Non-Telegram URLs bypass MTProto startup and pass through a three-stage detector:

1. **Direct binaries & documents (`.pdf`, `.zip`, `.apk`, archives, images)**: Probes headers via `HEAD` with `Range: bytes=0-4095` fallback, decodes RFC 5987 `Content-Disposition` filenames, normalizes Dropbox links to `dl=1`, and writes atomically with live transfer speed.
2. **Video & audio platforms (`YouTube`, `Facebook`, `Instagram`, `TikTok`, `Vimeo`, raw `.mp4`, `.m3u8`)**: Inspects formats via `yt-dlp`, presents MP4 resolution options (`2160p`, `1080p`, `720p`, `480p`, `360p`) with estimated file sizes or MP3 extraction (`libmp3lame`), and merges adaptive streams automatically when `ffmpeg` is available.
3. **Webpage media scanner**: Parses `<video>`, `<audio>`, `<source>`, OpenGraph/Twitter stream tags, inline JSON streams, and downloadable document links from arbitrary HTML pages.
4. **Native TeraBox Share Engine (`terabox`, `1024terabox`, `1024tera`, `terafileshare`, `freeterabox`, etc.)**: Resolves TeraBox share links & multi-file folders directly without `yt-dlp`, maps expired/removed shares (`errno=-3`), supports one-time saved `ndus` cookies (`--terabox-cookie`) for full original resumable file downloads, and falls back to HLS video preview streaming (`--terabox-preview`) when no cookie is configured.
5. **Native MEGA.nz / MEGA.co.nz Engine**: Resolves modern & legacy MEGA file and folder shares (`mega.nz/file/...#KEY`, `/#!...`, `/folder/...#KEY`), decrypts folder node trees (AES-128-ECB), file/folder attributes (AES-128-CBC), and file payloads (C-accelerated AES-128-CTR via `pycryptodomex`/`pycryptodome` with automatic `pyaes` fallback) over HTTPS (`ssl: 2`) with 16-byte block-aligned HTTP `Range` resume and HTTP `509` quota recovery.
6. **Crash-safe Incomplete Downloads & Byte-Level Resume**: Persists partial downloads (`~/.config/tmedia/incomplete.json` + intact `.part`/staging files) across network drops, Ctrl+C, app restarts, and abrupt power loss—with exact timestamp (`YYYY-MM-DD HH:MM:SS`), downloaded vs. remaining bytes, HTTP `Range` / AES-128-CTR seek / `yt-dlp --continue` / MTProto chunk resume, automatic presentation in `tmedia --web` / Main Menu / Android UI, and automatic removal upon completion.

### Supported Telegram Link Formats

| Pattern | Target |
|---|---|
| `https://t.me/<username>/<id>` | Public channel / group post |
| `https://t.me/s/<username>/<id>` | Public web-preview link |
| `https://t.me/c/<channel_id>/<id>` | Private channel / supergroup post |
| `https://t.me/c/<channel_id>/<topic>/<id>` | Forum topic message |
| `https://t.me/<chat>/<id>?comment=<reply_id>` | Comment inside linked discussion group |
| `https://t.me/<chat>/<id>?single` | Single item inside a grouped album |
| `tg://resolve?domain=<user>&post=<id>` | Desktop / mobile deep link (public) |
| `tg://privatepost?channel=<id>&post=<id>` | Desktop / mobile deep link (private) |

*Unsupported link classes:* invite links (`t.me/+…`, `joinchat`) and Telegram Stories (`t.me/<user>/s/…`).

---

## CLI Reference

| Flag | Default | Description |
|---|---|---|
| `-l, --link URL` | — | Fetch a single Telegram or web URL non-interactively |
| `-b, --batch FILE` | — | Process a newline-delimited link file (`#` comments and duplicates ignored) |
| `-o, --output DIR` | `$TMEDIA_DOWNLOAD_DIR` or `~/Downloads` | Target output directory |
| `-j, --jobs N` | `1` | Concurrent links in batch mode (`1` = sequential) |
| `-w, --workers N` | `4` | Concurrent 256 KiB chunk streams per large Telegram document |
| `-t, --text` | off | Export Telegram post text only as formatted `.md` |
| `--text-format FMT` | `md` | Text export format: `md`, `txt`, or `plain` |
| `--web` | off | Launch standalone web downloader prompt without Telegram init |
| `--incomplete` | off | View interrupted downloads (timestamps + bytes left) and resume/clean menu |
| `--resume` | off | Automatically resume all persisted incomplete downloads from exact offset |
| `--mp4` / `--mp3` | prompt | Non-interactive web format selection |
| `-q, --quality Q` | prompt / best | Target MP4 height (`2160`, `1080`, `720`, `480`, `360`, `best`) |
| `--terabox-cookie CK` | saved / prompt | Save & use TeraBox `ndus` cookie for full original downloads |
| `--terabox-preview` | off | Download TeraBox 30s HLS video preview when no cookie is set |
| `--no-parallel` | off | Force single-stream Telethon `download_media` |
| `--overwrite` / `--skip-existing` | prompt | File collision strategy (never auto-renames) |
| `--api-id`, `--api-hash`, `--phone` | — | Provision Telegram credentials non-interactively |
| `--export-profile [FILE]` | `./tmedia-profile-<ts>.tar.gz` | Package `config.json` + `session.session` for transfer |
| `--import-profile FILE` | — | Restore an exported profile archive |
| `--doctor` | — | Print environment, credentials, session, `yt-dlp`, and `ffmpeg` diagnostics |
| `--logout` | — | Remove local credentials and session files |
| `--no-banner` | off | Suppress ASCII banner output |
| `-V, --version` | — | Print version string |

---

## Security Model

- **Filesystem permissions**: `~/.config/tmedia/` is created with mode `0700`; `config.json`, `session.session*`, and exported `.tar.gz` bundles are written with mode `0600`.
- **Credential hygiene**: Session files hold live MTProto authorization keys and must remain private. `.gitignore` and CI secret checks block accidental commits of `*.session`, `config.json`, `.env`, `*.tar.gz`, and keystore files.
- **Archive safety**: `--import-profile` and Android profile import strictly reject absolute paths, `..` traversal segments, and any member outside `config.json` and `session.session`.
- **Session revocation**: Run `tmedia --logout` locally and terminate active sessions anytime in Telegram under *Settings → Privacy and Security → Active Sessions*.

---

## Building from Source

<details>
<summary>Repository layout</summary>

```text
tmedia/
├── src/tmedia.py                     Canonical Python CLI engine
├── install_tmedia.sh                 Linux installer (embeds src/tmedia.py)
├── upgrade_tmedia.sh                 In-place Linux upgrader (embeds src/tmedia.py)
├── android/                          Kotlin + Jetpack Compose + Chaquopy Android app
│   └── app/src/main/
│       ├── python/tmedia_android.py  Embedded Python 3.11 MTProto & web backend
│       └── java/com/tmedia/app/      Compose UI, 5 themes, FFmpegKit, MediaStore, ForegroundService
├── packaging/
│   ├── linux/                        .deb package builder (build_deb.sh) & desktop SVG
│   └── windows/                      PyInstaller + WiX v5 .msi builder (build_msi.ps1, tmedia.wxs)
├── assets/                           Direct installer hub, .deb package, Termux/PowerShell scripts
├── tests/
│   ├── test_v15.py                   Offline unit suite (MTProto mocks, formatting, web probe/yt-dlp)
│   └── test_engine.py                Parallel chunk byte-integrity, batch, and menu tests
└── .github/workflows/
    ├── ci.yml                        Syntax, heredoc-sync, secret guard, and offline test suite
    └── release.yml                   Multi-runner release pipeline (.apk, .msi, .deb)
```

</details>

### Build Commands

```bash
# Run offline CLI & engine test suites
python3 -m pip install "Telethon>=1.36,<2" "rich>=13,<15" "yt-dlp"
python3 tests/test_v15.py
python3 tests/test_engine.py

# Build Linux .deb (CLI)
bash packaging/linux/build_deb.sh dist

# Build Android split release APKs (requires JDK 17, Android SDK 35, Python 3.11)
gradle -p android assembleArm32Release assembleArm64Release
```

```powershell
# Build Windows x64 .msi (requires Python 3.11 and WiX Toolset v5)
.\packaging\windows\build_msi.ps1 -OutDir dist
```

---

## Troubleshooting

| Symptom | Resolution |
|---|---|
| `tmedia: command not found` | Verify `/usr/local/bin` or `/usr/bin` is in `$PATH`; on Windows, open a new terminal after installing the `.msi`. |
| `API credentials: NOT FOUND` | Run `tmedia --import-profile <file>`, export `TMEDIA_API_ID` / `TMEDIA_API_HASH`, or follow the inline prompt on first run. |
| `not a member of private channel` | Ensure the authenticated Telegram account has joined the channel, or forward the target post to **Saved Messages**. |
| `session is no longer valid` | Run `tmedia --logout`, then re-authenticate or import a fresh profile archive. |
| Missing `MP3` conversion or `1080p+` merge | Install `ffmpeg` (included automatically in the Android APK, Windows `.msi`, and `install_tmedia.sh`). |
| Slow transfers on large files | Install `cryptg` (CLI) and increase workers (`-w 8`); keep batch concurrency moderate (`-j 2` or `-j 3`) to avoid Telegram `FloodWait`. |

### Uninstall

```bash
tmedia --logout
# Linux (.deb)
sudo apt remove tmedia
# Linux (script install)
sudo rm -rf /opt/tmedia /usr/local/bin/tmedia
```

On Windows, remove **tmedia** from *Settings → Apps → Installed apps* (or run `msiexec /x <product_msi>`).

---

## Contributing & License

Contributions, bug reports, and platform improvements are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) and [CHANGELOG.md](CHANGELOG.md).

Licensed under the [MIT License](LICENSE). `tmedia` is an independent project and is not affiliated with Telegram.
