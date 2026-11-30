# Changelog

All notable changes to tmedia are documented here. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[SemVer](https://semver.org/).

## [1.5.0] — 2026-11-19

### Added — Universal Website, Video/Audio & Direct File Downloader
- **Main Menu `[4] Download from Any Website / URL (Video, Audio, PDF, File)`**
  and standalone **`--web`** mode (plus automatic routing whenever `-l` or `-b`
  contains non-Telegram `http(s)://` URLs — **zero Telegram login needed**).
- **Direct HTTP/HTTPS file downloader (`probe_http_url` + `download_http_file`)**:
  uses `HEAD` + `Range GET` fallback + cookie jar + `Content-Disposition` parsing
  to download `.pdf`, `.zip`, documents, images, and raw binaries atomically with
  a Rich progress bar (including Dropbox `?dl=1` normalization).
- **Interactive video/audio inspector (`summarize_ytdlp_formats` +
  `_choose_video_format_and_quality`)**: powered by `yt-dlp` (with graceful
  fallback for raw `.mp4` streams via `ffprobe`/`ffmpeg`), detects video vs
  audio, lets the user choose **`[1] MP4`** vs **`[2] MP3`**, lists all
  supported MP4 qualities (`2160p 4K`, `1080p FullHD`, `720p HD`, `480p`, `360p`,
  etc.) with estimated sizes, and supports `--mp4`, `--mp3`, and `-q / --quality`
  for non-interactive automation.
- **Arbitrary webpage media/file scanner (`extract_html_media_candidates` +
  `fetch_html_candidates`)**: parses `<video>`, `<audio>`, `<source>`,
  `og:video` / `twitter:player:stream`, `.m3u8` / `.mpd`, inline JSON URLs, and
  `.pdf` / `.zip` links on general websites (including downloader/embed pages).
- **Native MEGA.nz / MEGA.co.nz Decryption Engine (`CLI` + `Android`)**:
  resolves modern and legacy `mega.nz` / `mega.co.nz` file & folder URLs
  (`/file/<ID>#<KEY>`, `/#!ID!KEY`, `/folder/<ID>#<KEY>`, `/#F!...`), decrypts
  node keys (`AES-128-ECB`), filenames (`AES-128-CBC`), and streams (`AES-128-CTR`
  at 480+ MB/s via `pycryptodomex`/`pycryptodome` with automatic `pyaes` fallback)
  over HTTPS (`ssl: 2`), and supports crash-safe 16-byte block-aligned HTTP
  `Range` resume plus crisp HTTP `509` transfer-quota recovery.
- **Native TeraBox & Mirror Share Engine (`CLI` + `Android`)**: resolves
  `terafileshare.com`, `1024terabox.com`, `1024tera.com`, `terabox.app`,
  `terabox.com`, `freeterabox.com`, and 10+ mirror domains natively via
  `jsToken` + `/api/shorturlinfo` + `/share/list` (recursing multi-file folders),
  cleanly reports expired/removed shares (`errno=-3`), supports one-time saved
  `ndus` cookies (`--terabox-cookie` / Android UI) for full HTTP `Range`-resumable
  downloads, and offers a zero-login HLS video preview fallback (`--terabox-preview`).
- **Crash-safe Incomplete Downloads & Byte-Level Resume (`CLI` + `Android`)**:
  persists interrupted downloads in `incomplete.json` (mode `0600`) with exact
  local date/time (`YYYY-MM-DD HH:MM:SS`), downloaded vs. remaining byte counts,
  interruption reason, and intact `.part`/staging files across network drops,
  `Ctrl+C`, and sudden PC/device shutdowns. Automatically displays the
  **Incomplete Downloads** section in `tmedia --web`, Main Menu, and the
  Android app, supports HTTP `Range` (`206`), `yt-dlp` `continuedl`, and
  MTProto chunk/offset resume (`--incomplete`, `--resume`, interactive **View List & Select One by One**,
  **Continue Download All**, **Remove Completely**, and Android item selection /
  `Continue All` / `Remove All`), and automatically clears each item from the list
  on completion.
- Updated `install_tmedia.sh`, `upgrade_tmedia.sh`, `assets/setup_termux.sh`,
  `assets/setup_windows.ps1`, CI, and `--doctor` to include `yt-dlp` and
  report/install optional `ffmpeg`.

### Added — Direct Zero-Command Native Installers (`APK`, `.msi`, `.deb`)
- **Android Native App (`android/`)**: dual-ABI release APKs for **64-bit
  (`arm64-v8a`)** and **32-bit (`armeabi-v7a`)** with a Jetpack Compose Studio
  UI, 5 selectable themes (*Obsidian Studio*, *Nordic Paper*, *Emerald Console*,
  *Cinema Noir*, *Amber Atelier*), embedded Chaquopy Python 3.11 + Telethon
  MTProto + `yt-dlp` + FFmpegKit MP3/MP4 muxing, MediaStore `Downloads/tmedia/`
  saving, Share-Sheet URL interception, and `.tar.gz` zero-login profile transfer.
- **Windows CLI MSI (`packaging/windows/`)**: WiX v5 per-machine `.msi`
  installer bundling standalone PyInstaller `tmedia.exe` CLI + `ffmpeg`, system
  `PATH` entry, and Start Menu CLI shortcut (CLI only).
- **Linux DEB (`packaging/linux/`)**: `tmedia_1.5.0_all.deb` CLI package
  (also provided at `assets/tmedia_1.5.0_all.deb`) and GitHub Actions
  `.github/workflows/release.yml` automated multi-platform Release builds.

## [1.4.1] — 2026-11-19

### Changed
- Text-only downloads (`-t / --text` and Main Menu `[3]`) now save as **`.md`
  (Markdown) by default** (`--text-format` defaults to `md`, with `txt` and
  `plain` still available optionally).
- Uses standard CommonMark `*italic*` (instead of `__italic__`, which renders as
  bold in CommonMark/GitHub/Obsidian) so `.md` files render identically to the
  Telegram post.

## [1.4.0] — 2026-11-19

### Added — text-only download with exact formatting & context naming
- **Main Menu `[3] Download Text Only (Preserve Exact Formatting)`** — accepts
  either a post URL or a `.txt` batch file path.
- **`-t` / `--text`** and **`--text-format {txt,md,plain}`** CLI options:
  save **only** a post's text (works for text-only posts, captioned media
  posts, and `grouped_id` album captions via `resolve_album_text()`).
- **Exact formatting reconstruction (`format_telegram_text`)**: preserves
  exact newlines, blank paragraphs, indentation, and UTF-16-accurate Telegram
  entities (`**bold**`, `__italic__`, `~~strike~~`, `||spoiler||`, `` `code` ``,
  fenced ```` ```lang ```` code blocks, `> blockquote`, and `[text](url)`
  hyperlinks), trimming trailing-space entity edges cleanly.
- **Context-aware automatic naming (`suggest_text_filename`)**: identifies the
  topic/heading of the text (skipping decorative dividers, `@channel` promo
  headers, and `#hashtags`, supporting Unicode/Bengali titles as well as
  code-language + symbol detection) to name the file cleanly instead of generic
  `text_123.txt`.
- **Interactive text fallback**: when choosing media mode `[1]` on a text-only
  post, tmedia offers to save the formatted text right away instead of failing.

## [1.3.0] — 2026-11-19

### Added — deep single-account link & media detection
- Single-account multi-stage link resolver (`resolve_private_chat` +
  `resolve_message`): resolves posts using your **one** logged-in Telegram
  session across local entity cache (`-100...`, `PeerChannel`, `PeerChat`),
  `channels.GetChannels([InputChannel(id, 0)])`, `messages.GetChats`,
  custom dialog folders (`messages.GetDialogFilters`), active + archived
  (`folder=1`) dialogs, saved/monoforum dialogs (`messages.GetSavedDialogs`),
  and left-channel diagnostics (`channels.GetLeftChannels`).
- **Saved Messages forward recovery** (`recover_saved_forward`): if a private
  `/c/` post cannot be fetched directly, checks Saved Messages (`'me'`) for a
  forwarded copy matching `(channel_id, message_id)` (`fwd_from.from_id` or
  `saved_from_peer`) and downloads the exact media cleanly.
- Expanded link parsing: `https://t.me/s/<user>/<id>` (public web-preview post
  URLs), `tg://resolve?domain=...&post=...`, and
  `tg://privatepost?channel=...&post=...` (while keeping story links
  `t.me/<user>/s/<id>` rejected).
- Linked discussion supergroup `?comment=<id>` resolution via
  `GetDiscussionMessageRequest` + album caption-anchor neighbour fallback
  (`grouped_id` when the linked message has `file is None`).
- Expanded media inspection (`MessageMediaWebPage` photos/documents,
  `MessageMediaGame`, unlocked `MessageMediaPaidMedia`, and clear
  non-downloadable/protected-content diagnostics including
  `ChatForwardsRestrictedError`).

### Changed
- Streamlined back to a clean **single-account** CLI (`~/.config/tmedia/session.session`)
  with zero multi-account prompts or flags (`--login-account`,
  `--add-account`, `--list-accounts`, `--account`, `--single-account` removed).
- `tests/test_v13.py` verifies all single-account deep resolution paths, media
  extraction, zero-login recovery, and profile archive safety offline.

## [1.2.1] — 2026-11-19

### Added
- `tmedia --login-account [NAME]` — log in a second/third Telegram account using
  the **exact same saved API pair** (`config.json`), without touching `main` or
  registering another API app on `my.telegram.org`.
- Multi-account `--export-profile` / `--import-profile`: bundles `config.json`,
  `session.session`, `active_account` and `accounts/*.session` (still `0600` and
  strictly whitelist-checked against path traversal).

### Fixed
- `resolve_message()` no longer lets an earlier cold-cache `ValueError` hide the
  definitive `AccountAccessError` ("not a member of private channel ...").
- `resolve_private_chat()` now passes `types.InputChannel(id, 0)` to
  `channels.GetChannels` (actually reaches Telegram instead of failing on local
  cache), checks archived dialogs (`folder=1`), and checks `messages.GetChats`.
- `humanize_error()` converts any raw Telethon `Could not find the input entity`
  `ValueError` into one calm sentence (never prints docs URLs).
- Session panel no longer prints `(single-account mode)` when only 1 account is
  registered unless `--single-account` was explicitly set.

## [1.2.0] — 2026-11-19

### Added — universal access / multi-account
- ONE `api_id`/`api_hash` pair now drives **every authorised session** found on
  the machine. Sessions are registered (dedup by content hash) in
  `~/.config/tmedia/accounts/` with mode `0600`; originals are never modified.
- `--account NAME`, `--session PATH`, `TMEDIA_ACCOUNT`, `TMEDIA_SESSION` — pin
  the account that can see the post. Pinning is persisted in `active_account`.
- `--add-account NAME [--session PATH]` and `--list-accounts` — register/inspect
  logins offline with **zero new login code**.
- `AccountPool` automatic fallback: when Telegram reports the primary account
  cannot see a private/restricted post, the next account is connected lazily and
  retried (up to 8). `--single-account` / `TMEDIA_SINGLE_ACCOUNT` disables it.
- `is_access_error()` distinguishes "this account cannot see it" from a real
  download failure; batch mode still continues after per-link failures.
- Fresh-session private resolution now tries `types.PeerChannel(...)`,
  `channels.GetChannels` and dialog-cache warming before giving up.
- `?comment=<id>` / `?reply=<id>` discussion replies, `?thread=<id>` and forum
  topic ids are parsed and resolved best effort.
- `tests/test_v12.py` and `tests/test_engine.py`: offline suites for accounts,
  fallback, private resolution, exact bytes, mtime, batch, menu and link files;
  both run in CI.

### Changed
- `--doctor` reports usable accounts and the pinned account.
- Session panel shows the active account label and fallback count.
- `open_client()` accepts a session path and never prompts for a login code on
  a fallback account; `interactive_login()` shows the actual session path.
- `harden_session_permissions()` also covers `accounts/` and `active_account`.
- Installer / upgrader embed the v1.2.0 source; upgrader accepts v1.0.x and
  v1.1.x installs and still preserves `~/.config/tmedia`.

### Notes
- Telegram's server-side rules are unchanged: a private channel post is visible
  only to member accounts, and protected (`noforwards`) content stays
  restricted. tmedia now uses the account that has legitimate access instead of
  failing with the wrong one.

## [1.1.0] — 2026-11-18

### Added — zero-login credential & session recovery
- `discover_credentials()` — recovers `api_id` / `api_hash` / `phone` from
  `~/.config/tmedia/config.json`, environment variables (`TMEDIA_*`,
  `TELEGRAM_*`, `TG_*`, `API_*`) and local `.env` / JSON configs of other
  Telegram tools. No prompt when anything is found; own config outranks env so
  an unrelated `API_ID` cannot break the tool.
- `auto_import_session()` — validates a Telethon `SQLiteSession` (real
  `auth_key`) and reuses tmedia's own session or copies an existing authorised
  `*.session` found on the machine (bounded, read-only scan; mode `0600`).
  **No login code required** in either case.
- `tmedia --export-profile [FILE]` / `tmedia --import-profile FILE` — move a
  complete login between PCs with zero new registration. Archives are `0600`,
  import whitelists member names and rejects path traversal.
- `tmedia --doctor` — offline report of credentials source, session validity,
  detected Telegram Desktop, download dir, Python/platform.
- Compact 7-line `>` first-run guide, shown **only** when nothing is
  recoverable. If Telegram Desktop is installed it explains why `tdata` cannot
  be imported and points to the profile route.
- `--api-id`, `--api-hash`, `--phone` for non-interactive credential setup.
- `TMEDIA_CONFIG_DIR` and `TMEDIA_DOWNLOAD_DIR` path overrides (Termux / Windows
  / portable profiles).
- `upgrade_tmedia.sh` — idempotent, rollback-safe in-place upgrade that **never
  touches** `~/.config/tmedia`.
- Platform assets: `assets/setup_windows.ps1`, `assets/setup_termux.sh`.
- `scripts/publish_github.sh` and `.github/workflows/ci.yml`.

### Changed
- `interactive_login()` asks for the phone number only when a login code is
  actually needed (env-provided credentials may omit it).
- Overall batch progress row now renders `3/3 links` instead of a bogus
  `3/3 bytes` / transfer speed; per-file rows keep byte size, speed and ETA.
- `--version` reports `1.1.0`; README rewritten for a public repository.

### Notes
- Telegram Desktop's encrypted `tdata` is intentionally **not** imported, and
  the official Telegram Desktop app credentials are **not** bundled: doing so
  would violate Telegram's ToS. Only credentials/sessions the user owns are
  recovered.

## [1.0.0] — 2026-11-18

### Added
- Telethon/MTProto engine with async strided parallel chunk downloads and an
  automatic byte-verified `download_media()` fallback.
- Exact original filename / extension / raw bytes, message-date `mtime`,
  atomic `.part` → `os.replace()` writes, no silent `(1)` renaming.
- Public and private (`t.me/c/…`) links with dialog-cache entity recovery.
- First-run API ID / HASH / phone login, session persisted at
  `~/.config/tmedia/session.session` (dir `0700`, files `0600`).
- Rich ASCII banner, status panels, interactive `[1]/[2]` menu, progress bars
  with size / speed / ETA, per-file + overall batch progress and summary.
- `zenity` GUI file picker with a guaranteed headless terminal fallback.
- Human-readable errors everywhere, no raw tracebacks, batch continues past
  failures.
- `install_tmedia.sh` — single-file, idempotent, PEP-668-safe, self-deleting
  system-wide installer.
