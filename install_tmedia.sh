#!/usr/bin/env bash
# =============================================================================
#  install_tmedia.sh -- single-file, idempotent, self-cleaning installer
#  Target : BackBox Linux / Ubuntu / Debian
#  Result : /opt/tmedia/tmedia.py + /opt/tmedia/venv + /usr/local/bin/tmedia
#  Note   : On SUCCESS this script deletes itself and every temp/cache file it
#           created. On failure it keeps itself so the user can simply retry.
# =============================================================================
set -Eeuo pipefail

readonly TM_VERSION="1.5.0"
readonly TM_PREFIX="/opt/tmedia"
readonly TM_VENV="$TM_PREFIX/venv"
readonly TM_PY="$TM_PREFIX/tmedia.py"
readonly TM_BIN="/usr/local/bin/tmedia"

# Absolute path of THIS file (without following the final symlink), captured
# before anything else so the EXIT trap can delete it after a clean install.
readonly TM_SELF="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && printf '%s/%s' "$PWD" "$(basename -- "${BASH_SOURCE[0]}")")"

# ---------------------------------------------------------------------------
# 1. Privilege escalation (sudo / root)
# ---------------------------------------------------------------------------
if (( EUID != 0 )); then
    if ! command -v sudo >/dev/null 2>&1; then
        printf '[!] Root privileges required. Run: sudo bash %s\n' "$TM_SELF" >&2
        exit 1
    fi
    printf '[*] Root privileges required - re-running with sudo...\n'
    # Re-exec through bash so the script does not need its own +x bit.
    # sudo sets SUDO_USER to the real (non-root) account for us.
    exec sudo bash "$TM_SELF" "$@"
fi

# ---------------------------------------------------------------------------
# 2. Detect the REAL non-root user (never let ~ point at /root by accident)
# ---------------------------------------------------------------------------
REAL_USER="${SUDO_USER:-}"
if [[ -z "$REAL_USER" || "$REAL_USER" == "root" ]]; then
    REAL_USER="$(logname 2>/dev/null || true)"
fi
if [[ -z "$REAL_USER" || "$REAL_USER" == "root" ]]; then
    REAL_USER="${USER:-root}"
fi
if ! id -u "$REAL_USER" >/dev/null 2>&1; then
    REAL_USER="root"
fi
if [[ "$REAL_USER" == "root" ]]; then
    printf '[!] Warning: no non-root user detected; ~/Downloads will map to /root.\n' >&2
    printf '    Prefer: sudo bash install_tmedia.sh   (run from your normal account)\n' >&2
fi
readonly REAL_USER
REAL_UID="$(id -u "$REAL_USER")"
REAL_GID="$(id -g "$REAL_USER")"
REAL_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6)"
[[ -n "$REAL_HOME" ]] || REAL_HOME="${HOME:-/root}"
readonly REAL_UID REAL_GID REAL_HOME

# ---------------------------------------------------------------------------
# 3. Mandatory cleanup (EXIT trap): temp build files, pip cache, and itself
# ---------------------------------------------------------------------------
INSTALL_OK=0
BUILD_DIR="$(mktemp -d /tmp/tmedia-build.XXXXXXXX)"
readonly BUILD_DIR

cleanup() {
    local rc=$?
    set +e
    trap - EXIT INT TERM HUP
    # Everything transient is confined to BUILD_DIR: apt/venv/pip logs and
    # PIP_CACHE_DIR (pointed at $BUILD_DIR/pip-cache below).
    rm -rf -- "$BUILD_DIR"
    if (( INSTALL_OK == 1 && rc == 0 )); then
        [[ -f "$TM_SELF" ]] && rm -f -- "$TM_SELF"
    fi
    return "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

step() { printf '\n[+] %s\n' "$1"; }
fail() { printf '\n[!] %s\n' "$1" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 4. System dependency resolution (silent, only installs what is missing)
# ---------------------------------------------------------------------------
tm_pkg_installed() {
    local pkg="$1"
    if command -v dpkg-query >/dev/null 2>&1; then
        dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -qx 'install ok installed'
    else
        case "$pkg" in
            python3)      command -v python3 >/dev/null 2>&1 ;;
            python3-pip)  python3 -m pip --version >/dev/null 2>&1 ;;
            python3-venv) python3 -m venv --help >/dev/null 2>&1 ;;
            zenity)       command -v zenity >/dev/null 2>&1 ;;
            ffmpeg)       command -v ffmpeg >/dev/null 2>&1 ;;
            *)            false ;;
        esac
    fi
}

step "Checking system dependencies..."
command -v python3 >/dev/null 2>&1 || fail "python3 was not found after installation."
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' \
    || fail "Python 3.8 or newer is required."

MISSING=()
for pkg in python3 python3-venv python3-pip zenity; do
    if ! tm_pkg_installed "$pkg"; then
        MISSING+=("$pkg")
    fi
done

if (( ${#MISSING[@]} > 0 )); then
    step "Installing dependencies: ${MISSING[*]} ..."
    command -v apt-get >/dev/null 2>&1 || fail "apt-get is required (Debian/Ubuntu based distro)."
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get update -qq >>"$BUILD_DIR/apt.log" 2>&1; then
        tail -n 25 "$BUILD_DIR/apt.log" >&2 || true
        fail "apt-get update failed (see messages above)."
    fi
    if ! apt-get install -y -qq --no-install-recommends "${MISSING[@]}" >>"$BUILD_DIR/apt.log" 2>&1; then
        tail -n 25 "$BUILD_DIR/apt.log" >&2 || true
        fail "Could not install: ${MISSING[*]}"
    fi
else
    printf '    all present, nothing to install\n'
fi

# ---------------------------------------------------------------------------
# 5. Isolated virtual environment (PEP 668 compliant, idempotent)
# ---------------------------------------------------------------------------
step "Configuring virtual environment at $TM_VENV ..."
mkdir -p "$TM_PREFIX"
if [[ -x "$TM_VENV/bin/python" ]] && "$TM_VENV/bin/python" -c 'import sys; sys.exit(0)' >/dev/null 2>&1; then
    printf '    existing venv reused\n'
else
    rm -rf -- "$TM_VENV"
    if ! python3 -m venv "$TM_VENV" >>"$BUILD_DIR/venv.log" 2>&1; then
        tail -n 25 "$BUILD_DIR/venv.log" >&2 || true
        fail "python3 -m venv failed. Is python3-venv installed?"
    fi
fi

# All pip state is redirected into BUILD_DIR so cleanup leaves zero leftovers.
PIP_ENV=( "TMPDIR=$BUILD_DIR" "PIP_CACHE_DIR=$BUILD_DIR/pip-cache"
          "PIP_DISABLE_PIP_VERSION_CHECK=1" "PYTHONDONTWRITEBYTECODE=1"
          "PIP_ROOT_USER_ACTION=ignore" )
PIP_CMD=( "$TM_VENV/bin/python" -m pip install --quiet --no-input
          --disable-pip-version-check --retries 2 --timeout 30 )

if ! env "${PIP_ENV[@]}" "${PIP_CMD[@]}" \
        "Telethon>=1.36,<2" "rich>=13,<15" "yt-dlp" >>"$BUILD_DIR/pip.log" 2>&1; then
    tail -n 30 "$BUILD_DIR/pip.log" >&2 || true
    fail "Could not install Python libraries (Telethon, rich, yt-dlp). Check your network."
fi

# ffmpeg enables MP3 audio extraction and merging 1080p+ adaptive MP4 streams.
if ! command -v ffmpeg >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    step "Installing optional ffmpeg (for MP3 audio & HD video merge) ..."
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >>"$BUILD_DIR/apt.log" 2>&1 || true
    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends ffmpeg >>"$BUILD_DIR/apt.log" 2>&1; then
        printf '    [i] ffmpeg unavailable via apt - continuing (install ffmpeg later for MP3/HD merge)\n'
    fi
fi

# cryptg + pycryptodomex provide C-speed MTProto & MEGA.nz AES-128-CTR decryption.
# Each is attempted in its own transaction: a missing wheel must not abort install.
if ! env "${PIP_ENV[@]}" "${PIP_CMD[@]}" "cryptg>=0.4" >>"$BUILD_DIR/pip.log" 2>&1; then
    printf '    [i] cryptg wheel unavailable (optional accelerator) - continuing\n'
fi
if ! env "${PIP_ENV[@]}" "${PIP_CMD[@]}" "pycryptodomex>=3.20" >>"$BUILD_DIR/pip.log" 2>&1; then
    printf '    [i] pycryptodomex unavailable (pyaes fallback will handle MEGA decryption)\n'
fi

# ---------------------------------------------------------------------------
# 6. Embed the COMPLETE tmedia Python source
# ---------------------------------------------------------------------------
step "Installing tmedia source into $TM_PY ..."
cat > "$TM_PY" <<'__TMEDIA_PY_SOURCE_9F3C21__'
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
tmedia -- a system-wide Telegram media downloader for Linux (BackBox / Ubuntu).
==============================================================================

Design goals
------------
* Download Telegram media through the real MTProto API (Telethon), because
  ``curl``/``wget`` cannot read ``t.me`` message links.
* Keep the **exact original bytes, filename and extension**. Nothing is
  re-encoded, renamed or resized. EXIF / ID3 / container metadata therefore
  survives untouched; the file's mtime is set to the Telegram message date.
* Public links (``https://t.me/channel/123``) and private/restricted links
  (``https://t.me/c/123456789/123``) are both supported.
* One-time interactive login; the session is reused on every later run.
* Zero-login recovery (v1.1): API credentials are auto-discovered from the
  local config, environment variables or other Telegram tool configs, and an
  existing authorised Telethon session anywhere on the machine is reused.
  `--export-profile` / `--import-profile` move a login between PCs with no
  new code. Only if nothing is recoverable is a compact `>` guide shown.
* Universal Web Downloader (v1.5): Main Menu `[4]` and any `http(s)://` URL
  download PDFs/files directly, detect video streams (YouTube, FB, IG, TikTok,
  MP4, HLS, general webpages), ask MP4 vs MP3, list supported MP4 qualities, and
  discover embedded media on arbitrary websites.
* Text-only Markdown + exact formatting (v1.4.1): `-t / --text` (and Main Menu `[3]`)
  saves text posts as formatted `.md` files with exact layout & formatting
  preserved, automatically named from the text's detected topic/context.
* Deep single-account detection (v1.3): your ONE logged-in session resolves
  public posts, t.me/s/ previews, tg:// deep links, private /c/ channels
  (across cache, folders, active + archived dialogs, and forwarded copies in
  Saved Messages), linked ?comment= discussions, album anchors and web media.
* Async I/O plus an optional multi-connection (strided chunk) downloader for
  large documents, with an automatic, transparent fallback to Telethon's
  battle-tested ``download_media`` if the fast path cannot be used.
* Human-readable errors only. No raw tracebacks ever reach the user.

The file is intentionally a single, self-contained module so it can be
embedded verbatim in ``install_tmedia.sh`` and dropped into
``/opt/tmedia/tmedia.py``. It is organised in clearly separated sections:

    1. Imports, constants and small helpers
    2. Errors and friendly error mapping
    3. Telegram link parsing / validation
    4. Credentials, session and login
    5. Message resolution and media inspection
    6. Download engines (parallel + fallback), atomic writes, metadata
    7. Terminal UI (banner, panels, progress reporter, file picker)
    8. Workflows (single link, batch file, interactive menu)
    9. CLI entry point
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import hashlib
import http.cookiejar
import json
from html.parser import HTMLParser
import math
import mimetypes
import os
import platform
import posixpath
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tarfile
import threading
import time
import unicodedata
import uuid
from dataclasses import dataclass, replace as dataclass_replace
from datetime import datetime
from pathlib import Path
from typing import Optional, Sequence, Union
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, unquote, urlencode, urljoin, urlparse, urlunparse
from urllib.request import HTTPCookieProcessor, Request, build_opener

__version__ = "1.5.0"
APP_NAME = "tmedia"

# ---------------------------------------------------------------------------
# 1. Imports, constants and small helpers
# ---------------------------------------------------------------------------

try:
    from telethon import TelegramClient, functions, helpers
    import telethon.errors as tg_errors
    from telethon.tl import types

    from rich.console import Console
    from rich.markup import escape
    from rich.panel import Panel
    from rich.prompt import Confirm, Prompt
    from rich.progress import (
        BarColumn,
        DownloadColumn,
        Progress,
        ProgressColumn,
        SpinnerColumn,
        TaskProgressColumn,
        TextColumn,
        TimeRemainingColumn,
        TransferSpeedColumn,
    )
    from rich.table import Table
    from rich.text import Text
except ImportError as _exc:  # A broken venv must not produce a traceback.
    sys.stderr.write(
        "[!] Error: a required Python package is missing ({0}).\n".format(
            getattr(_exc, "name", None) or _exc
        )
        + "    Fix: /opt/tmedia/venv/bin/python -m pip install Telethon rich yt-dlp cryptg\n"
        + "    (or simply re-run install_tmedia.sh)\n"
    )
    raise SystemExit(1)


# Paths can be relocated with env vars (useful on Termux / Windows / portable
# profiles). Defaults are exactly the Linux specification: ~/.config/tmedia
# and ~/Downloads.
CONFIG_DIR = Path(
    os.environ.get("TMEDIA_CONFIG_DIR") or (Path.home() / ".config" / APP_NAME)
).expanduser()
CONFIG_FILE = CONFIG_DIR / "config.json"
SESSION_FILE = CONFIG_DIR / "session.session"
DEFAULT_DOWNLOAD_DIR = Path.home() / "Downloads"

# Credential auto-discovery order. Set the first pair anywhere (shell profile,
# systemd user env, .env) and tmedia never asks again on any machine.
ENV_API_ID_KEYS = ("TMEDIA_API_ID", "TELEGRAM_API_ID", "TG_API_ID", "API_ID")
ENV_API_HASH_KEYS = ("TMEDIA_API_HASH", "TELEGRAM_API_HASH", "TG_API_HASH", "API_HASH")
ENV_PHONE_KEYS = ("TMEDIA_PHONE", "TELEGRAM_PHONE", "TG_PHONE", "PHONE")
PROFILE_MEMBERS = ("config.json", "session.session")

# All spellings accepted in JSON / .env configs (canonical first).
API_ID_ALIASES = ("api_id", "API_ID", "apiId", "app_id") + ENV_API_ID_KEYS + tuple(
    key.lower() for key in ENV_API_ID_KEYS
)
API_HASH_ALIASES = ("api_hash", "API_HASH", "apiHash", "app_hash") + ENV_API_HASH_KEYS + tuple(
    key.lower() for key in ENV_API_HASH_KEYS
)
PHONE_ALIASES = ("phone", "phone_number", "PHONE") + ENV_PHONE_KEYS + tuple(
    key.lower() for key in ENV_PHONE_KEYS
)

TELEGRAM_HOSTS = {
    "t.me",
    "www.t.me",
    "telegram.me",
    "www.telegram.me",
    "telegram.dog",
    "www.telegram.dog",
}

# Telegram's GetFileRequest wants request sizes that are multiples of 4 KiB and
# no larger than 512 KiB. 256 KiB gives a good parallelism/overhead balance.
CHUNK_SIZE = 256 * 1024
DEFAULT_WORKERS = 4
MAX_FILENAME_BYTES = 255  # ext4 / xfs NAME_MAX

console = Console(highlight=False)

BANNER = r"""
████████╗███╗   ███╗███████╗██████╗ ██╗█████╗
╚══██╔══╝████╗ ████║██╔════╝██╔══██╗██║██╔══██╗
   ██║   ██╔████╔██║█████╗  ██║  ██║██║███████║
   ██║   ██║╚██╔╝██║██╔══╝  ██║  ██║██║██╔══██║
   ██║   ██║ ╚═╝ ██║███████╗██████╔╝██║██║  ██║
   ╚═╝   ╚═╝     ╚═╝╚══════╝╚═════╝ ╚═╝╚═╝  ╚═╝
"""


def human_size(num: Optional[Union[int, float]]) -> str:
    """Byte count -> compact human readable string."""
    if num is None or num < 0:
        return "unknown size"
    value = float(num)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024.0 or unit == "TB":
            return "{0:d} B".format(int(value)) if unit == "B" else "{0:.1f} {1}".format(value, unit)
        value /= 1024.0
    return "{0:.1f} TB".format(value)


def shorten(text: str, width: int = 38) -> str:
    """Keep progress-bar labels from eating the whole terminal."""
    if len(text) <= width:
        return text
    head = width // 2 - 2
    return text[:head] + "…" + text[-(width - head - 1) :]


def print_banner() -> None:
    console.print(Text(BANNER.strip("\n"), style="bold cyan"))
    line = Text()
    line.append("   TMEDIA ", style="bold white")
    line.append("v" + __version__, style="cyan")
    line.append("  •  Telegram MTProto media downloader", style="dim")
    console.print(line)
    console.print(Text("   " + "─" * 58, style="dim cyan"))
    console.print()


# ---------------------------------------------------------------------------
# 2. Errors and friendly error mapping
# ---------------------------------------------------------------------------


class TMediaError(Exception):
    """An error whose message is already safe and useful for a human."""


def flood_seconds(exc: BaseException) -> Optional[int]:
    """Extract a FloodWait delay without depending on a specific class import."""
    if type(exc).__name__ != "FloodWaitError":
        return None
    seconds = getattr(exc, "seconds", None)
    return int(seconds) if isinstance(seconds, (int, float)) else None


def humanize_error(exc: BaseException) -> str:
    """
    Translate *any* exception into a single, calm, one-line message.

    Matching is done on the exception class name (plus ``isinstance`` for
    stdlib errors) so this keeps working across Telethon 1.x releases and
    never leaks a Python traceback to the terminal.
    """
    if isinstance(exc, TMediaError):
        return str(exc)

    if isinstance(exc, (KeyboardInterrupt, asyncio.CancelledError)):
        return "Interrupted by user (stopped mid-download)"

    name = type(exc).__name__
    detail = " ".join(str(exc).split())[:180]

    if name == "FloodWaitError":
        secs = flood_seconds(exc)
        return "Telegram rate limit reached. Wait {0} seconds and try again.".format(secs or "a few")

    if name == "ChatForwardsRestrictedError":
        return "This channel has protected content (Telegram blocked saving/forwarding this media)."

    if name in {
        "ChannelPrivateError",
        "ChatForbiddenError",
        "ChatAdminRequiredError",
        "UserNotParticipantError",
        "ChannelPublicGroupNaError",
    }:
        return "Your logged-in account is not a member of this private channel. Join it in Telegram first."

    if name in {"InviteHashInvalidError", "InviteHashExpiredError", "InviteRequestSentError"}:
        return "That is an invite link, not a message link. Paste a link like https://t.me/c/123456/789"

    if name in {"ChannelInvalidError", "PeerIdInvalidError", "InputConstructorInvalidError"}:
        return "This chat could not be found. Check the link (and that your account can see it)."

    if name in {"MediaEmptyError", "FileIdInvalidError", "LocationInvalidError"}:
        return "Telegram returned empty media for this message. It may have been deleted."

    if name in {"FileReferenceExpiredError", "FilerefUpgradeNeededError"}:
        return "The media reference expired. tmedia retries automatically; please run it again."

    if name in {
        "AuthKeyError",
        "AuthKeyUnregisteredError",
        "AuthKeyInvalidError",
        "UnauthorizedError",
        "SessionRevokedError",
        "UserDeactivatedError",
        "UserDeactivatedBanError",
    }:
        return "Your saved session is no longer valid. Run 'tmedia --logout' and log in again."

    if name in {"ApiIdInvalidError", "ApiIdPublishedFloodError", "AccessTokenInvalidError"}:
        return "Invalid API ID / API HASH. Check https://my.telegram.org, then run 'tmedia --logout'."

    if name in {"PhoneNumberInvalidError", "PhoneNumberBannedError"}:
        return "That phone number is not valid for this Telegram account."

    if name in {"PhoneCodeInvalidError", "PhoneCodeEmptyError", "PasswordHashInvalidError"}:
        return "Wrong login code or 2FA password. Please try again."

    if name in {"PhoneCodeExpiredError", "PhoneCodeHashEmptyError"}:
        return "The login code expired. Start tmedia again to request a new one."

    if name == "SessionPasswordNeededError":
        return "Two-step verification is enabled; your 2FA password is required."

    if isinstance(exc, sqlite3.OperationalError):
        return "The session file is locked by another tmedia process. Close it and retry."

    if isinstance(exc, PermissionError):
        return "Permission denied writing to ~/Downloads. Check the folder's ownership."

    if isinstance(exc, FileNotFoundError):
        return "A required file was not found: {0}".format(detail)

    if isinstance(exc, (ConnectionError, OSError, asyncio.TimeoutError, TimeoutError)):
        return "Network problem while talking to Telegram ({0}). Check your connection and retry.".format(
            name
        )

    if isinstance(exc, ValueError):
        if "could not find the input entity" in detail.lower():
            return (
                "Your logged-in account cannot see this private chat (not in your dialogs, or not a member)."
            )
        return "The link / chat could not be resolved ({0}). Check the URL.".format(detail or "invalid value")

    if isinstance(exc, KeyboardInterrupt):
        return "Cancelled."

    return "{0}: {1}".format(name, detail or "unexpected error")


# ---------------------------------------------------------------------------
# 3. Telegram link parsing / validation
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class TelegramLink:
    """A validated, normalised Telegram message link."""

    raw: str
    entity: Union[str, int]  # username for public links, -100… id for private
    message_id: int
    channel_id: Optional[int]  # positive id without the -100 prefix
    kind: str  # "public" | "private"
    topic_id: Optional[int] = None    # forum topic in /c/<chat>/<topic>/<msg>
    comment_id: Optional[int] = None  # ?comment=<id> discussion reply
    thread_id: Optional[int] = None   # ?thread=<id>
    single: bool = False


def parse_link(raw: str) -> TelegramLink:
    """
    Accepts and validates:
        https://t.me/durov/123
        https://t.me/s/durov/123                (web-preview post link)
        t.me/durov/123?single
        https://t.me/c/1234567890/123
        https://t.me/c/1234567890/12/987        (topic link)
        https://telegram.me/durov/123
        https://t.me/durov/123?comment=45       (discussion reply)
        tg://resolve?domain=durov&post=123
        tg://privatepost?channel=1234567890&post=123

    Rejects invite links, stories, profile links and everything else with
    a short explanation instead of an exception traceback.
    """
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        raise TMediaError("Empty URL. Paste a link like https://t.me/channel/123")

    if "://" not in text:
        text = "https://" + text.lstrip("/")

    parsed = urlparse(text)
    scheme = (parsed.scheme or "").lower()
    host = (parsed.hostname or "").lower()
    query = parse_qs(parsed.query or "", keep_blank_values=True)

    def query_int(key: str) -> Optional[int]:
        for value in query.get(key, []):
            if re.fullmatch(r"\d+", value or ""):
                return int(value)
        return None

    comment_id = query_int("comment") or query_int("reply")
    thread_id = query_int("thread") or query_int("topic")
    single = "single" in query

    # Handle tg:// deep links generated by desktop/mobile clients
    if scheme == "tg":
        action = (parsed.netloc or parsed.path.lstrip("/")).lower()
        if action == "privatepost":
            raw_chan = (query.get("channel") or [""])[0].strip()
            msg_id = query_int("post")
            if not re.fullmatch(r"-?\d+", raw_chan) or not msg_id or msg_id <= 0:
                raise TMediaError("Malformed tg://privatepost link.")
            channel_id = int(raw_chan[4:]) if raw_chan.startswith("-100") else int(raw_chan)
            if channel_id <= 0:
                raise TMediaError("Malformed tg://privatepost channel id.")
            return TelegramLink(
                text, int("-100" + str(channel_id)), msg_id, channel_id, "private",
                thread_id, comment_id, thread_id, single,
            )
        if action == "resolve":
            domain = ((query.get("domain") or [""])[0]).strip().lstrip("@")
            msg_id = query_int("post")
            if not domain or not re.fullmatch(r"[A-Za-z0-9_]+", domain) or not msg_id or msg_id <= 0:
                raise TMediaError("Malformed tg://resolve link (missing domain or post id).")
            return TelegramLink(
                text, domain, msg_id, None, "public", thread_id, comment_id, thread_id, single
            )
        raise TMediaError("Unsupported tg:// link. Paste a post link (t.me/... or tg://privatepost...).")

    if host not in TELEGRAM_HOSTS:
        raise TMediaError("Not a Telegram link. Expected a t.me / telegram.me message URL.")

    parts = [unquote(p) for p in parsed.path.split("/") if p]
    if not parts:
        raise TMediaError("Incomplete link. A message URL must end with a message number.")

    head = parts[0].lower()

    if head.startswith("+") or head in {
        "joinchat",
        "addstickers",
        "addtheme",
        "setlanguage",
        "share",
        "boost",
    }:
        raise TMediaError("That is an invite / utility link, not a message link. Copy the post link instead.")

    # Web preview post link: https://t.me/s/<username>/<message_id>
    if head == "s":
        if len(parts) < 3 or not re.fullmatch(r"\d+", parts[-1]):
            raise TMediaError("That web preview URL needs a post number, e.g. https://t.me/s/channel/123")
        parts = parts[1:]
        head = parts[0].lower()

    # Story link: https://t.me/<username>/s/<story_id>
    if len(parts) >= 2 and parts[1].lower() == "s":
        raise TMediaError("That is a story link, not a post message link. Copy the post link instead.")

    if head == "c":
        # /c/<chat_id>/<msg_id>  or  /c/<chat_id>/<topic_id>/<msg_id>
        nums = parts[1:]
        if len(nums) < 2 or not all(re.fullmatch(r"-?\d+", n) for n in nums):
            raise TMediaError("Malformed private link. Expected https://t.me/c/123456789/123")

        raw_chat = nums[0]
        if raw_chat.startswith("-100"):
            channel_id = int(raw_chat[4:])
            entity: Union[str, int] = int(raw_chat)
        else:
            channel_id = int(raw_chat)
            entity = int("-100" + str(channel_id))
        message_id = int(nums[-1])
        topic_id = int(nums[1]) if len(nums) >= 3 else thread_id

        if channel_id <= 0 or message_id <= 0:
            raise TMediaError("Malformed private link: chat and message ids must be positive.")
        return TelegramLink(text, entity, message_id, channel_id, "private", topic_id, comment_id, thread_id, single)

    # Public link: /<username>/<message_id>[/<reply_id>]
    if len(parts) < 2 or not re.fullmatch(r"\d+", parts[-1]):
        raise TMediaError("Link must point to a single message, e.g. https://t.me/channel/123")
    username = parts[0].lstrip("@")
    if not re.fullmatch(r"[A-Za-z0-9_]+", username):
        raise TMediaError("Invalid channel username in the link.")
    message_id = int(parts[-1])
    if message_id <= 0:
        raise TMediaError("Invalid message number in the link.")
    return TelegramLink(text, username, message_id, None, "public", thread_id, comment_id, thread_id, single)


def safe_filename(name: str) -> str:
    """
    Keep Telegram's filename exactly, but strip anything that could escape the
    destination directory (path traversal, NUL, control characters) and cap it
    at the filesystem NAME_MAX while preserving the extension.
    """
    cleaned = name.replace("\x00", "").replace("\\", "/")
    cleaned = os.path.basename(cleaned)
    cleaned = "".join(ch for ch in cleaned if ch.isprintable()).strip()
    if cleaned in {"", ".", ".."}:
        raise TMediaError("Telegram returned an unusable filename for this media.")

    if len(cleaned.encode("utf-8", "ignore")) <= MAX_FILENAME_BYTES:
        return cleaned

    stem, ext = os.path.splitext(cleaned)
    ext_bytes = ext.encode("utf-8", "ignore")[:32]
    stem_bytes = stem.encode("utf-8", "ignore")[: MAX_FILENAME_BYTES - len(ext_bytes)]
    return stem_bytes.decode("utf-8", "ignore") + ext_bytes.decode("utf-8", "ignore")


# ---------------------------------------------------------------------------
# 4. Credentials, session and login
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Credentials:
    api_id: int
    api_hash: str
    phone: str


def ensure_config_dir() -> None:
    try:
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        os.chmod(CONFIG_DIR, 0o700)  # session + api credentials are private
    except OSError as exc:
        raise TMediaError("Cannot create {0}: {1}".format(CONFIG_DIR, humanize_error(exc)))


def harden_session_permissions() -> None:
    """chmod 600 every session file Telethon/SQLite may have created."""
    try:
        os.chmod(CONFIG_DIR, 0o700)
        for item in CONFIG_DIR.glob("session.session*"):
            os.chmod(item, 0o600)
    except OSError:
        pass  # never let a cosmetic chmod break a successful download


def _read_config_dict() -> dict:
    try:
        if CONFIG_FILE.is_file():
            data = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
    except Exception:
        pass
    return {}


def _write_config_dict(data: dict) -> None:
    ensure_config_dir()
    payload = json.dumps(data, indent=2)
    tmp = CONFIG_DIR / (".config.json." + uuid.uuid4().hex + ".tmp")
    try:
        fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(payload + "\n")
        os.replace(tmp, CONFIG_FILE)
        os.chmod(CONFIG_FILE, 0o600)
    except OSError as exc:
        tmp.unlink(missing_ok=True)
        raise TMediaError("Could not save config: {0}".format(humanize_error(exc)))


def save_credentials(creds: Credentials) -> None:
    """Atomic, mode-0600 write of the API credentials (preserving other config keys)."""
    data = _read_config_dict()
    data.update({"api_id": creds.api_id, "api_hash": creds.api_hash, "phone": creds.phone})
    _write_config_dict(data)


def _normalize_terabox_cookie(raw: Optional[str]) -> str:
    val = (raw or "").strip().strip('"').strip("'")
    if not val:
        return ""
    if val.lower().startswith("cookie:"):
        val = val[7:].strip()
    if "=" not in val:
        return "ndus=" + val
    return val


def load_terabox_cookie(override: Optional[str] = None) -> str:
    if override and override.strip():
        return _normalize_terabox_cookie(override)
    env_ck = os.environ.get("TMEDIA_TERABOX_COOKIE") or os.environ.get("TERABOX_COOKIE") or ""
    if env_ck.strip():
        return _normalize_terabox_cookie(env_ck)
    cfg = _read_config_dict()
    return _normalize_terabox_cookie(cfg.get("terabox_cookie"))


def save_terabox_cookie(raw: str) -> str:
    norm = _normalize_terabox_cookie(raw)
    if not norm:
        raise TMediaError("Empty TeraBox cookie.")
    data = _read_config_dict()
    data["terabox_cookie"] = norm
    _write_config_dict(data)
    return norm


def load_terabox_api() -> str:
    env_api = (os.environ.get("TMEDIA_TERABOX_API") or os.environ.get("TERABOX_API") or "").strip().rstrip("/")
    if env_api:
        return env_api
    cfg = _read_config_dict()
    return str(cfg.get("terabox_api") or "").strip().rstrip("/")


def valid_credentials(api_id, api_hash, phone: str = "") -> Optional[Credentials]:
    """Normalise + validate a credential triple; phone is optional when a
    session already exists (it is only needed to request a login code)."""
    try:
        ident = int(str(api_id).strip())
    except (TypeError, ValueError):
        return None
    digest = str(api_hash or "").strip()
    number = re.sub(r"[\s()\-]", "", str(phone or ""))
    if ident <= 0 or not re.fullmatch(r"[0-9a-fA-F]{32}", digest):
        return None
    if number and not re.fullmatch(r"\+?\d{7,15}", number):
        number = ""
    return Credentials(ident, digest, number)


def credentials_from_mapping(data) -> Optional[Credentials]:
    if not isinstance(data, dict):
        return None

    def pick(*keys):
        for key in keys:
            value = data.get(key)
            if value not in (None, ""):
                return value
        return None

    return valid_credentials(pick(*API_ID_ALIASES), pick(*API_HASH_ALIASES), pick(*PHONE_ALIASES))


def parse_env_file(path: Path) -> dict:
    """Tiny KEY=VALUE reader (also accepts `export KEY=VALUE`)."""
    result = {}
    try:
        if path.stat().st_size > 64 * 1024:
            return result
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.lower().startswith("export "):
                line = line[7:].strip()
            if "=" not in line:
                continue
            key, value = line.split("=", 1)
            result[key.strip()] = value.strip().strip('"').strip("'")
    except OSError:
        pass
    return result


def discover_credentials():
    """
    Find API credentials WITHOUT asking the user. Priority:
      1. tmedia's own config.json
      2. environment variables (TMEDIA_*, TELEGRAM_*, TG_*, API_*)
      3. local .env / JSON configs, incl. other Telethon-based tools
    Returns (Credentials, origin) or None. Reading only; nothing is changed.
    """
    if CONFIG_FILE.exists():
        try:
            found = credentials_from_mapping(json.loads(CONFIG_FILE.read_text(encoding="utf-8")))
            if found:
                return found, str(CONFIG_FILE)
        except Exception:
            pass

    environ = {key.upper(): value for key, value in os.environ.items()}
    mapping = {}
    for group, field in (
        (ENV_API_ID_KEYS, "api_id"),
        (ENV_API_HASH_KEYS, "api_hash"),
        (ENV_PHONE_KEYS, "phone"),
    ):
        for key in group:
            if environ.get(key):
                mapping[field] = environ[key]
                break
    found = credentials_from_mapping(mapping)
    if found:
        return found, "environment variables"

    home = Path.home()
    candidates = [
        CONFIG_DIR / ".env",
        home / ".tmedia.env",
        home / ".config" / "telegram-api.json",
        home / ".config" / "telegram" / "api.json",
        home / ".config" / "tmedia" / "credentials.json",
    ]
    try:
        # Shallow, bounded look at other tools' config.json files.
        for extra in sorted((home / ".config").glob("*/config.json"))[:120]:
            if extra != CONFIG_FILE:
                candidates.append(extra)
    except OSError:
        pass

    for path in candidates:
        try:
            if not path.is_file() or path.stat().st_size > 64 * 1024:
                continue
            if path.suffix in ("", ".env"):
                data = parse_env_file(path)
            else:
                data = json.loads(path.read_text(encoding="utf-8", errors="ignore"))
        except Exception:
            continue
        found = credentials_from_mapping(data)
        if found:
            return found, str(path)
    return None


def desktop_telegram_path() -> Optional[str]:
    """Detect an installed Telegram Desktop (informational only)."""
    for name in ("telegram-desktop", "telegram", "Telegram"):
        found = shutil.which(name)
        if found:
            return found
    candidates = [
        Path("/opt/Telegram/Telegram"),
        Path("/usr/bin/telegram-desktop"),
        Path.home() / ".local" / "share" / "TelegramDesktop" / "tdata",
        Path.home() / ".config" / "TelegramDesktop",
    ]
    if os.name == "nt" and os.environ.get("LOCALAPPDATA"):
        candidates.append(Path(os.environ["LOCALAPPDATA"]) / "Telegram Desktop" / "tdata")
    for path in candidates:
        try:
            if path.exists():
                return str(path)
        except OSError:
            pass
    return None


def print_api_guide() -> None:
    """Compact `>` guide shown ONLY when no credentials can be recovered."""
    desktop = desktop_telegram_path()
    lines = [
        "> No API credentials found here. One-time setup (~60s), no new app install:",
        ">   1. https://my.telegram.org  ->  phone login  ->  'API development tools'",
        ">   2. Create an app -> copy App api_id (number) + App api_hash (32 chars)",
        ">   3. Paste below. Saved once; tmedia never asks again.",
    ]
    if desktop:
        lines.append(
            ">   Telegram Desktop detected ({0}); its encrypted tdata is NOT importable".format(desktop)
        )
        lines.append(">   by third-party clients. To reuse PC-1's login with ZERO new login:")
    else:
        lines.append(">   Already set up tmedia on another PC? Reuse it with ZERO new login:")
    lines.append(">       tmedia --export-profile  ->  copy .tar.gz  ->  tmedia --import-profile <file>")
    lines.append(">   Or export TMEDIA_API_ID / TMEDIA_API_HASH (and TMEDIA_PHONE) in your shell.")
    console.print(Text("\n".join(lines), style="cyan"), soft_wrap=True)
    console.print()


def is_telethon_session(path: Path) -> bool:
    """True when `path` is a Telethon SQLiteSession holding a real auth key."""
    connection = None
    try:
        if not path.is_file() or path.stat().st_size > 8 * 1024 * 1024:
            return False
        connection = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=1)
        if not connection.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='sessions'"
        ).fetchone():
            return False
        columns = [row[1] for row in connection.execute("PRAGMA table_info(sessions)")]
        if "auth_key" not in columns:
            return False
        count = connection.execute(
            "SELECT COUNT(*) FROM sessions WHERE auth_key IS NOT NULL AND LENGTH(auth_key) > 0"
        ).fetchone()[0]
        return bool(count)
    except Exception:
        return False
    finally:
        if connection is not None:
            try:
                connection.close()
            except Exception:
                pass


def iter_session_files():
    """Bounded, read-only scan for Telethon `*.session` files on this machine."""
    seen = set()
    skip_dirs = {
        ".cache", ".git", "node_modules", "venv", ".venv", "__pycache__",
        "site-packages", ".npm", ".cargo", ".rustup", "proc", "sys", "dev",
    }

    def offer(path: Path):
        try:
            resolved = path.resolve()
            if resolved not in seen and resolved.is_file() and resolved.suffix == ".session":
                seen.add(resolved)
                yield resolved
        except OSError:
            return

    yield from offer(SESSION_FILE)
    count = 0
    for root in (
        Path.home(),
        Path.home() / ".config",
        Path.home() / ".local" / "share",
        CONFIG_DIR.parent,  # custom/portable profiles may live outside $HOME
        Path.cwd(),
    ):
        if count > 4000:
            return
        if not root.is_dir():
            continue
        for dirpath, dirnames, filenames in os.walk(root, onerror=lambda _e: None):
            try:
                depth = len(Path(dirpath).relative_to(root).parts)
            except ValueError:
                depth = 0
            dirnames[:] = [d for d in dirnames if d not in skip_dirs and not d.startswith(".")]
            if depth >= 3:
                dirnames[:] = []
            for name in filenames:
                if name.endswith(".session"):
                    count += 1
                    if count > 4000:
                        return
                    yield Path(dirpath) / name


def auto_import_session() -> Optional[str]:
    """
    Self-healing session recovery: reuse tmedia's own session, otherwise copy
    any existing authorised Telethon session found on this machine. Copying
    (not moving) keeps the other application's session untouched.
    """
    ensure_config_dir()
    if SESSION_FILE.exists() and is_telethon_session(SESSION_FILE):
        return "existing tmedia session (no login needed)"
    own = SESSION_FILE.resolve()
    for candidate in iter_session_files():
        try:
            if candidate.resolve() == own or not is_telethon_session(candidate):
                continue
            shutil.copyfile(candidate, SESSION_FILE)
            os.chmod(SESSION_FILE, 0o600)
            return "recovered an existing Telethon session from {0} (no login code needed)".format(candidate)
        except OSError:
            continue
    return None


def load_credentials(args) -> Credentials:
    """Never ask for API credentials if they can be recovered automatically."""
    ensure_config_dir()

    # Explicit CLI overrides (also usable to fix a bad saved config).
    if getattr(args, "api_id", None) or getattr(args, "api_hash", None):
        discovered = discover_credentials()
        base = discovered[0] if discovered else None
        creds = valid_credentials(
            args.api_id or (base.api_id if base else None),
            args.api_hash or (base.api_hash if base else None),
            args.phone or (base.phone if base else ""),
        )
        if not creds:
            raise TMediaError("Invalid --api-id / --api-hash. api_hash must be 32 hex characters.")
        save_credentials(creds)
        console.print(Text("[+] API credentials saved to {0}".format(CONFIG_FILE), style="bold green"))
        return creds

    discovered = discover_credentials()
    if discovered:
        creds, origin = discovered
        console.print(
            Text("[*] API credentials recovered from {0} - no setup needed.".format(origin), style="dim green")
        )
        if origin != str(CONFIG_FILE):
            save_credentials(creds)  # persist so later runs are deterministic
        return creds

    # Last resort: compact `>` guide + the original one-time prompt.
    print_api_guide()
    while True:
        raw = Prompt.ask("[bold]API ID[/]").strip()
        if raw.isdigit() and int(raw) > 0:
            api_id = int(raw)
            break
        console.print(Text("[!] API ID must be a positive number.", style="bold red"))

    while True:
        api_hash = Prompt.ask("[bold]API HASH[/]").strip()
        if re.fullmatch(r"[0-9a-fA-F]{32}", api_hash):
            break
        console.print(Text("[!] API HASH must be 32 hexadecimal characters.", style="bold red"))

    while True:
        phone = Prompt.ask("[bold]Phone (international, e.g. +8801XXXXXXXXX)[/]").strip()
        normalised = re.sub(r"[\s()\-]", "", phone)
        if re.fullmatch(r"\+?\d{7,15}", normalised):
            break
        console.print(Text("[!] Please enter a valid phone number with country code.", style="bold red"))

    creds = Credentials(api_id, api_hash, normalised)
    save_credentials(creds)
    return creds


def export_profile(target: Optional[Path]) -> int:
    """Bundle config.json + session.session so another PC needs ZERO login."""
    ensure_config_dir()
    files = [path for path in (CONFIG_FILE, SESSION_FILE) if path.is_file()]
    if not files:
        console.print(Text("[!] Nothing to export yet - run tmedia once first.", style="bold red"))
        return 1
    destination = (
        target or Path.cwd() / ("tmedia-profile-" + datetime.now().strftime("%Y%m%d-%H%M%S") + ".tar.gz")
    ).expanduser().resolve()
    destination.parent.mkdir(parents=True, exist_ok=True)
    tmp = destination.with_name(destination.name + ".tmp")
    try:
        with tarfile.open(str(tmp), "w:gz") as archive:
            for path in files:
                archive.add(str(path), arcname=path.name)
        os.chmod(tmp, 0o600)
        os.replace(tmp, destination)
    except Exception as exc:
        tmp.unlink(missing_ok=True)
        raise TMediaError("Could not write profile: {0}".format(humanize_error(exc)))

    message = Text()
    message.append("[+] Profile: ", style="bold green")
    message.append(str(destination), style="white")
    message.append("\n[!] Contains a LIVE Telegram auth key - keep private, NEVER commit it.", style="bold red")
    message.append("\n    On the new machine: ", style="dim")
    message.append("tmedia --import-profile " + str(destination), style="bold cyan")
    console.print(message)
    return 0


def import_profile(source: Path) -> int:
    """Restore a profile; member names are strictly whitelisted (no traversal)."""
    archive_path = source.expanduser()
    if not archive_path.is_file():
        raise TMediaError("Profile not found: {0}".format(archive_path))
    ensure_config_dir()
    imported = []
    try:
        with tarfile.open(str(archive_path), "r:gz") as archive:
            for member in archive.getmembers():
                raw_name = member.name.replace("\\", "/")
                if raw_name.startswith("/") or ".." in raw_name.split("/"):
                    continue
                parts = [p for p in posixpath.normpath(raw_name).split("/") if p and p != "."]
                if len(parts) != 1 or parts[0] not in PROFILE_MEMBERS or not member.isfile() or member.size > 8 * 1024 * 1024:
                    continue
                name = parts[0]
                handle = archive.extractfile(member)
                if handle is None:
                    continue
                data = handle.read()
                tmp = CONFIG_DIR / ("." + name + "." + uuid.uuid4().hex + ".tmp")
                fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fd, "wb") as out:
                    out.write(data)
                os.replace(tmp, CONFIG_DIR / name)
                os.chmod(CONFIG_DIR / name, 0o600)
                imported.append(name)
    except Exception as exc:
        raise TMediaError("Profile is invalid or unreadable: {0}".format(humanize_error(exc)))
    if not imported:
        raise TMediaError("No usable config.json / session.session found in that profile.")
    console.print(
        Text("[+] Imported {0} - run 'tmedia' with no new login.".format(", ".join(imported)), style="bold green")
    )
    return 0


def doctor() -> int:
    """Offline self-diagnosis of credentials, session and Telegram Desktop."""
    discovered = discover_credentials()
    desktop = desktop_telegram_path()
    if not SESSION_FILE.exists():
        session_state = "not found (one login code will be needed)"
    elif is_telethon_session(SESSION_FILE):
        session_state = "valid (no login needed)"
    else:
        session_state = "present but invalid (will be auto-recovered if possible)"
    downloads = os.environ.get("TMEDIA_DOWNLOAD_DIR") or str(DEFAULT_DOWNLOAD_DIR)

    grid = Table.grid(padding=(0, 2))
    grid.add_row(Text("tmedia", style="dim"), Text("v" + __version__, style="bold white"))
    grid.add_row(Text("Config dir", style="dim"), Text(str(CONFIG_DIR), style="white"))
    grid.add_row(Text("API credentials", style="dim"), Text(discovered[1] if discovered else "NOT FOUND", style="green" if discovered else "bold red"))
    grid.add_row(Text("Session", style="dim"), Text(session_state, style="green" if "valid" in session_state else "yellow"))
    grid.add_row(Text("Telegram Desktop", style="dim"), Text(desktop or "not detected", style="white"))
    yt_ver = _ytdlp_version()
    ffmpeg_path = shutil.which("ffmpeg")
    grid.add_row(Text("Web engine (yt-dlp)", style="dim"),
                 Text(yt_ver if yt_ver else "not installed (pip install yt-dlp)",
                      style="green" if yt_ver else "yellow"))
    grid.add_row(Text("Media tools (ffmpeg)", style="dim"),
                 Text(ffmpeg_path or "not installed (needed for MP3 & 1080p+ merge)",
                      style="green" if ffmpeg_path else "yellow"))
    tb_ck = load_terabox_cookie()
    grid.add_row(Text("TeraBox cookie", style="dim"),
                 Text("configured (saved)" if tb_ck else "not set (optional — --terabox-cookie)",
                      style="green" if tb_ck else "dim"))
    mega_crypto = _mega_aes_backend_label()
    grid.add_row(Text("MEGA AES crypto", style="dim"),
                 Text(mega_crypto, style="green" if "(C)" in mega_crypto else ("yellow" if "pyaes" in mega_crypto else "bold red")))
    grid.add_row(Text("Downloads", style="dim"), Text(downloads, style="white"))
    grid.add_row(Text("Python", style="dim"), Text(platform.python_version() + " on " + platform.system(), style="white"))
    console.print(Panel(grid, title="tmedia --doctor", border_style="cyan", title_align="left"))
    if not discovered:
        print_api_guide()
    return 0


def do_logout() -> int:
    """Delete the local session + credentials (does not close remote sessions)."""
    files = [CONFIG_FILE] + sorted(CONFIG_DIR.glob("session.session*"))
    if not any(p.exists() for p in files):
        console.print(Text("[i] Nothing to remove - no local session found.", style="yellow"))
        return 0
    if not Confirm.ask("[bold]Delete the saved tmedia session and API credentials?[/]", default=False):
        console.print(Text("[i] Cancelled.", style="yellow"))
        return 0
    for path in files:
        try:
            path.unlink(missing_ok=True)
        except OSError as exc:
            console.print(Text("[!] Could not remove {0}: {1}".format(path, exc), style="bold red"))
    console.print(Text("[+] Local session removed. Run 'tmedia' to log in again.", style="bold green"))
    console.print(Text("    To revoke the device remotely, use Telegram > Settings > Privacy and Security > Active Sessions.", style="dim"))
    return 0


async def interactive_login(client: TelegramClient, phone: str,
                           session_path: Optional[Path] = None) -> None:
    """Clean Rich-based login (code + optional 2FA), no Telethon print() noise."""
    note = Text()
    note.append("Telegram will send a login code to your app / SMS.\n", style="white")
    note.append("Session will be saved at ", style="dim")
    note.append(str(session_path or SESSION_FILE), style="dim bold")
    console.print(Panel(note, title="Login", border_style="cyan"))

    # Credentials recovered from env / a shared config may legitimately have no
    # phone number. Ask for it ONLY when a login code is actually required.
    phone = re.sub(r"[\s()\-]", "", str(phone or ""))
    while not re.fullmatch(r"\+?\d{7,15}", phone):
        phone = re.sub(
            r"[\s()\-]", "", Prompt.ask("[bold]Phone number (only for this first login)[/]").strip()
        )
    await client.send_code_request(phone)
    for attempt in range(3):
        code = Prompt.ask("[bold]Login code[/]").strip().replace("-", "").replace(" ", "")
        if not code:
            continue
        try:
            await client.sign_in(phone=phone, code=code)
            console.print(Text("[+] Login successful.", style="bold green"))
            return
        except tg_errors.SessionPasswordNeededError:
            for _ in range(3):
                password = Prompt.ask("[bold]Two-step verification password[/]", password=True)
                try:
                    await client.sign_in(phone=phone, password=password)
                    console.print(Text("[+] Login successful.", style="bold green"))
                    return
                except tg_errors.PasswordHashInvalidError:
                    console.print(Text("[!] Wrong 2FA password, try again.", style="bold red"))
            raise TMediaError("Too many failed 2FA attempts.")
        except (tg_errors.PhoneCodeInvalidError, tg_errors.PhoneCodeEmptyError):
            console.print(Text("[!] Invalid code. {0} attempt(s) left.".format(2 - attempt), style="bold red"))
        except (tg_errors.PhoneCodeExpiredError, tg_errors.PhoneCodeHashEmptyError):
            raise TMediaError("The login code expired. Start tmedia again for a new one.")
    raise TMediaError("Too many failed login attempts. Start tmedia again.")


async def open_client(creds: Credentials) -> TelegramClient:
    """Connect once; prompt for login only when the session is not authorised."""
    client = TelegramClient(
        str(SESSION_FILE),
        creds.api_id,
        creds.api_hash,
        device_model="TMEDIA CLI",
        system_version="{0} {1}".format(platform.system(), platform.release()),
        app_version=__version__,
        lang_code="en",
        flood_sleep_threshold=60,  # Telethon auto-sleeps on short FloodWaits
        request_retries=4,
        connection_retries=4,
        timeout=15,
    )
    await client.connect()
    try:
        if not await client.is_user_authorized():
            await interactive_login(client, creds.phone, SESSION_FILE)
        harden_session_permissions()
    except BaseException:
        await client.disconnect()
        raise
    return client


# ---------------------------------------------------------------------------
# 5. Deep single-account message resolution and media inspection
# ---------------------------------------------------------------------------


async def _find_in_folders(client: TelegramClient, channel_id: int) -> Optional[object]:
    """Check custom Telegram dialog folders (often hold InputPeerChannel hashes)."""
    try:
        result = await client(functions.messages.GetDialogFiltersRequest())
    except Exception:
        return None
    filters = getattr(result, "filters", result) if result is not None else ()
    for item in filters or ():
        for peer in tuple(getattr(item, "pinned_peers", ()) or ()) + tuple(getattr(item, "include_peers", ()) or ()):
            if getattr(peer, "channel_id", None) == channel_id:
                access_hash = getattr(peer, "access_hash", 0)
                if access_hash:
                    try:
                        res = await client(
                            functions.channels.GetChannelsRequest(
                                id=[types.InputChannel(channel_id, access_hash)]
                            )
                        )
                        for chat in getattr(res, "chats", None) or []:
                            if getattr(chat, "id", None) == channel_id:
                                return chat
                    except Exception:
                        return peer
    return None


async def _find_in_saved_dialogs(client: TelegramClient, channel_id: int) -> Optional[object]:
    """Check saved/monoforum dialogs (Telegram Layer 204+)."""
    try:
        result = await client(
            functions.messages.GetSavedDialogsRequest(
                offset_date=None,
                offset_id=0,
                offset_peer=types.InputPeerEmpty(),
                limit=100,
                hash=0,
            )
        )
        for chat in getattr(result, "chats", None) or []:
            if getattr(chat, "id", None) == channel_id:
                return chat
    except Exception:
        pass
    return None


async def _was_left_channel(client: TelegramClient, channel_id: int) -> bool:
    try:
        result = await client(functions.channels.GetLeftChannelsRequest(offset=0))
        for chat in getattr(result, "chats", None) or []:
            if getattr(chat, "id", None) == channel_id:
                return True
    except Exception:
        pass
    return False


async def resolve_private_chat(client: TelegramClient, channel_id: int) -> object:
    """
    Exhaustively resolve a private ``/c/<channel_id>`` peer using this ONE
    logged-in account:
      1) Local entity cache (-100..., PeerChannel, bare id)
      2) channels.GetChannels([InputChannel(id, 0)])
      3) messages.GetChats([id])
      4) Custom dialog folders (GetDialogFilters)
      5) Active + archived dialogs (iter_dialogs + iter_dialogs(folder=1))
      6) Saved / monoforum dialogs (GetSavedDialogs)
    """
    peer_id = int("-100" + str(channel_id))
    for candidate in (peer_id, types.PeerChannel(channel_id), types.PeerChat(channel_id), channel_id):
        for resolver in (client.get_input_entity, client.get_entity):
            try:
                return await resolver(candidate)
            except Exception:
                pass

    saw_private = False
    try:
        result = await client(
            functions.channels.GetChannelsRequest(id=[types.InputChannel(channel_id, 0)])
        )
        for chat in getattr(result, "chats", None) or []:
            if getattr(chat, "id", None) == channel_id:
                return chat
    except Exception as exc:
        if type(exc).__name__ in {"ChannelPrivateError", "ChatForbiddenError", "UserNotParticipantError"}:
            saw_private = True

    try:
        result = await client(functions.messages.GetChatsRequest(id=[channel_id]))
        for chat in getattr(result, "chats", None) or []:
            if getattr(chat, "id", None) == channel_id:
                return chat
    except Exception:
        pass

    found = await _find_in_folders(client, channel_id)
    if found is not None:
        return found

    for kwargs in ({}, {"folder": 1}):
        try:
            async for dialog in client.iter_dialogs(**kwargs):
                entity = dialog.entity
                if getattr(entity, "id", None) == channel_id:
                    return entity
                if getattr(entity, "linked_monoforum_id", None) == channel_id:
                    try:
                        return await client.get_entity(types.PeerChannel(channel_id))
                    except Exception:
                        pass
        except TypeError:
            pass
        except Exception:
            pass

    found = await _find_in_saved_dialogs(client, channel_id)
    if found is not None:
        return found

    if await _was_left_channel(client, channel_id):
        raise TMediaError(
            "Your account left private channel {0}. Rejoin it in Telegram with this account and retry.".format(
                channel_id
            )
        )
    if saw_private:
        raise TMediaError(
            "Your account is not a member of private channel {0}. Join it in Telegram first (or forward "
            "the post to Saved Messages), then retry.".format(channel_id)
        )
    raise TMediaError(
        "Your account cannot access private channel {0} (not a member, or the link is invalid). Join it "
        "in Telegram with this account (or forward the post to Saved Messages) and retry.".format(channel_id)
    )


async def _fetch_from_entity(client: TelegramClient, entity, message_id: int):
    """Fetch a single message by ID, falling back to raw GetMessages if needed."""
    message = await client.get_messages(entity, ids=message_id)
    if message is not None:
        return message
    try:
        input_entity = await client.get_input_entity(entity)
        if isinstance(input_entity, (types.InputPeerChannel, types.InputChannel)):
            inp_chan = types.InputChannel(input_entity.channel_id, input_entity.access_hash)
            res = await client(
                functions.channels.GetMessagesRequest(
                    channel=inp_chan, id=[types.InputMessageID(message_id)]
                )
            )
            for item in getattr(res, "messages", None) or []:
                if getattr(item, "id", None) == message_id and type(item).__name__ != "MessageEmpty":
                    return item
    except Exception:
        pass
    return None


async def recover_saved_forward(client: TelegramClient, link: TelegramLink):
    """
    If this single account is NOT in the private channel, check Saved Messages
    ('me') in case the user forwarded that post to themselves.
    """
    if link.kind != "private" or link.channel_id is None:
        return None
    try:
        history = await client.get_messages("me", limit=100)
    except Exception:
        return None
    for message in history or []:
        fwd = getattr(message, "fwd_from", None)
        if fwd is None:
            continue
        pairs = (
            (getattr(fwd, "from_id", None), getattr(fwd, "channel_post", None)),
            (getattr(fwd, "saved_from_peer", None), getattr(fwd, "saved_from_msg_id", None)),
        )
        for peer, post_id in pairs:
            if getattr(peer, "channel_id", None) == link.channel_id and post_id == link.message_id:
                return message
    return None


async def resolve_comment(client, link: TelegramLink, entity, base_message):
    """Resolve a ``?comment=<id>`` discussion reply (including linked groups)."""
    if not link.comment_id:
        return base_message
    target = entity or link.entity
    try:
        message = await client.get_messages(target, ids=link.comment_id)
        if message is not None:
            return message
    except Exception:
        pass
    try:
        replies = await client.get_messages(target, reply_to=link.message_id, limit=200)
        for message in replies or []:
            if getattr(message, "id", None) == link.comment_id:
                return message
    except Exception:
        pass
    try:
        result = await client(
            functions.messages.GetDiscussionMessageRequest(peer=target, msg_id=link.message_id)
        )
        for message in getattr(result, "messages", None) or []:
            if getattr(message, "id", None) == link.comment_id:
                return message
        # Comments live inside the linked discussion supergroup returned here.
        discussion_peer = None
        for msg in getattr(result, "messages", None) or []:
            if getattr(msg, "peer_id", None) is not None:
                discussion_peer = msg.peer_id
                break
        if discussion_peer is None:
            chats = getattr(result, "chats", None) or []
            if chats:
                discussion_peer = chats[0]
        if discussion_peer is not None:
            comment_msg = await client.get_messages(discussion_peer, ids=link.comment_id)
            if comment_msg is not None:
                return comment_msg
    except Exception:
        pass
    return base_message


async def resolve_album_anchor(client: TelegramClient, entity, message, link: TelegramLink):
    """
    If a link points to a caption/text anchor of an album (``grouped_id``) that
    carries no file itself, inspect its immediate album neighbours.
    """
    if getattr(message, "file", None) is not None:
        return message
    grouped = getattr(message, "grouped_id", None)
    if not grouped:
        return message
    probe_ids = list(range(max(1, link.message_id - 5), link.message_id + 6))
    target_entity = getattr(message, "peer_id", None) or entity
    try:
        siblings = await client.get_messages(target_entity, ids=probe_ids)
    except Exception:
        return message
    for sibling in siblings or []:
        if (
            sibling is not None
            and getattr(sibling, "grouped_id", None) == grouped
            and getattr(sibling, "file", None) is not None
        ):
            return sibling
    return message


async def resolve_message(client: TelegramClient, link: TelegramLink):
    """Deep single-account fetch: every legitimate path for this ONE login."""
    message = None
    resolved_entity = link.entity
    last_error = None

    try:
        message = await _fetch_from_entity(client, link.entity, link.message_id)
    except Exception as exc:
        last_error = exc

    if message is None and link.kind == "private":
        try:
            message = await _fetch_from_entity(client, types.PeerChannel(link.channel_id), link.message_id)
            if message is not None:
                resolved_entity = types.PeerChannel(link.channel_id)
        except Exception as exc:
            if not isinstance(exc, ValueError) or last_error is None:
                last_error = exc

    if message is None and link.kind == "private":
        try:
            entity = await resolve_private_chat(client, link.channel_id)
            resolved_entity = entity
            message = await _fetch_from_entity(client, entity, link.message_id)
        except Exception as exc:
            if (
                isinstance(exc, TMediaError)
                or not isinstance(exc, ValueError)
                or isinstance(last_error, ValueError)
                or last_error is None
            ):
                last_error = exc

    if message is None and link.kind == "private":
        saved = await recover_saved_forward(client, link)
        if saved is not None:
            return saved

    if message is None and link.kind == "public":
        try:
            entity = await client.get_entity(link.entity)
            resolved_entity = entity
            message = await _fetch_from_entity(client, entity, link.message_id)
        except Exception as exc:
            if (
                isinstance(exc, TMediaError)
                or not isinstance(exc, ValueError)
                or isinstance(last_error, ValueError)
                or last_error is None
            ):
                last_error = exc

    if message is None:
        if last_error is not None:
            raise last_error
        raise TMediaError("Message #{0} was deleted or does not exist.".format(link.message_id))

    message = await resolve_comment(client, link, resolved_entity, message)
    return await resolve_album_anchor(client, resolved_entity, message, link)


@dataclass(frozen=True)
class MediaInfo:
    name: str
    size: Optional[int]
    mime_type: str
    date: Optional[datetime]
    document: Optional[object]  # telethon.tl.types.Document when applicable
    target: Optional[object] = None  # unwrapped media object when message.file is None


def _describe_non_downloadable(message, msg_id: int) -> str:
    media = getattr(message, "media", None)
    kind = type(media).__name__ if media is not None else ""
    if kind == "MessageMediaPaidMedia":
        return "Message #{0} is paid star media; download it directly in Telegram.".format(msg_id)
    if kind == "MessageMediaStory":
        return "Message #{0} embeds a story reference, which Telegram stores outside channel messages.".format(msg_id)
    if kind == "MessageMediaPoll":
        return "Message #{0} is a poll (no downloadable file).".format(msg_id)
    if kind == "MessageMediaWebPage":
        return "Message #{0} contains only an external webpage preview (no Telegram media file).".format(msg_id)
    return "Message #{0} contains no downloadable media (text-only post, poll or service message).".format(msg_id)


def _extract_unwrapped_media(message):
    """Unwrap nested media types Telethon's Message.file property does not cover."""
    media = getattr(message, "media", None)
    game = getattr(media, "game", None)
    if game is not None:
        return getattr(game, "document", None) or getattr(game, "photo", None)
    if type(media).__name__ == "MessageMediaPaidMedia":
        for ext_item in getattr(media, "extended_media", ()) or ():
            inner = getattr(ext_item, "media", None)
            if inner is not None:
                return getattr(inner, "document", None) or getattr(inner, "photo", None) or inner
    return None


def inspect_media(message, link: TelegramLink) -> MediaInfo:
    """Extract the exact original filename/extension/mime/size, or fail nicely."""
    media_file = getattr(message, "file", None)
    extra_media = _extract_unwrapped_media(message) if media_file is None else None

    if media_file is None and extra_media is None:
        raise TMediaError(_describe_non_downloadable(message, link.message_id))

    source_obj = media_file if media_file is not None else extra_media
    mime = getattr(source_obj, "mime_type", None) or "application/octet-stream"
    size = getattr(source_obj, "size", None)
    date = getattr(message, "date", None)
    try:
        file_ext = getattr(media_file, "ext", None) if media_file is not None else None
    except Exception:  # exotic media can make mimetypes.guess_extension() grumpy
        file_ext = None

    web_doc = getattr(getattr(message, "web_preview", None), "document", None)
    document = (
        getattr(getattr(message, "media", None), "document", None)
        or getattr(message, "document", None)
        or web_doc
        or (extra_media if isinstance(extra_media, types.Document) else None)
    )
    is_document = isinstance(document, types.Document)

    original = getattr(media_file, "name", None) if media_file is not None else None
    if not original and is_document:
        for attr in getattr(document, "attributes", ()) or ():
            fname = getattr(attr, "file_name", None)
            if fname:
                original = fname
                break

    if original:
        # DocumentAttributeFilename: the *exact* original name. Only supply an
        # extension when Telegram stored none (some bots do that); the base
        # name is never touched.
        name = str(original)
        if not os.path.splitext(name)[1] and file_ext:
            name += file_ext
    else:
        is_photo = isinstance(getattr(message, "media", None), types.MessageMediaPhoto) or isinstance(
            extra_media, (types.Photo, types.MessageMediaPhoto)
        )
        if not is_photo and getattr(getattr(message, "web_preview", None), "photo", None) and not is_document:
            is_photo = True
        if is_photo and mime == "application/octet-stream":
            mime = "image/jpeg"
        ext = ".jpg" if is_photo else (file_ext or mimetypes.guess_extension(mime) or "")
        stamp = (date or datetime.now()).strftime("%Y-%m-%d_%H-%M-%S")
        name = "{0}_{1}_{2}{3}".format("photo" if is_photo else "media", stamp, message.id, ext)

    return MediaInfo(
        safe_filename(name), size, mime, date, document if is_document else None, extra_media
    )


def media_panel(info: MediaInfo, destination: Path, link: TelegramLink) -> Panel:
    grid = Table.grid(padding=(0, 2))
    grid.add_row(Text("Filename", style="dim"), Text(info.name, style="bold white"))
    grid.add_row(Text("Size", style="dim"), Text(human_size(info.size), style="white"))
    grid.add_row(Text("MIME", style="dim"), Text(info.mime_type, style="white"))
    grid.add_row(Text("Message", style="dim"), Text("#{0}  ({1})".format(link.message_id, link.kind), style="white"))
    stamp = info.date.strftime("%Y-%m-%d %H:%M:%S UTC") if info.date else "unknown"
    grid.add_row(Text("Posted", style="dim"), Text(stamp, style="white"))
    grid.add_row(Text("Save to", style="dim"), Text(str(destination), style="cyan"))
    return Panel(grid, title="Media found", border_style="cyan", title_align="left")


# ---------------------------------------------------------------------------
# 5b. Formatted text extraction & context-aware naming (v1.4)
# ---------------------------------------------------------------------------


_GENERIC_OPENERS = {
    "hi", "hello", "hey", "hey guys", "hey everyone", "hello everyone",
    "assalamu alaikum", "update", "important", "note", "notice", "read this",
    "new post", "announcement",
}


def format_telegram_text(raw: str, entities=None) -> str:
    """
    Reconstruct Telegram message formatting cleanly without breaking line layout,
    indentation, multi-byte Unicode/Bengali text or emoji UTF-16 offsets.
    """
    if not raw:
        return ""
    if not entities:
        return raw

    u16 = helpers.add_surrogate(raw)
    n = len(u16)
    # (utf16_pos, kind_order, tie_priority, marker)
    # kind_order: 0=close, 1=blockquote prefix, 2=open
    inserts = []

    def clamp_nonspace(s: int, e: int):
        s = max(0, min(n, s))
        e = max(s, min(n, e))
        while s < e and u16[s] in " \t\r\n":
            s += 1
        while e > s and u16[e - 1] in " \t\r\n":
            e -= 1
        while helpers.within_surrogate(u16, s):
            s += 1
        while helpers.within_surrogate(u16, e):
            e -= 1
        return s, e

    inline_map = {
        types.MessageEntityBold: "**",
        types.MessageEntityItalic: "*",
        types.MessageEntityStrike: "~~",
        types.MessageEntitySpoiler: "||",
    }

    for ent in entities:
        s = getattr(ent, "offset", 0)
        ln = getattr(ent, "length", 0)
        if ln <= 0:
            continue
        e = s + ln

        if type(ent) in inline_map:
            delim = inline_map[type(ent)]
            ns, ne = clamp_nonspace(s, e)
            if ne <= ns:
                continue
            seg_start = ns
            pos = ns
            while pos <= ne:
                if pos == ne or u16[pos] == "\n":
                    ls, le = clamp_nonspace(seg_start, pos)
                    if le > ls:
                        inserts.append((ls, 2, -le, delim))
                        inserts.append((le, 0, -ls, delim))
                    seg_start = pos + 1
                pos += 1

        elif isinstance(ent, types.MessageEntityCode):
            ns, ne = clamp_nonspace(s, e)
            if ne <= ns:
                continue
            snippet = u16[ns:ne]
            if "\n" in snippet:
                inserts.append((ns, 2, -ne, "```\n"))
                inserts.append((ne, 0, -ns, "\n```"))
            else:
                fence = "``" if "`" in snippet else "`"
                inserts.append((ns, 2, -ne, fence))
                inserts.append((ne, 0, -ns, fence))

        elif isinstance(ent, types.MessageEntityPre):
            ns = max(0, min(n, s))
            ne = max(ns, min(n, e))
            while ne > ns and u16[ne - 1] == "\n":
                ne -= 1
            while helpers.within_surrogate(u16, ns):
                ns += 1
            while helpers.within_surrogate(u16, ne):
                ne -= 1
            if ne <= ns:
                continue
            lang = (getattr(ent, "language", None) or "").strip()
            prefix = ("\n" if ns > 0 and u16[ns - 1] != "\n" else "") + "```{0}\n".format(lang)
            suffix = "\n```" + ("\n" if ne < n and u16[ne] != "\n" else "")
            inserts.append((ns, 2, -ne, prefix))
            inserts.append((ne, 0, -ns, suffix))

        elif isinstance(ent, (types.MessageEntityTextUrl, types.MessageEntityMentionName)):
            ns, ne = clamp_nonspace(s, e)
            if ne <= ns:
                continue
            url = (
                getattr(ent, "url", None)
                if isinstance(ent, types.MessageEntityTextUrl)
                else "tg://user?id={0}".format(getattr(ent, "user_id", 0))
            )
            if url:
                inserts.append((ns, 2, -ne, "["))
                inserts.append((ne, 0, -ns, "]({0})".format(url)))

        elif isinstance(ent, types.MessageEntityBlockquote):
            ns = max(0, min(n, s))
            ne = max(ns, min(n, e))
            while helpers.within_surrogate(u16, ns):
                ns += 1
            while helpers.within_surrogate(u16, ne):
                ne -= 1
            if ne <= ns:
                continue
            prefix = "\n> " if ns > 0 and u16[ns - 1] != "\n" else "> "
            inserts.append((ns, 1, -ne, prefix))
            for pos in range(ns, ne - 1):
                if u16[pos] == "\n":
                    inserts.append((pos + 1, 1, -ne, "> "))

    if not inserts:
        return raw

    inserts.sort(key=lambda item: (item[0], item[1], item[2]))
    out = u16
    for at, _kind, _prio, marker in reversed(inserts):
        out = out[:at] + marker + out[at:]
    return helpers.del_surrogate(out)


def _strip_noise_symbols(text: str) -> str:
    """Keep Unicode letters/marks/numbers + safe punctuation; remove emojis & illegal path chars."""
    out = []
    for ch in text:
        cat = unicodedata.category(ch)
        if cat[0] in ("L", "M", "N") or ch in " -_.,()&+":
            out.append(ch)
        elif ch in ":/\\":
            out.append(" - ")
        else:
            out.append(" ")
    cleaned = re.sub(r"\s+", " ", "".join(out)).strip(" .-_")
    return re.sub(r"(\s*-\s*){2,}", " - ", cleaned).strip(" -")


def _trim_phrase(text: str, max_len: int = 68) -> str:
    text = re.sub(r"\s+", " ", text).strip(" .,-:;!?")
    if len(text) <= max_len:
        return text
    cut = text[:max_len]
    if " " in cut:
        part = cut.rsplit(" ", 1)[0].strip(" .,-:;!?")
        if len(part) >= 12:
            return part
    return cut.strip(" .,-:;!?")


def _detect_code_context(raw: str, entities=None) -> str:
    lang = ""
    for ent in entities or ():
        if isinstance(ent, types.MessageEntityPre) and getattr(ent, "language", None):
            lang = re.sub(r"[^A-Za-z0-9_+-]+", "", ent.language.strip())
            break
    if not lang:
        first_line = raw.lstrip().splitlines()[0].lower() if raw.strip() else ""
        if raw.lstrip().startswith("#!/") and "bash" in first_line:
            lang = "bash"
        elif re.search(r"^\s*(?:def |class |import |from .+ import )", raw, re.M):
            lang = "python"
        elif re.search(r"^\s*(?:SELECT|INSERT|UPDATE|CREATE TABLE)\b", raw, re.I | re.M):
            lang = "sql"
        elif re.search(r"^\s*(?:function |const |let |export )", raw, re.M):
            lang = "js"
    sym = ""
    m_sym = re.search(r"^\s*(?:async\s+)?(?:def|class|function)\s+([A-Za-z_][A-Za-z0-9_]*)", raw, re.M)
    if m_sym:
        sym = m_sym.group(1)
    if lang and sym:
        return "{0} {1} snippet".format(lang, sym)
    if lang:
        return "{0} code snippet".format(lang)
    return ""


def suggest_text_filename(
    raw: str,
    entities=None,
    message_id: int = 1,
    date: Optional[datetime] = None,
    ext: str = ".md",
) -> str:
    """Derive a clean, descriptive filename from the text's topic/context."""
    ext = ext if ext.startswith(".") else "." + ext
    lines = [ln.strip() for ln in (raw or "").splitlines()]
    candidates = []

    for ln in lines[:20]:
        if not ln:
            continue
        stripped = re.sub(r"^[#>*•\-–—\d.)\s]+", "", ln).strip()
        if not stripped:
            continue
        if re.fullmatch(r"(?:https?://\S+|@\w+|#\w+|\s|[|•·/\\\-_=*━─═])+?", ln):
            continue
        if ln.lower().startswith(("join:", "source:", "channel:", "via @", "credit:", "forwarded from")):
            continue
        without_tags = re.sub(r"(?:^|\s)[@#][A-Za-z0-9_]+", " ", stripped).strip()
        clean = _strip_noise_symbols(without_tags or stripped)
        if not clean or not any(unicodedata.category(c)[0] in ("L", "N") for c in clean):
            continue
        candidates.append(clean)

    chosen = ""
    if candidates:
        first = candidates[0]
        if (first.lower() in _GENERIC_OPENERS or (len(first.split()) <= 2 and len(first) < 15)) and len(candidates) > 1:
            second = candidates[1]
            chosen = second if first.lower() in _GENERIC_OPENERS else "{0} - {1}".format(first, second)
        else:
            chosen = first

    code_ctx = _detect_code_context(raw, entities)
    if code_ctx and (
        not chosen
        or re.match(r"^(?:import |from |def |class |function |const |let |#!/|sudo )", chosen)
    ):
        chosen = code_ctx

    if not chosen:
        url_m = re.search(r"https?://([^\s/]+)(/[^\s?#]*)?", raw or "")
        if url_m:
            chosen = _strip_noise_symbols(url_m.group(1) + " " + (url_m.group(2) or ""))

    if chosen:
        title = _trim_phrase(chosen, 68)
        if title:
            return safe_filename(title + ext)

    stamp = (date or datetime.now()).strftime("%Y-%m-%d_%H-%M-%S")
    return safe_filename("text_{0}_{1}{2}".format(stamp, message_id, ext))


@dataclass(frozen=True)
class TextInfo:
    name: str
    content: str
    chars: int
    lines: int
    date: Optional[datetime]
    style_summary: str


def extract_post_text(message):
    """Return (raw_text, entities) for a post, falling back to webpage preview text if needed."""
    raw = getattr(message, "message", None)
    if raw is None:
        raw = getattr(message, "raw_text", None) or ""
    entities = getattr(message, "entities", None) or ()
    if not raw.strip():
        web = getattr(message, "web_preview", None)
        if web is not None:
            parts = [p.strip() for p in (getattr(web, "title", None), getattr(web, "description", None), getattr(web, "url", None)) if p and str(p).strip()]
            if parts:
                return "\n\n".join(parts), ()
    return raw, entities


async def resolve_album_text(client: TelegramClient, entity, message, link: TelegramLink):
    """If an album link points to a sibling without text, locate the sibling holding the caption."""
    raw, _ = extract_post_text(message)
    if raw.strip():
        return message
    grouped = getattr(message, "grouped_id", None)
    if not grouped:
        return message
    probe_ids = list(range(max(1, link.message_id - 5), link.message_id + 6))
    target_entity = getattr(message, "peer_id", None) or entity
    try:
        siblings = await client.get_messages(target_entity, ids=probe_ids)
    except Exception:
        return message
    for sibling in siblings or []:
        if sibling is not None and getattr(sibling, "grouped_id", None) == grouped:
            s_raw, _ = extract_post_text(sibling)
            if s_raw.strip():
                return sibling
    return message


def inspect_text(message, link: TelegramLink, text_format: str = "md") -> TextInfo:
    """Format message text and compute its context-aware output filename."""
    raw, entities = extract_post_text(message)
    if not raw or not raw.strip():
        raise TMediaError("Message #{0} has no text content to save.".format(link.message_id))

    if text_format == "plain":
        content = raw
        ext = ".txt"
        style_summary = "raw plain text (verbatim)"
    else:
        content = format_telegram_text(raw, entities)
        ext = ".txt" if text_format == "txt" else ".md"
        style_summary = "exact Markdown (.md) + Telegram formatting" if ext == ".md" else "formatted plain (.txt)"

    if not content.endswith("\n"):
        content += "\n"

    date = getattr(message, "date", None)
    name = suggest_text_filename(raw, entities, getattr(message, "id", link.message_id) or link.message_id, date, ext=ext)
    return TextInfo(
        name=name,
        content=content,
        chars=len(content),
        lines=content.count("\n"),
        date=date,
        style_summary=style_summary,
    )


def text_panel(info: TextInfo, destination: Path, link: TelegramLink) -> Panel:
    grid = Table.grid(padding=(0, 2))
    grid.add_row(Text("Context file", style="dim"), Text(info.name, style="bold white"))
    grid.add_row(Text("Size", style="dim"), Text("{0:,} chars · {1} lines".format(info.chars, info.lines), style="white"))
    grid.add_row(Text("Formatting", style="dim"), Text(info.style_summary, style="white"))
    grid.add_row(Text("Message", style="dim"), Text("#{0}  ({1})".format(link.message_id, link.kind), style="white"))
    stamp = info.date.strftime("%Y-%m-%d %H:%M:%S UTC") if info.date else "unknown"
    grid.add_row(Text("Posted", style="dim"), Text(stamp, style="white"))
    grid.add_row(Text("Save to", style="dim"), Text(str(destination), style="cyan"))
    return Panel(grid, title="Text post found", border_style="cyan", title_align="left")


# ---------------------------------------------------------------------------
# 5c. Universal Website, Video/Audio & Direct File Downloader (v1.5)
# ---------------------------------------------------------------------------


_WEB_USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)

_VIDEO_EXTS = {".mp4", ".mkv", ".webm", ".mov", ".avi", ".m4v", ".flv", ".ts"}
_AUDIO_EXTS = {".mp3", ".m4a", ".flac", ".wav", ".ogg", ".opus", ".aac", ".wma"}
_STREAM_EXTS = {".m3u8", ".mpd"}
_DIRECT_FILE_EXTS = {
    ".pdf", ".zip", ".rar", ".7z", ".tar", ".gz", ".tgz", ".bz2", ".xz",
    ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".odt", ".csv",
    ".epub", ".mobi", ".apk", ".deb", ".rpm", ".exe", ".msi", ".dmg", ".iso",
    ".bin", ".img", ".json", ".xml", ".txt", ".md", ".svg", ".png", ".jpg",
    ".jpeg", ".webp", ".gif", ".bmp", ".tiff",
}
_DIRECT_MIME_PREFIXES = (
    "application/pdf",
    "application/zip",
    "application/x-zip",
    "application/x-rar",
    "application/x-7z",
    "application/x-tar",
    "application/gzip",
    "application/x-gzip",
    "application/x-bzip2",
    "application/x-xz",
    "application/msword",
    "application/vnd.",
    "application/epub",
    "application/json",
    "application/xml",
    "text/plain",
    "text/csv",
    "image/",
)


def _ytdlp_version() -> Optional[str]:
    try:
        import yt_dlp  # type: ignore
        return getattr(getattr(yt_dlp, "version", None), "__version__", "installed")
    except Exception:
        return None


def is_telegram_url(raw: str) -> bool:
    """True when `raw` points to Telegram (t.me / telegram.me / tg://)."""
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        return False
    if text.lower().startswith("tg://"):
        return True
    candidate = text if "://" in text else "https://" + text.lstrip("/")
    host = (urlparse(candidate).hostname or "").lower()
    return host in TELEGRAM_HOSTS


def normalize_web_url(raw: str) -> str:
    """Validate and normalize an HTTP/HTTPS web URL (converting common share hints)."""
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        raise TMediaError("Empty URL. Paste a website, video, audio or file link.")
    if "://" not in text:
        text = "https://" + text.lstrip("/")
    parsed = urlparse(text)
    scheme = (parsed.scheme or "").lower()
    if scheme not in {"http", "https"} or not parsed.netloc:
        raise TMediaError("Unsupported URL scheme. Expected an http:// or https:// link.")

    host = (parsed.hostname or "").lower()
    if host.endswith("dropbox.com") and parsed.path:
        qs = parse_qs(parsed.query, keep_blank_values=True)
        if qs.get("dl") == ["0"] or "dl" not in qs:
            qs["dl"] = ["1"]
            flat = [(k, v) for k, vals in qs.items() for v in (vals or [""])]
            parsed = parsed._replace(query=urlencode(flat))
            text = urlunparse(parsed)
    return text


def _parse_content_disposition(header: Optional[str]) -> Optional[str]:
    if not header:
        return None
    m_ext = re.search(r"filename\*\s*=\s*(?:UTF-8|utf-8)''([^;\r\n]+)", header)
    if m_ext:
        return unquote(m_ext.group(1)).strip().strip("\"'")
    m_plain = re.search(r'filename\s*=\s*"([^"\r\n]+)"', header)
    if m_plain:
        return unquote(m_plain.group(1)).strip()
    m_bare = re.search(r"filename\s*=\s*([^;\r\n]+)", header)
    if m_bare:
        return unquote(m_bare.group(1)).strip().strip("\"'")
    return None


@dataclass(frozen=True)
class WebProbe:
    url: str
    final_url: str
    content_type: str
    content_length: Optional[int]
    disposition_name: Optional[str]
    status: int
    extra_headers: Optional[dict] = None
    terabox_meta: Optional[dict] = None


def _make_http_opener():
    jar = http.cookiejar.CookieJar()
    return build_opener(HTTPCookieProcessor(jar))


def probe_http_url(url: str, timeout: int = 18, extra_headers: Optional[dict] = None) -> Optional[WebProbe]:
    """
    Lightweight HEAD (falling back to Range GET 0-4095) to inspect Content-Type,
    Content-Length, redirects and Content-Disposition filename.
    Returns None only if the remote rejects plain HTTP probing so yt-dlp can try.
    """
    opener = _make_http_opener()
    base_headers = {
        "User-Agent": _WEB_USER_AGENT,
        "Accept": "*/*",
        "Accept-Language": "en-US,en;q=0.9",
        "Connection": "close",
    }
    if extra_headers:
        for hk, hv in extra_headers.items():
            if hv:
                base_headers[hk] = hv

    def attempt(method: str, req_extra=None):
        hdrs = dict(base_headers)
        if req_extra:
            hdrs.update(req_extra)
        req = Request(url, headers=hdrs, method=method)
        with opener.open(req, timeout=timeout) as resp:
            ctype = (resp.headers.get("Content-Type") or "").split(";")[0].strip().lower()
            clen_raw = resp.headers.get("Content-Length")
            clen = None
            if clen_raw and clen_raw.strip().isdigit():
                clen = int(clen_raw.strip())
            elif resp.headers.get("Content-Range"):
                cr = resp.headers.get("Content-Range", "")
                m_cr = re.search(r"/(\d+)$", cr.strip())
                if m_cr:
                    clen = int(m_cr.group(1))
            disp = _parse_content_disposition(resp.headers.get("Content-Disposition"))
            return WebProbe(
                url=url,
                final_url=resp.geturl() or url,
                content_type=ctype,
                content_length=clen,
                disposition_name=disp,
                status=getattr(resp, "status", 200) or 200,
            )

    try:
        return attempt("HEAD")
    except HTTPError as exc:
        if exc.code in {400, 403, 405, 406, 501}:
            try:
                return attempt("GET", {"Range": "bytes=0-4095"})
            except Exception:
                return None
        if exc.code == 404:
            raise TMediaError("Page or file not found (HTTP 404): {0}".format(shorten(url, 60)))
        return None
    except (URLError, OSError, TimeoutError):
        return None


def _url_ext(url: str, disp_name: Optional[str] = None) -> str:
    if disp_name:
        ext = os.path.splitext(disp_name)[1].lower()
        if ext:
            return ext
    path = unquote(urlparse(url).path or "")
    ext = os.path.splitext(path)[1].lower()
    if path.lower().endswith(".tar.gz"):
        return ".tar.gz"
    return ext


def _derive_http_filename(probe: WebProbe, forced_ext: Optional[str] = None) -> str:
    name = probe.disposition_name
    if not name:
        raw_base = unquote(os.path.basename(urlparse(probe.final_url).path.rstrip("/")))
        if raw_base and raw_base not in {"download", "file", "index.php", "index.html"}:
            name = raw_base
    if not name:
        host = (urlparse(probe.final_url).hostname or "download").replace("www.", "")
        name = "{0}_{1}".format(host.split(".")[0] or "file", datetime.now().strftime("%Y-%m-%d_%H-%M-%S"))
    stem, ext = os.path.splitext(name)
    if forced_ext:
        name = stem + forced_ext
    elif not ext and probe.content_type:
        guessed = mimetypes.guess_extension(probe.content_type)
        if guessed == ".jpe":
            guessed = ".jpg"
        if guessed:
            name += guessed
    return safe_filename(name)


def _is_video_probe(probe: Optional[WebProbe], raw_url: str) -> bool:
    if probe is not None:
        ext = _url_ext(probe.final_url, probe.disposition_name)
        if probe.content_type.startswith("video/") or ext in _VIDEO_EXTS or ext in _STREAM_EXTS:
            return True
        if probe.content_type in {"application/vnd.apple.mpegurl", "application/x-mpegurl", "application/dash+xml"}:
            return True
    return _url_ext(raw_url) in (_VIDEO_EXTS | _STREAM_EXTS)


def _is_audio_probe(probe: Optional[WebProbe], raw_url: str) -> bool:
    if probe is not None:
        ext = _url_ext(probe.final_url, probe.disposition_name)
        if probe.content_type.startswith("audio/") or ext in _AUDIO_EXTS:
            return True
    return _url_ext(raw_url) in _AUDIO_EXTS


def _is_direct_file_probe(probe: Optional[WebProbe], raw_url: str) -> bool:
    if probe is None:
        return False
    if _is_video_probe(probe, raw_url) or _is_audio_probe(probe, raw_url):
        return False
    ctype = probe.content_type
    if ctype in {"text/html", "application/xhtml+xml"}:
        return False
    ext = _url_ext(probe.final_url, probe.disposition_name)
    if ctype.startswith(_DIRECT_MIME_PREFIXES) or ctype == "application/octet-stream":
        return True
    if ext in _DIRECT_FILE_EXTS:
        return True
    if probe.disposition_name and ext not in _VIDEO_EXTS and ext not in _AUDIO_EXTS:
        return True
    return False


@dataclass(frozen=True)
class VideoQuality:
    label: str
    height: int
    format_spec: str
    size_bytes: Optional[int]
    fps: Optional[float]
    note: str
    transcode_height: Optional[int] = None


def _probe_local_video_height(url: str) -> Optional[int]:
    """Quick ffprobe check for direct .mp4 links when yt-dlp has no height metadata."""
    ffprobe = shutil.which("ffprobe")
    if not ffprobe:
        return None
    try:
        proc = subprocess.run(
            [
                ffprobe, "-v", "error", "-select_streams", "v:0",
                "-show_entries", "stream=height", "-of", "csv=p=0", url,
            ],
            capture_output=True, text=True, timeout=10, check=False,
        )
        val = (proc.stdout or "").strip().splitlines()
        if val and val[0].strip().isdigit():
            return int(val[0].strip())
    except Exception:
        pass
    return None


def summarize_ytdlp_formats(info: dict, has_ffmpeg: bool, probe: Optional[WebProbe] = None):
    """
    Analyze yt-dlp info_dict into:
      (has_video: bool, has_audio: bool, qualities: list[VideoQuality])
    """
    formats = list(info.get("formats") or [])
    has_video = False
    has_audio = False
    best_by_height = {}
    audio_sizes = []

    for fmt in formats:
        vcodec = fmt.get("vcodec") or "unknown"
        acodec = fmt.get("acodec") or "unknown"
        fsize = fmt.get("filesize") or fmt.get("filesize_approx")
        if vcodec != "none":
            has_video = True
        if acodec != "none":
            has_audio = True
            if vcodec == "none" and fsize:
                audio_sizes.append(int(fsize))
        h = fmt.get("height")
        if vcodec != "none" and isinstance(h, int) and h > 0:
            has_both = acodec != "none"
            score = (
                1 if (has_both or has_ffmpeg) else 0,
                1 if fmt.get("ext") == "mp4" else 0,
                1 if has_both else 0,
                float(fmt.get("fps") or 0),
                float(fmt.get("tbr") or 0),
            )
            prev = best_by_height.get(h)
            if prev is None or score > prev[0]:
                best_by_height[h] = (score, fmt)

    if not formats and info.get("ext") in {e.lstrip(".") for e in _AUDIO_EXTS}:
        has_video = False
        has_audio = True
    elif not has_video and not has_audio:
        has_video = True
        has_audio = True

    max_audio = max(audio_sizes) if audio_sizes else 0
    qualities = []

    for h in sorted(best_by_height.keys(), reverse=True):
        _, fmt = best_by_height[h]
        fps = fmt.get("fps")
        fsize = fmt.get("filesize") or fmt.get("filesize_approx")
        if fsize and fmt.get("acodec") == "none" and max_audio:
            est_size = int(fsize) + max_audio
        else:
            est_size = int(fsize) if fsize else None
        if est_size is None and probe and probe.content_length and len(best_by_height) == 1:
            est_size = probe.content_length

        if has_ffmpeg:
            fmt_spec = (
                "bestvideo[height={h}][ext=mp4]+bestaudio[ext=m4a]/"
                "bestvideo[height={h}]+bestaudio/"
                "best[height={h}]/"
                "bestvideo[height<={h}]+bestaudio/best[height<={h}]/best"
            ).format(h=h)
        else:
            fmt_spec = "best[height={h}][vcodec!=none][acodec!=none]/best[height<={h}][vcodec!=none][acodec!=none]/best".format(h=h)

        tag = "4K" if h >= 2160 else ("2K" if h >= 1440 else ("FullHD" if h == 1080 else ("HD" if h == 720 else "")))
        parts = []
        if tag:
            parts.append(tag)
        if fps and fps >= 45:
            parts.append("{0}fps".format(int(fps)))
        if not has_ffmpeg and fmt.get("acodec") == "none":
            parts.append("no audio without ffmpeg")
        qualities.append(
            VideoQuality(
                label="{0}p".format(h),
                height=h,
                format_spec=fmt_spec,
                size_bytes=est_size,
                fps=fps,
                note=" · ".join(parts),
            )
        )

    if has_video and not qualities:
        native_h = None
        for fmt in formats:
            if isinstance(fmt.get("height"), int) and fmt.get("height") > 0:
                native_h = fmt["height"]
                break
        if native_h is None and info.get("webpage_url"):
            native_h = _probe_local_video_height(info.get("url") or info.get("webpage_url"))
        raw_size = (
            info.get("filesize")
            or info.get("filesize_approx")
            or (probe.content_length if probe else None)
        )
        qualities.append(
            VideoQuality(
                label="{0}p (Original)".format(native_h) if native_h else "Original MP4",
                height=native_h or 9999,
                format_spec="best[ext=mp4]/best",
                size_bytes=int(raw_size) if raw_size else None,
                fps=None,
                note="exact source file",
            )
        )
        if has_ffmpeg:
            cap = native_h if native_h else 1080
            for target_h in (1080, 720, 480, 360):
                if target_h < cap:
                    qualities.append(
                        VideoQuality(
                            label="{0}p (MP4)".format(target_h),
                            height=target_h,
                            format_spec="best[ext=mp4]/best",
                            size_bytes=None,
                            fps=None,
                            note="ffmpeg resized MP4",
                            transcode_height=target_h,
                        )
                    )

    return has_video, has_audio, qualities


class _SilentYtdlpLogger:
    def debug(self, msg):
        pass

    def info(self, msg):
        pass

    def warning(self, msg):
        pass

    def error(self, msg):
        pass


class _HTMLMediaParser(HTMLParser):
    """Extract embedded media & downloadable file URLs from arbitrary HTML."""

    def __init__(self, base_url: str):
        super().__init__()
        self.base_url = base_url
        self.items = []
        self._in_a = False
        self._a_href = None
        self._a_text = []

    def _add(self, priority: int, kind: str, raw_url: Optional[str], label: str = "") -> None:
        val = (raw_url or "").strip()
        if not val or val.startswith(("data:", "javascript:", "mailto:", "#")):
            return
        full = urljoin(self.base_url, val)
        if urlparse(full).scheme not in {"http", "https"}:
            return
        self.items.append((priority, kind, full, label.strip()))

    def handle_starttag(self, tag: str, attrs):
        attr = dict((k.lower(), v) for k, v in attrs if k)
        t = tag.lower()
        if t == "meta":
            prop = (attr.get("property") or attr.get("name") or "").lower()
            content = attr.get("content")
            if prop in {"og:video", "og:video:url", "og:video:secure_url", "twitter:player:stream"}:
                self._add(1, "VIDEO", content, prop)
            elif prop in {"og:audio", "og:audio:url", "og:audio:secure_url"}:
                self._add(2, "AUDIO", content, prop)
            elif (attr.get("http-equiv") or "").lower() == "refresh":
                m_ref = re.search(r"url\s*=\s*([^;\s]+)", content or "", re.I)
                if m_ref:
                    self._add(3, "LINK", m_ref.group(1), "redirect")
        elif t in {"video", "audio", "source"}:
            src_val = attr.get("src") or attr.get("data-src")
            kind = "AUDIO" if t == "audio" else "VIDEO"
            self._add(1, kind, src_val, attr.get("label") or attr.get("res") or "")
        elif t == "a" and attr.get("href"):
            self._in_a = True
            self._a_href = attr["href"]
            self._a_text = []

    def handle_data(self, data: str):
        if self._in_a and data:
            self._a_text.append(data)

    def handle_endtag(self, tag: str):
        if tag.lower() == "a" and self._in_a:
            href = self._a_href
            label = " ".join(self._a_text).strip()
            self._in_a = False
            self._a_href = None
            self._a_text = []
            if href:
                full = urljoin(self.base_url, href)
                ext = _url_ext(full)
                if ext in (_VIDEO_EXTS | _STREAM_EXTS):
                    self._add(2, "VIDEO", full, label)
                elif ext in _AUDIO_EXTS:
                    self._add(2, "AUDIO", full, label)
                elif ext == ".pdf":
                    self._add(2, "PDF", full, label)
                elif ext in _DIRECT_FILE_EXTS:
                    self._add(3, "FILE", full, label)


def extract_html_media_candidates(base_url: str, html_text: str):
    """Pure parser helper: discover videos, audio, PDFs and files in HTML/JSON."""
    parser = _HTMLMediaParser(base_url)
    try:
        parser.feed(html_text)
    except Exception:
        pass

    raw_items = list(parser.items)
    unescaped = html_text.replace("\\/", "/")
    for match in re.finditer(
        r"https?://[^\s\"'<>\\]+\.(?:m3u8|mpd|mp4|webm|mkv|mp3|m4a|pdf|zip)(?:\?[^\s\"'<>\\]*)?",
        unescaped,
        re.I,
    ):
        found_url = match.group(0).rstrip(".,;)]}")
        ext = _url_ext(found_url)
        kind = "VIDEO" if ext in (_VIDEO_EXTS | _STREAM_EXTS) else (
            "AUDIO" if ext in _AUDIO_EXTS else ("PDF" if ext == ".pdf" else "FILE")
        )
        raw_items.append((2, kind, found_url, ""))

    raw_items.sort(key=lambda item: item[0])
    deduped = []
    seen = set()
    for _prio, kind, url_item, label in raw_items:
        if url_item in seen or url_item == base_url:
            continue
        seen.add(url_item)
        fname = unquote(os.path.basename(urlparse(url_item).path)) or label or shorten(url_item, 42)
        deduped.append((kind, url_item, fname))
    return deduped


def fetch_html_candidates(url: str, timeout: int = 18):
    """Fetch HTML (capped at 4 MB) and return extracted media/file links."""
    opener = _make_http_opener()
    req = Request(
        url,
        headers={
            "User-Agent": _WEB_USER_AGENT,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9",
            "Connection": "close",
        },
        method="GET",
    )
    try:
        with opener.open(req, timeout=timeout) as resp:
            final_url = resp.geturl() or url
            raw = resp.read(4 * 1024 * 1024)
            html_text = raw.decode("utf-8", errors="replace")
            return extract_html_media_candidates(final_url, html_text)
    except HTTPError as exc:
        if exc.code in {401, 403}:
            raise TMediaError(
                "Website refused automated access (HTTP {0} / login or bot protection).".format(exc.code)
            )
        raise TMediaError("Could not read webpage (HTTP {0}).".format(exc.code))
    except (URLError, OSError, TimeoutError) as exc:
        raise TMediaError("Could not reach website: {0}".format(humanize_error(exc)))


async def _run_sync(fn, *args, **kwargs):
    loop = asyncio.get_running_loop()
    return await loop.run_in_executor(None, lambda: fn(*args, **kwargs))


# ---------------------------------------------------------------------------
# 5b. Crash-safe Incomplete Downloads registry & byte-level resume helpers
# ---------------------------------------------------------------------------

_INCOMPLETE_LOCK = threading.Lock()


def _incomplete_file_path() -> Path:
    return CONFIG_DIR / "incomplete.json"


def _now_local_str() -> str:
    return datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S")


def _encode_chunk_ranges(chunk_indices) -> list:
    """Compress integer chunk indices into compact [start, end] inclusive ranges."""
    nums = sorted(set(int(x) for x in chunk_indices))
    if not nums:
        return []
    ranges = [[nums[0], nums[0]]]
    for n in nums[1:]:
        if n == ranges[-1][1] + 1:
            ranges[-1][1] = n
        else:
            ranges.append([n, n])
    return ranges


def _decode_chunk_ranges(ranges) -> set:
    out = set()
    for item in ranges or []:
        if isinstance(item, (list, tuple)) and len(item) == 2:
            a, b = int(item[0]), int(item[1])
            if 0 <= a <= b and (b - a) <= 2_000_000:
                out.update(range(a, b + 1))
        elif isinstance(item, int):
            out.add(item)
    return out


def _incomplete_job_id(kind: str, destination: Union[Path, str], mode: str = "") -> str:
    raw = "{0}|{1}|{2}".format(kind, str(destination), mode).encode("utf-8", errors="replace")
    return hashlib.sha256(raw).hexdigest()[:16]


def _dir_media_bytes(path_str: str) -> int:
    if not path_str:
        return 0
    d = Path(path_str)
    if not d.is_dir():
        return 0
    total = 0
    try:
        for child in d.iterdir():
            if child.is_file():
                try:
                    total += child.stat().st_size
                except OSError:
                    pass
    except OSError:
        pass
    return total


def _refresh_incomplete_record(rec: dict) -> dict:
    item = dict(rec)
    dl = int(item.get("downloaded_bytes") or 0)
    tot = item.get("total_bytes")
    try:
        tot_int = int(tot) if (tot is not None and int(tot) > 0) else None
    except (TypeError, ValueError):
        tot_int = None

    if item.get("kind") == "web_ytdlp":
        disk_b = _dir_media_bytes(item.get("temp_dir") or "")
        if disk_b > dl:
            dl = disk_b
    elif not item.get("sparse"):
        p_str = item.get("part_path") or ""
        if p_str:
            p = Path(p_str)
            if p.is_file():
                try:
                    sz = p.stat().st_size
                    if sz > dl:
                        dl = sz
                except OSError:
                    pass

    if tot_int and dl > tot_int:
        dl = tot_int

    rem = max(0, tot_int - dl) if tot_int else None
    item["downloaded_bytes"] = dl
    item["total_bytes"] = tot_int
    item["remaining_bytes"] = rem
    return item


def _save_incomplete_list_unlocked(items: list) -> None:
    cfg_dir = _incomplete_file_path().parent
    cfg_dir.mkdir(parents=True, exist_ok=True)
    target = _incomplete_file_path()
    tmp = cfg_dir / (".incomplete-" + uuid.uuid4().hex + ".json")
    payload = json.dumps({"version": 1, "items": items}, ensure_ascii=False, indent=2).encode("utf-8")
    fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
    try:
        os.write(fd, payload)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(str(tmp), str(target))
    try:
        os.chmod(target, 0o600)
    except OSError:
        pass


def load_incomplete_items() -> list:
    """Load persisted incomplete downloads refreshed with real partial bytes on disk."""
    with _INCOMPLETE_LOCK:
        path = _incomplete_file_path()
        if not path.is_file():
            return []
        try:
            data = json.loads(path.read_text(encoding="utf-8", errors="replace"))
        except (OSError, ValueError):
            return []
        raw_items = data.get("items") if isinstance(data, dict) else (data if isinstance(data, list) else [])
        if not isinstance(raw_items, list):
            return []
        out = []
        for entry in raw_items:
            if isinstance(entry, dict) and entry.get("id") and entry.get("source_url"):
                out.append(_refresh_incomplete_record(entry))
        out.sort(key=lambda x: str(x.get("updated_at") or x.get("started_at") or ""), reverse=True)
        return out


def _get_incomplete_entry(job_id: str) -> Optional[dict]:
    for item in load_incomplete_items():
        if item.get("id") == job_id:
            return item
    return None


def _upsert_incomplete(record: dict) -> None:
    with _INCOMPLETE_LOCK:
        path = _incomplete_file_path()
        existing = []
        if path.is_file():
            try:
                data = json.loads(path.read_text(encoding="utf-8", errors="replace"))
                if isinstance(data, dict) and isinstance(data.get("items"), list):
                    existing = [e for e in data["items"] if isinstance(e, dict) and e.get("id")]
            except (OSError, ValueError):
                existing = []
        rid = record["id"]
        prev = next((e for e in existing if e.get("id") == rid), None)
        merged_rec = dict(prev or {})
        merged_rec.update(record)
        if prev and prev.get("started_at"):
            merged_rec["started_at"] = prev["started_at"]
        rec_clean = _refresh_incomplete_record(merged_rec)
        kept = [e for e in existing if e.get("id") != rid]
        kept.insert(0, rec_clean)
        _save_incomplete_list_unlocked(kept)


def _remove_incomplete(job_id: str, cleanup_files: bool = False) -> None:
    if not job_id:
        return
    removed = None
    with _INCOMPLETE_LOCK:
        path = _incomplete_file_path()
        if not path.is_file():
            return
        try:
            data = json.loads(path.read_text(encoding="utf-8", errors="replace"))
            existing = data.get("items") if isinstance(data, dict) else []
            if not isinstance(existing, list):
                return
        except (OSError, ValueError):
            return
        kept = []
        for e in existing:
            if isinstance(e, dict) and e.get("id") == job_id:
                removed = e
            elif isinstance(e, dict):
                kept.append(e)
        _save_incomplete_list_unlocked(kept)

    if cleanup_files and isinstance(removed, dict):
        p_str = removed.get("part_path") or ""
        if p_str:
            try:
                Path(p_str).unlink(missing_ok=True)
            except OSError:
                pass
        td_str = removed.get("temp_dir") or ""
        if td_str:
            shutil.rmtree(td_str, ignore_errors=True)


def _clear_all_incomplete() -> int:
    items = load_incomplete_items()
    count = len(items)
    for item in items:
        _remove_incomplete(item.get("id", ""), cleanup_files=True)
    return count


def _format_incomplete_progress(item: dict) -> tuple:
    dl = int(item.get("downloaded_bytes") or 0)
    tot = item.get("total_bytes")
    rem = item.get("remaining_bytes")
    if tot and int(tot) > 0:
        pct = min(100.0, (dl * 100.0) / int(tot))
        done_str = "{0} / {1} ({2:.1f}%)".format(human_size(dl), human_size(int(tot)), pct)
        rem_str = "{0} left".format(human_size(rem)) if rem is not None else "unknown left"
    else:
        done_str = "{0} / unknown".format(human_size(dl))
        rem_str = "unknown left"
    return done_str, rem_str


def render_incomplete_panel(items: list) -> Panel:
    """Build a crisp Rich table panel displaying exact timestamps, sizes & remaining bytes."""
    table = Table(box=None, padding=(0, 1), show_header=True, header_style="bold yellow")
    table.add_column("#", style="bold cyan", no_wrap=True)
    table.add_column("Date & Time", style="white", no_wrap=True)
    table.add_column("File / Title", style="bold white")
    table.add_column("Downloaded", style="cyan", no_wrap=True)
    table.add_column("Remaining", style="bold yellow", no_wrap=True)
    table.add_column("Issue / Status", style="red")

    total_dl = 0
    total_known = 0
    total_rem = 0
    unknown_count = 0
    for idx, item in enumerate(items, 1):
        when = str(item.get("updated_at") or item.get("started_at") or "-")
        mode_tag = str(item.get("quality_label") or item.get("mode") or item.get("kind") or "").upper()
        title_raw = str(item.get("title") or item.get("filename") or item.get("source_url") or "item")
        label = shorten(title_raw, 34)
        if mode_tag:
            label = "{0} [{1}]".format(label, mode_tag)
        done_str, rem_str = _format_incomplete_progress(item)
        reason = shorten(str(item.get("reason") or "Stopped mid-download"), 36)
        table.add_row("[{0}]".format(idx), when, label, done_str, rem_str, reason)
        total_dl += int(item.get("downloaded_bytes") or 0)
        t_b = item.get("total_bytes")
        r_b = item.get("remaining_bytes")
        if t_b and int(t_b) > 0:
            total_known += int(t_b)
        if r_b is not None:
            total_rem += int(r_b)
        else:
            unknown_count += 1

    if len(items) > 1:
        tot_done_str = "{0} / {1}".format(human_size(total_dl), human_size(total_known)) if total_known > 0 else human_size(total_dl)
        tot_rem_str = "{0} left{1}".format(human_size(total_rem), " (+auto)" if unknown_count else "") if (total_rem > 0 or not unknown_count) else "unknown left"
        table.add_row(
            Text("—", style="dim"),
            Text("TOTAL ({0} items)".format(len(items)), style="bold yellow"),
            Text("Pending resume", style="dim"),
            Text(tot_done_str, style="bold cyan"),
            Text(tot_rem_str, style="bold yellow"),
            Text("auto-cleaned on completion", style="dim"),
        )

    return Panel(
        table,
        title="Incomplete Downloads ({0}) — resume from exact position".format(len(items)),
        border_style="yellow",
        title_align="left",
    )


def _parse_index_selection(raw: str, max_idx: int) -> list:
    """Parse '1', '1,3', or '1-3' into unique 1-based indices within [1, max_idx]."""
    chosen = []
    seen = set()
    for token in re.split(r"[\s,]+", (raw or "").strip()):
        if not token:
            continue
        if "-" in token:
            parts = token.split("-", 1)
            if len(parts) == 2 and parts[0].isdigit() and parts[1].isdigit():
                a, b = int(parts[0]), int(parts[1])
                step = 1 if a <= b else -1
                for n in range(a, b + step, step):
                    if 1 <= n <= max_idx and n not in seen:
                        seen.add(n)
                        chosen.append(n)
                continue
        if token.isdigit():
            n = int(token)
            if 1 <= n <= max_idx and n not in seen:
                seen.add(n)
                chosen.append(n)
    return chosen


async def download_http_file(
    probe: WebProbe,
    opts: Options,
    reporter,
    convert_mp3: bool = False,
    transcode_height: Optional[int] = None,
    original_url: Optional[str] = None,
    resume_entry: Optional[dict] = None,
) -> str:
    """Stream any HTTP(S) file atomically with HTTP Range resume & crash-safe incomplete tracking."""
    forced_ext = ".mp3" if convert_mp3 else (".mp4" if transcode_height else None)
    filename = (
        str(resume_entry["filename"])
        if (resume_entry and resume_entry.get("filename"))
        else _derive_http_filename(probe, forced_ext=forced_ext)
    )
    destination = (
        Path(resume_entry["destination"]).resolve()
        if (resume_entry and resume_entry.get("destination"))
        else (opts.output / filename).resolve()
    )
    expected_parent = Path(resume_entry["output_dir"]).resolve() if (resume_entry and resume_entry.get("output_dir")) else opts.output.resolve()
    if destination.parent != expected_parent:
        raise TMediaError("Refusing to write outside the download directory (unsafe filename).")

    if decide_existing(destination, opts, reporter) == "skip":
        reporter.say("[!] Skipped: '{0}' already exists in {1}".format(filename, destination.parent), "yellow")
        return "skipped"

    mode_tag = "mp3" if convert_mp3 else ("{0}p".format(transcode_height) if transcode_height else "file")
    job_id = (resume_entry or {}).get("id") or _incomplete_job_id("web_http", destination, mode_tag)
    existing_rec = resume_entry or _get_incomplete_entry(job_id)

    raw_part = (
        Path(existing_rec["part_path"])
        if (existing_rec and existing_rec.get("part_path"))
        else (destination.parent / (".tmedia-" + job_id + ".part"))
    )
    proc_part = destination.parent / (".tmedia-pp-" + job_id + (".mp3" if convert_mp3 else ".mp4"))
    existing_bytes = raw_part.stat().st_size if raw_part.is_file() else 0
    initial_total = probe.content_length or ((existing_rec or {}).get("total_bytes") if existing_rec else None)

    if opts.interactive:
        grid = Table.grid(padding=(0, 2))
        grid.add_row(Text("Filename", style="dim"), Text(filename, style="bold white"))
        grid.add_row(Text("Size", style="dim"), Text(human_size(initial_total), style="white"))
        if existing_bytes > 0:
            grid.add_row(Text("Resuming from", style="dim"), Text(human_size(existing_bytes), style="bold green"))
        grid.add_row(Text("Type", style="dim"), Text(probe.content_type or "file", style="white"))
        grid.add_row(Text("Source", style="dim"), Text(shorten(probe.final_url, 64), style="dim"))
        grid.add_row(Text("Save to", style="dim"), Text(str(destination), style="cyan"))
        reporter.info(Panel(grid, title="Web file found", border_style="cyan", title_align="left"))

    source_url = (existing_rec or {}).get("source_url") or original_url or probe.final_url
    extra_headers = dict((probe.extra_headers or {}) if probe.extra_headers else ((existing_rec or {}).get("extra_headers") or {}))
    terabox_meta = (probe.terabox_meta if probe.terabox_meta else (existing_rec or {}).get("terabox_meta"))
    base_record = {
        "id": job_id,
        "kind": (existing_rec or {}).get("kind") or ("terabox_http" if terabox_meta else "web_http"),
        "source_url": source_url,
        "final_url": probe.final_url,
        "title": filename,
        "filename": filename,
        "destination": str(destination),
        "output_dir": str(destination.parent),
        "part_path": str(raw_part),
        "mode": mode_tag,
        "quality_label": mode_tag.upper(),
        "convert_mp3": bool(convert_mp3),
        "transcode_height": transcode_height,
        "content_type": probe.content_type or (existing_rec or {}).get("content_type") or "",
        "extra_headers": extra_headers,
        "terabox_meta": terabox_meta,
        "downloaded_bytes": existing_bytes,
        "total_bytes": initial_total,
        "started_at": (existing_rec or {}).get("started_at") or _now_local_str(),
        "updated_at": _now_local_str(),
        "reason": "Interrupted while downloading (power loss / crash / stop)",
    }
    _upsert_incomplete(base_record)

    task = reporter.new_file(filename, initial_total)
    if existing_bytes > 0:
        reporter.update(task, existing_bytes)
    loop = asyncio.get_running_loop()
    state_track = {"received": existing_bytes, "total": initial_total, "last_flush": time.monotonic()}

    def _set_http_progress(completed: int, total: Optional[int]) -> None:
        if total and total > 0:
            reporter.progress.update(task, total=total, completed=completed)
        else:
            reporter.update(task, completed)

    def _stream_sync():
        resume_from = raw_part.stat().st_size if raw_part.is_file() else 0
        if initial_total and resume_from == initial_total and resume_from > 0:
            state_track["received"] = resume_from
            state_track["total"] = initial_total
            return resume_from, initial_total

        opener = _make_http_opener()
        headers = {"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}
        for hk, hv in extra_headers.items():
            if hv:
                headers[hk] = hv
        if resume_from > 0:
            headers["Range"] = "bytes={0}-".format(resume_from)
        req = Request(probe.final_url, headers=headers, method="GET")

        try:
            resp = opener.open(req, timeout=30)
        except HTTPError as http_exc:
            if http_exc.code == 416 and resume_from > 0:
                cr = http_exc.headers.get("Content-Range") or ""
                if "/" in cr:
                    tot_part = cr.rsplit("/", 1)[1].strip()
                    if tot_part.isdigit() and int(tot_part) == resume_from:
                        state_track["received"] = resume_from
                        state_track["total"] = int(tot_part)
                        return resume_from, int(tot_part)
                # Restart cleanly from byte 0 if range mismatch
                resume_from = 0
                restart_hdrs = {"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}
                for hk, hv in extra_headers.items():
                    if hv:
                        restart_hdrs[hk] = hv
                req = Request(probe.final_url, headers=restart_hdrs, method="GET")
                resp = opener.open(req, timeout=30)
            else:
                raise

        with resp:
            status = getattr(resp, "status", 200)
            cr = resp.headers.get("Content-Range") or ""
            total_hdr = resp.headers.get("Content-Length")
            content_len = int(total_hdr) if (total_hdr and total_hdr.strip().isdigit()) else None

            if resume_from > 0 and status == 206:
                received = resume_from
                if "/" in cr and cr.rsplit("/", 1)[1].strip().isdigit():
                    total = int(cr.rsplit("/", 1)[1].strip())
                elif content_len is not None:
                    total = resume_from + content_len
                else:
                    total = initial_total
                flags = os.O_CREAT | os.O_WRONLY | os.O_APPEND
            else:
                received = 0
                total = content_len or initial_total
                flags = os.O_CREAT | os.O_WRONLY | os.O_TRUNC

            state_track["received"] = received
            state_track["total"] = total
            if total != base_record.get("total_bytes") or received != base_record.get("downloaded_bytes"):
                base_record["total_bytes"] = total
                base_record["downloaded_bytes"] = received
                base_record["updated_at"] = _now_local_str()
                _upsert_incomplete(base_record)

            fd = os.open(str(raw_part), flags, 0o600)
            try:
                while True:
                    chunk = resp.read(128 * 1024)
                    if not chunk:
                        break
                    os.write(fd, chunk)
                    received += len(chunk)
                    state_track["received"] = received
                    state_track["total"] = total
                    try:
                        loop.call_soon_threadsafe(_set_http_progress, received, total)
                    except RuntimeError:
                        pass
                    now_m = time.monotonic()
                    if now_m - state_track["last_flush"] >= 1.0:
                        state_track["last_flush"] = now_m
                        base_record["downloaded_bytes"] = received
                        base_record["total_bytes"] = total
                        base_record["updated_at"] = _now_local_str()
                        _upsert_incomplete(base_record)
                os.fsync(fd)
            finally:
                os.close(fd)
        return received, total

    completed_ok = False
    try:
        received, expected = await _run_sync(_stream_sync)
        if not raw_part.exists() or received == 0:
            raise TMediaError("Server returned an empty file for {0}.".format(filename))
        if expected and received != expected:
            raise TMediaError(
                "Incomplete download ({0} of {1}). Saved in Incomplete list for resume.".format(
                    human_size(received), human_size(expected)
                )
            )

        final_temp = raw_part
        if convert_mp3 or transcode_height:
            ffmpeg_bin = shutil.which("ffmpeg")
            if ffmpeg_bin:
                reporter.say(
                    "[*] Converting with ffmpeg ({0})…".format("MP3 audio" if convert_mp3 else "{0}p MP4".format(transcode_height)),
                    "dim cyan",
                )
                cmd = [ffmpeg_bin, "-y", "-loglevel", "error", "-i", str(raw_part)]
                if convert_mp3:
                    cmd += ["-vn", "-c:a", "libmp3lame", "-q:a", "2", str(proc_part)]
                else:
                    cmd += [
                        "-vf", "scale=-2:{0}".format(transcode_height),
                        "-c:v", "libx264", "-preset", "fast", "-crf", "23",
                        "-c:a", "aac", "-movflags", "+faststart", str(proc_part),
                    ]
                proc = await _run_sync(subprocess.run, cmd, capture_output=True, text=True, check=False)
                if proc.returncode == 0 and proc_part.exists() and proc_part.stat().st_size > 0:
                    final_temp = proc_part
                elif convert_mp3:
                    raise TMediaError("ffmpeg could not convert this file to MP3.")

        os.replace(str(final_temp), str(destination))
        apply_metadata(destination, None)
        completed_ok = True
    except BaseException as exc:
        base_record["downloaded_bytes"] = raw_part.stat().st_size if raw_part.is_file() else state_track["received"]
        base_record["total_bytes"] = state_track["total"]
        base_record["updated_at"] = _now_local_str()
        base_record["reason"] = humanize_error(exc)
        _upsert_incomplete(base_record)
        raise
    finally:
        proc_part.unlink(missing_ok=True)
        if completed_ok:
            raw_part.unlink(missing_ok=True)
            _remove_incomplete(job_id)
        reporter.finish_file(task)

    reporter.say("[+] Saved -> {0}  ({1})".format(destination, human_size(destination.stat().st_size)), "bold green")
    return "downloaded"


async def _extract_ytdlp_info(url: str, allow_playlist: bool = False):
    try:
        import yt_dlp  # type: ignore
    except ImportError as exc:
        raise TMediaError(
            "Web video/audio extraction requires 'yt-dlp'. Re-run upgrade_tmedia.sh or pip install yt-dlp."
        ) from exc

    ydl_opts = {
        "quiet": True,
        "no_warnings": True,
        "noprogress": True,
        "noplaylist": not allow_playlist,
        "logger": _SilentYtdlpLogger(),
        "http_headers": {"User-Agent": _WEB_USER_AGENT},
        "socket_timeout": 20,
    }

    def _run_extract():
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            return ydl.extract_info(url, download=False)

    return await _run_sync(_run_extract)


def _format_duration(seconds) -> str:
    if not seconds or seconds <= 0:
        return "unknown"
    total = int(seconds)
    hrs, rem = divmod(total, 3600)
    mins, secs = divmod(rem, 60)
    return "{0:d}:{1:02d}:{2:02d}".format(hrs, mins, secs) if hrs else "{0:d}:{1:02d}".format(mins, secs)


async def _download_ytdlp_entry(
    entry_url: str,
    info: dict,
    mode: str,
    quality: Optional[VideoQuality],
    opts: Options,
    reporter,
    resume_entry: Optional[dict] = None,
) -> str:
    """Download one extracted yt-dlp entry atomically with continuedl resume & crash-safe tracking."""
    import yt_dlp  # type: ignore

    has_ffmpeg = bool(shutil.which("ffmpeg"))
    title_raw = info.get("title") or info.get("id") or "media"
    ext = ".mp3" if (mode == "mp3" and has_ffmpeg) else (".mp4" if mode == "mp4" else ("." + (info.get("ext") or "m4a")))
    clean_title = re.sub(r"\s+", " ", re.sub(r"[\x00/\\<>:\"|?*]+", " ", str(title_raw))).strip() or "media"
    dest_name = (
        str(resume_entry["filename"])
        if (resume_entry and resume_entry.get("filename"))
        else safe_filename(clean_title + ext)
    )
    out_dir = Path(resume_entry["output_dir"]).resolve() if (resume_entry and resume_entry.get("output_dir")) else opts.output.resolve()
    destination = (
        Path(resume_entry["destination"]).resolve()
        if (resume_entry and resume_entry.get("destination"))
        else (out_dir / dest_name).resolve()
    )
    if destination.parent != out_dir:
        raise TMediaError("Refusing to write outside the download directory (unsafe filename).")

    if decide_existing(destination, opts, reporter) == "skip":
        reporter.say("[!] Skipped: '{0}' already exists in {1}".format(dest_name, out_dir), "yellow")
        return "skipped"

    if mode == "mp3" and not has_ffmpeg:
        reporter.say("[i] ffmpeg not found — saving native audio format instead of MP3.", "yellow")

    q_tag = quality.label if quality else ("MP3" if mode == "mp3" else "Best")
    job_id = (resume_entry or {}).get("id") or _incomplete_job_id("web_ytdlp", destination, mode)
    existing_rec = resume_entry or _get_incomplete_entry(job_id)

    temp_dir = (
        Path(existing_rec["temp_dir"])
        if (existing_rec and existing_rec.get("temp_dir"))
        else (out_dir / (".tmedia-yt-" + job_id))
    )
    temp_dir.mkdir(parents=True, exist_ok=True)
    disk_bytes = _dir_media_bytes(str(temp_dir))
    initial_total = (quality.size_bytes if quality else None) or ((existing_rec or {}).get("total_bytes") if existing_rec else None)

    fmt_spec = (
        "bestaudio/best"
        if mode == "mp3"
        else (
            (quality.format_spec if quality else None)
            or (existing_rec or {}).get("format_spec")
            or ("bestvideo+bestaudio/best" if has_ffmpeg else "best[vcodec!=none][acodec!=none]/best")
        )
    )
    base_record = {
        "id": job_id,
        "kind": "web_ytdlp",
        "source_url": (existing_rec or {}).get("source_url") or entry_url,
        "title": str(title_raw) if title_raw != "media" else ((existing_rec or {}).get("title") or dest_name),
        "filename": dest_name,
        "destination": str(destination),
        "output_dir": str(out_dir),
        "temp_dir": str(temp_dir),
        "mode": mode,
        "quality_label": (existing_rec or {}).get("quality_label") or q_tag,
        "quality_height": (quality.height if quality else None) or (existing_rec or {}).get("quality_height"),
        "format_spec": fmt_spec,
        "downloaded_bytes": max(disk_bytes, int((existing_rec or {}).get("downloaded_bytes") or 0)),
        "total_bytes": initial_total,
        "started_at": (existing_rec or {}).get("started_at") or _now_local_str(),
        "updated_at": _now_local_str(),
        "reason": "Interrupted while downloading (power loss / crash / stop)",
    }
    _upsert_incomplete(base_record)

    task = reporter.new_file(dest_name, initial_total)
    if base_record["downloaded_bytes"] > 0:
        reporter.update(task, base_record["downloaded_bytes"])
    loop = asyncio.get_running_loop()
    state_track = {
        "downloaded": base_record["downloaded_bytes"],
        "total": initial_total,
        "last_flush": time.monotonic(),
    }

    def _set_progress(completed: int, total: Optional[int]) -> None:
        if total and total > 0:
            reporter.progress.update(task, total=total, completed=completed)
        else:
            reporter.update(task, completed)

    def progress_hook(d):
        if d.get("status") == "downloading":
            dl = int(d.get("downloaded_bytes") or 0)
            tot = d.get("total_bytes") or d.get("total_bytes_estimate")
            try:
                tot_int = int(tot) if tot and float(tot) > 0 else None
            except (TypeError, ValueError):
                tot_int = None
            state_track["downloaded"] = max(dl, _dir_media_bytes(str(temp_dir)))
            if tot_int:
                state_track["total"] = tot_int
            try:
                loop.call_soon_threadsafe(_set_progress, dl, tot_int)
            except RuntimeError:
                pass
            now_m = time.monotonic()
            if now_m - state_track["last_flush"] >= 1.0:
                state_track["last_flush"] = now_m
                base_record["downloaded_bytes"] = state_track["downloaded"]
                base_record["total_bytes"] = state_track["total"]
                base_record["updated_at"] = _now_local_str()
                _upsert_incomplete(base_record)

    ydl_opts = {
        "quiet": True,
        "no_warnings": True,
        "noprogress": True,
        "noplaylist": True,
        "continuedl": True,
        "logger": _SilentYtdlpLogger(),
        "progress_hooks": [progress_hook],
        "paths": {"home": str(temp_dir), "temp": str(temp_dir)},
        "outtmpl": {"default": "download.%(ext)s"},
        "http_headers": {"User-Agent": _WEB_USER_AGENT},
        "socket_timeout": 30,
        "retries": 4,
    }

    if mode == "mp3":
        ydl_opts["format"] = fmt_spec
        if has_ffmpeg:
            ydl_opts["postprocessors"] = [
                {
                    "key": "FFmpegExtractAudio",
                    "preferredcodec": "mp3",
                    "preferredquality": "192",
                }
            ]
    else:
        ydl_opts["format"] = fmt_spec
        if has_ffmpeg:
            ydl_opts["merge_output_format"] = "mp4"

    def _do_download():
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            ydl.download([entry_url])

    completed_ok = False
    try:
        await _run_sync(_do_download)
        candidates = [
            p for p in temp_dir.iterdir()
            if p.is_file() and not p.name.endswith((".part", ".ytdl"))
        ]
        if not candidates:
            raise TMediaError("Download produced no output file.")
        produced = max(candidates, key=lambda p: p.stat().st_size)
        if produced.stat().st_size == 0:
            raise TMediaError("Downloaded file is empty.")

        actual_ext = produced.suffix.lower()
        if actual_ext and actual_ext != destination.suffix.lower():
            destination = destination.with_suffix(actual_ext)
            if decide_existing(destination, opts, reporter) == "skip":
                reporter.say("[!] Skipped: '{0}' already exists in {1}".format(destination.name, out_dir), "yellow")
                completed_ok = True
                return "skipped"

        os.replace(str(produced), str(destination))
        apply_metadata(destination, None)
        completed_ok = True
    except BaseException as exc:
        base_record["downloaded_bytes"] = max(state_track["downloaded"], _dir_media_bytes(str(temp_dir)))
        base_record["total_bytes"] = state_track["total"]
        base_record["updated_at"] = _now_local_str()
        base_record["reason"] = humanize_error(exc)
        _upsert_incomplete(base_record)
        if isinstance(exc, (TMediaError, KeyboardInterrupt, asyncio.CancelledError)):
            raise
        raise TMediaError("Web media download failed: {0}".format(humanize_error(exc)))
    finally:
        if completed_ok:
            shutil.rmtree(temp_dir, ignore_errors=True)
            _remove_incomplete(job_id)
        reporter.finish_file(task)

    reporter.say("[+] Saved -> {0}  ({1})".format(destination, human_size(destination.stat().st_size)), "bold green")
    return "downloaded"


def _ask_prompt(reporter, prompt_text: str, choices=None, default: Optional[str] = None) -> str:
    ask_fn = getattr(reporter, "ask", None)
    if callable(ask_fn):
        return ask_fn(prompt_text, choices=choices, default=default)
    return Prompt.ask(prompt_text, choices=choices, default=default)


def _choose_video_format_and_quality(info: dict, has_video: bool, has_audio: bool, qualities, opts: Options, reporter):
    """Decide (mode: 'mp4'|'mp3', chosen_quality: Optional[VideoQuality]) for a web media entry."""
    can_prompt = (not opts.in_batch) and (
        opts.interactive or (opts.media_choice is None and opts.quality is None and sys.stdin.isatty())
    )
    if opts.media_choice == "mp3":
        return "mp3", None
    if not has_video and has_audio:
        return "mp3", None

    mode = opts.media_choice or "mp4"
    if opts.media_choice is None and can_prompt and has_video and has_audio:
        title = shorten(str(info.get("title") or "Video"), 60)
        site = info.get("extractor_key") or info.get("extractor") or "Web"
        dur = _format_duration(info.get("duration"))
        panel = Text()
        panel.append("  Title:  ", style="dim")
        panel.append(title + "\n", style="bold white")
        panel.append("  Source: ", style="dim")
        panel.append("{0} · {1}\n\n".format(site, dur), style="white")
        panel.append("  [1] ", style="bold cyan")
        panel.append("Video (MP4) — choose supported quality\n", style="white")
        panel.append("  [2] ", style="bold cyan")
        panel.append("Audio Only (MP3)", style="white")
        reporter.info(Panel(panel, title="Video detected", border_style="cyan", title_align="left"))
        pick = _ask_prompt(reporter, "[bold]Download as [1] MP4 or [2] MP3[/]", choices=["1", "2"], default="1")
        mode = "mp3" if pick == "2" else "mp4"

    if mode == "mp3":
        return "mp3", None

    if not qualities:
        return "mp4", None

    if opts.quality:
        q_raw = str(opts.quality).lower().rstrip("p")
        if q_raw == "best":
            return "mp4", qualities[0]
        if q_raw.isdigit():
            wanted = int(q_raw)
            exact = [q for q in qualities if q.height == wanted]
            if exact:
                return "mp4", exact[0]
            below = [q for q in qualities if q.height <= wanted]
            return "mp4", (below[0] if below else qualities[-1])

    if can_prompt and len(qualities) >= 1:
        qgrid = Table.grid(padding=(0, 2))
        qgrid.add_row(Text("OPT", style="bold"), Text("QUALITY", style="bold"), Text("SIZE", style="bold"), Text("DETAILS", style="bold"))
        choice_ids = ["0"]
        for idx, q in enumerate(qualities, 1):
            choice_ids.append(str(idx))
            qgrid.add_row(
                Text("[{0}]".format(idx), style="bold cyan"),
                Text(q.label, style="bold white"),
                Text(human_size(q.size_bytes) if q.size_bytes else "~auto", style="white"),
                Text(q.note or "MP4", style="dim"),
            )
        qgrid.add_row(Text("[0]", style="dim cyan"), Text("Best available", style="dim"), Text("auto", style="dim"), Text("", style="dim"))
        reporter.info(Panel(qgrid, title="Supported MP4 qualities", border_style="cyan", title_align="left"))
        qpick = _ask_prompt(reporter, "[bold]Select video quality[/]", choices=choice_ids, default="1")
        if qpick == "0":
            return "mp4", qualities[0]
        return "mp4", qualities[int(qpick) - 1]

    return "mp4", qualities[0]


# ---------------------------------------------------------------------------
# 5d. Native TeraBox Share Resolver & Downloader (all mirrors + HLS preview)
# ---------------------------------------------------------------------------

TERABOX_HOSTS = (
    "terabox.com",
    "terabox.app",
    "1024tera.com",
    "1024terabox.com",
    "terafileshare.com",
    "teraboxapp.com",
    "teraboxlink.com",
    "terasharelink.com",
    "freeterabox.com",
    "nephobox.com",
    "mirrobox.com",
    "momerybox.com",
    "4funbox.com",
    "dubox.com",
    "tibibox.com",
    "teraboxurl.com",
    "teraboxshare.com",
)
_TERABOX_MIRROR_FALLBACKS = ("www.1024tera.com", "www.terabox.app", "www.terabox.com")


def is_terabox_url(raw: str) -> bool:
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        return False
    candidate = text if "://" in text else "https://" + text.lstrip("/")
    parsed = urlparse(candidate)
    host = (parsed.hostname or "").lower()
    if any(host == d or host.endswith("." + d) for d in TERABOX_HOSTS):
        return True
    if "/sharing/link" in (parsed.path or "") and "surl=" in (parsed.query or ""):
        return True
    return False


def _terabox_extract_surl(url: str) -> tuple:
    parsed = urlparse(url)
    qs = parse_qs(parsed.query)
    surl = (qs.get("surl") or [""])[0]
    pwd = (qs.get("pwd") or [""])[0]
    if not surl and "/s/" in (parsed.path or ""):
        surl = parsed.path.split("/s/", 1)[1].split("/")[0].split("?")[0]
    surl = surl.strip()
    shorturl_param = ("1" + surl) if (surl and not surl.startswith("1")) else surl
    surl_clean = surl[1:] if (surl.startswith("1") and len(surl) > 10) else surl
    return surl_clean, shorturl_param, pwd


def _terabox_scrape_js_token(html: str) -> str:
    for pat in (
        r'fn%28%22([0-9A-Fa-f]{32,})%22%29',
        r'fn\(["\']([0-9A-Fa-f]{32,})["\']\)',
        r'templateData[^}]*jsToken["\']?\s*[:=]\s*["\']([0-9A-Fa-f]{32,})["\']',
        r'jsToken["\']?\s*[:=]\s*["\']([0-9A-Fa-f]{32,})["\']',
    ):
        m = re.search(pat, html or "")
        if m:
            return m.group(1)
    return ""


def _terabox_format_err(errno, fallback: str = "") -> str:
    mapping = {
        -1: "TeraBox share link not found or deleted (errno=-1).",
        -3: "TeraBox share link expired, removed by the sharer, or contains 0 files (errno=-3).",
        -6: "TeraBox rejected session verification; refresh your TeraBox cookie or try again (errno=-6).",
        -9: "This TeraBox share is password-protected (errno=-9).",
        105: "TeraBox share link expired or unavailable (errno=105).",
        2: "TeraBox requires a logged-in 'ndus' cookie to download full original files (errno=2).",
        400141: "TeraBox session check failed; try again or supply an 'ndus' cookie (errno=400141).",
        400210: "TeraBox requested CAPTCHA/verify_v2 on this request; add an 'ndus' cookie (errno=400210).",
        400310: "TeraBox requires an 'ndus' cookie to unlock direct downloads (errno=400310).",
    }
    try:
        code = int(errno)
        if code in mapping:
            return mapping[code]
    except (TypeError, ValueError):
        pass
    return fallback or "TeraBox returned error code {0}.".format(errno)


def _terabox_open_session(raw_url: str, cookie_str: str = "", timeout: int = 20):
    """Open initial TeraBox share URL, follow redirects, collect cookies + jsToken."""
    jar = http.cookiejar.CookieJar()
    opener = build_opener(HTTPCookieProcessor(jar))
    base_hdrs = {
        "User-Agent": _WEB_USER_AGENT,
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language": "en-US,en;q=0.9",
    }
    if cookie_str:
        base_hdrs["Cookie"] = cookie_str

    def req_open(u: str, data: Optional[bytes] = None, extra: Optional[dict] = None):
        hdrs = dict(base_hdrs)
        if cookie_str:
            jar_kv = "; ".join("{0}={1}".format(c.name, c.value) for c in jar if c.name != "ndus")
            hdrs["Cookie"] = (cookie_str + ("; " + jar_kv if jar_kv else ""))
        if extra:
            hdrs.update(extra)
        req = Request(u, data=data, headers=hdrs, method="POST" if data is not None else "GET")
        return opener.open(req, timeout=timeout)

    with req_open(raw_url) as resp:
        final_url = resp.geturl() or raw_url
        html = resp.read(3 * 1024 * 1024).decode("utf-8", errors="replace")

    cookie_hdr = "; ".join("{0}={1}".format(c.name, c.value) for c in jar)
    if cookie_str and "ndus=" not in cookie_hdr:
        cookie_hdr = (cookie_str + ("; " + cookie_hdr if cookie_hdr else "")).strip("; ")
    return req_open, final_url, html, cookie_hdr


def _terabox_resolve_share_sync(raw_url: str, cookie_str: str = "", pwd: str = "") -> dict:
    """Resolve TeraBox share metadata + recursively list all files without external APIs."""
    req_open, final_url, html, cookie_hdr = _terabox_open_session(raw_url, cookie_str=cookie_str)
    parsed_final = urlparse(final_url)
    scheme = parsed_final.scheme or "https"
    resolved_host = parsed_final.netloc or urlparse(raw_url).netloc
    surl, shorturl_param, url_pwd = _terabox_extract_surl(final_url)
    if not surl:
        surl, shorturl_param, url_pwd2 = _terabox_extract_surl(raw_url)
        pwd = pwd or url_pwd2
    pwd = pwd or url_pwd
    if not surl:
        raise TMediaError("Could not extract TeraBox share ID (surl) from URL.")

    js_token = _terabox_scrape_js_token(html)
    hosts_to_try = []
    for h in (resolved_host,) + _TERABOX_MIRROR_FALLBACKS:
        if h and h not in hosts_to_try:
            hosts_to_try.append(h)

    api_host = resolved_host
    info_data = None
    last_err = None

    for candidate_host in hosts_to_try:
        base_root = "{0}://{1}".format(scheme, candidate_host)
        if pwd:
            try:
                v_q = urlencode({
                    "app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0",
                    "surl": surl, "pwd": pwd,
                })
                with req_open("{0}/share/verify?{1}".format(base_root, v_q), data=urlencode({"pwd": pwd}).encode("utf-8"), extra={"Referer": final_url}) as vr:
                    _ = vr.read()
            except Exception:
                pass

        info_q = urlencode({
            "app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0",
            "shorturl": shorturl_param or ("1" + surl), "root": "1",
            **({"jsToken": js_token} if js_token else {}),
        })
        try:
            with req_open("{0}/api/shorturlinfo?{1}".format(base_root, info_q), extra={"Referer": final_url, "Accept": "application/json, text/plain, */*"}) as ir:
                d = json.loads(ir.read().decode("utf-8", errors="replace"))
            errno = d.get("errno")
            if errno == 0 and (d.get("list") or []):
                info_data = d
                api_host = candidate_host
                break
            if errno in (-3, -1, 105, -9):
                last_err = errno
                if candidate_host == resolved_host:
                    break
            elif d.get("shareid") and d.get("uk"):
                # Fallback to /share/list directly when shorturlinfo omits list
                sl_q = urlencode({
                    "app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0",
                    "shorturl": surl, "root": "1", "num": "200",
                    **({"jsToken": js_token} if js_token else {}),
                })
                with req_open("{0}/share/list?{1}".format(base_root, sl_q), extra={"Referer": final_url}) as sr:
                    sd = json.loads(sr.read().decode("utf-8", errors="replace"))
                if sd.get("errno") == 0 and (sd.get("list") or []):
                    d["list"] = sd["list"]
                    info_data = d
                    api_host = candidate_host
                    break
            last_err = errno
        except Exception as exc:
            last_err = str(exc)

    if info_data is None:
        if last_err == -9:
            raise TMediaError(_terabox_format_err(-9), )
        raise TMediaError(_terabox_format_err(last_err, "Could not load TeraBox share ({0}).".format(last_err)))

    shareid = str(info_data.get("shareid") or "")
    uk = str(info_data.get("uk") or "")
    sign = str(info_data.get("sign") or "")
    ts = str(info_data.get("timestamp") or "")
    randsk = unquote(str(info_data.get("randsk") or ""))
    base_root = "{0}://{1}".format(scheme, api_host)

    # Recursively expand subdirectories (max 200 files, depth 5)
    files = []
    queue = [(item, 0) for item in (info_data.get("list") or [])]
    while queue and len(files) < 200:
        entry, lvl = queue.pop(0)
        is_dir = str(entry.get("isdir") or "0") == "1"
        if is_dir and lvl < 5:
            dir_path = str(entry.get("path") or "")
            if dir_path:
                dl_q = urlencode({
                    "app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0",
                    "shorturl": surl, "dir": dir_path, "root": "0", "page": "1", "num": "200",
                    "shareid": shareid, "uk": uk, "sign": sign, "timestamp": ts,
                    **({"jsToken": js_token} if js_token else {}),
                })
                try:
                    with req_open("{0}/share/list?{1}".format(base_root, dl_q), extra={"Referer": final_url}) as sr:
                        sd = json.loads(sr.read().decode("utf-8", errors="replace"))
                    for child in (sd.get("list") or []):
                        queue.append((child, lvl + 1))
                except Exception:
                    pass
            continue
        if not is_dir:
            files.append(entry)

    if not files:
        raise TMediaError("TeraBox share contains 0 downloadable files.")

    return {
        "scheme": scheme,
        "api_host": api_host,
        "final_url": final_url,
        "surl": surl,
        "shareid": shareid,
        "uk": uk,
        "sign": sign,
        "timestamp": ts,
        "randsk": randsk,
        "js_token": js_token,
        "cookie_hdr": cookie_hdr,
        "req_open": req_open,
        "files": files,
    }


def _terabox_mint_dlink_sync(share: dict, file_entry: dict) -> tuple:
    """Attempt to mint a direct CDN download URL for `file_entry`. Returns (dlink, errno)."""
    dlink = str(file_entry.get("dlink") or "").strip()
    if dlink:
        return dlink, 0

    custom_api = load_terabox_api()
    if custom_api:
        try:
            body = json.dumps({"url": share["final_url"], "fs_id": file_entry.get("fs_id")}).encode("utf-8")
            with urlopen(Request(custom_api + "/api/get-info", data=body, headers={"Content-Type": "application/json", "User-Agent": _WEB_USER_AGENT}), timeout=20) as r:
                rj = json.loads(r.read().decode("utf-8", errors="replace"))
            cand = rj.get("dlink") or rj.get("download_link") or ((rj.get("files") or [{}])[0].get("dlink") if isinstance(rj.get("files"), list) else "")
            if cand:
                return str(cand), 0
        except Exception:
            pass

    req_open = share["req_open"]
    base_root = "{0}://{1}".format(share["scheme"], share["api_host"])
    fs_id = str(file_entry.get("fs_id") or "")
    q = urlencode({
        "app_id": "250528",
        "web": "1",
        "channel": "dubox",
        "clienttype": "0",
        "jsToken": share.get("js_token") or "",
        "shareid": share["shareid"],
        "uk": share["uk"],
        "primaryid": share["shareid"],
        "sign": share["sign"],
        "timestamp": share["timestamp"],
        "fid_list": "[{0}]".format(fs_id),
        "extra": json.dumps({"sekey": share.get("randsk") or ""}),
    })
    try:
        with req_open(
            "{0}/share/download?{1}".format(base_root, q),
            extra={"Referer": share["final_url"], "X-Requested-With": "XMLHttpRequest"},
        ) as dr:
            dres = json.loads(dr.read().decode("utf-8", errors="replace"))
    except Exception as exc:
        return "", str(exc)

    errno = dres.get("errno")
    lst = dres.get("list") or []
    if lst and isinstance(lst[0], dict) and lst[0].get("dlink"):
        return str(lst[0]["dlink"]), 0
    if dres.get("dlink"):
        return str(dres["dlink"]), 0
    return "", errno


def _terabox_probe_streaming_sync(share: dict, file_entry: dict) -> list:
    """Probe available M3U8 streaming playlists for a TeraBox video. Returns [(label, height, playlist_text)]."""
    if str(file_entry.get("category") or "") != "1" and _url_ext(str(file_entry.get("server_filename") or "")) not in _VIDEO_EXTS:
        return []
    req_open = share["req_open"]
    base_root = "{0}://{1}".format(share["scheme"], share["api_host"])
    fs_id = str(file_entry.get("fs_id") or "")
    found = []
    for stype, height in (("M3U8_AUTO_1080", 1080), ("M3U8_AUTO_720", 720), ("M3U8_AUTO_480", 480), ("M3U8_AUTO_360", 360)):
        st_q = urlencode({
            "app_id": "250528",
            "web": "1",
            "channel": "dubox",
            "clienttype": "0",
            "jsToken": share.get("js_token") or "",
            "uk": share["uk"],
            "shareid": share["shareid"],
            "type": stype,
            "fid": fs_id,
            "sign": share["sign"],
            "timestamp": share["timestamp"],
        })
        try:
            with req_open("{0}/share/streaming?{1}".format(base_root, st_q), extra={"Referer": share["final_url"]}) as sr:
                txt = sr.read(512 * 1024).decode("utf-8", errors="replace")
            if "#EXTM3U" in txt and any(ln.strip().startswith("http") for ln in txt.splitlines()):
                found.append(("{0}p HLS preview".format(height), height, txt))
        except Exception:
            continue
    return found


async def _download_terabox_hls(
    share: dict,
    file_entry: dict,
    stream_label: str,
    m3u8_text: str,
    opts: Options,
    reporter,
    convert_mp3: bool = False,
) -> str:
    """Download TeraBox M3U8 MPEG-TS segments directly and remux to .mp4 / .mp3 when ffmpeg is available."""
    raw_name = str(file_entry.get("server_filename") or "terabox_video.mp4")
    stem = os.path.splitext(safe_filename(raw_name))[0]
    has_ffmpeg = bool(shutil.which("ffmpeg"))
    target_ext = ".mp3" if (convert_mp3 and has_ffmpeg) else (".mp4" if has_ffmpeg else ".ts")
    dest_name = safe_filename(stem + " (preview)" + target_ext)
    destination = (opts.output.resolve() / dest_name).resolve()
    if decide_existing(destination, opts, reporter) == "skip":
        reporter.say("[!] Skipped: '{0}' already exists".format(dest_name), "yellow")
        return "skipped"

    seg_urls = [ln.strip() for ln in m3u8_text.splitlines() if ln.strip().startswith(("http://", "https://"))]
    if not seg_urls:
        raise TMediaError("TeraBox streaming playlist returned 0 video segments.")

    ts_tmp = opts.output.resolve() / (".tmedia-tb-" + uuid.uuid4().hex + ".ts")
    pp_tmp = opts.output.resolve() / (".tmedia-tb-pp-" + uuid.uuid4().hex + target_ext)
    task = reporter.new_file(dest_name, None)

    def _fetch_segments():
        req_open = share["req_open"]
        total_bytes = 0
        with open(ts_tmp, "wb") as out:
            for su in seg_urls:
                with req_open(su, extra={"Referer": share["final_url"]}) as sr:
                    while True:
                        chunk = sr.read(65536)
                        if not chunk:
                            break
                        out.write(chunk)
                        total_bytes += len(chunk)
                        reporter.update(task, total_bytes)
            out.flush()
            os.fsync(out.fileno())
        return total_bytes

    try:
        dl_bytes = await _run_sync(_fetch_segments)
        if dl_bytes == 0 or not ts_tmp.exists():
            raise TMediaError("TeraBox preview stream returned 0 bytes.")

        final_src = ts_tmp
        if has_ffmpeg:
            ffmpeg_bin = shutil.which("ffmpeg")
            cmd = [ffmpeg_bin, "-y", "-loglevel", "error", "-i", str(ts_tmp)]
            if convert_mp3:
                cmd += ["-vn", "-c:a", "libmp3lame", "-q:a", "2", str(pp_tmp)]
            else:
                cmd += ["-c", "copy", "-movflags", "+faststart", str(pp_tmp)]
            proc = await _run_sync(subprocess.run, cmd, capture_output=True, text=True, check=False)
            if proc.returncode == 0 and pp_tmp.exists() and pp_tmp.stat().st_size > 0:
                final_src = pp_tmp
            elif not convert_mp3:
                # Retry remux with AAC bitstream filter if needed
                cmd2 = [ffmpeg_bin, "-y", "-loglevel", "error", "-i", str(ts_tmp), "-c", "copy", "-bsf:a", "aac_adtstoasc", "-movflags", "+faststart", str(pp_tmp)]
                proc2 = await _run_sync(subprocess.run, cmd2, capture_output=True, text=True, check=False)
                if proc2.returncode == 0 and pp_tmp.exists() and pp_tmp.stat().st_size > 0:
                    final_src = pp_tmp

        os.replace(str(final_src), str(destination))
        apply_metadata(destination, None)
    finally:
        ts_tmp.unlink(missing_ok=True)
        pp_tmp.unlink(missing_ok=True)
        reporter.finish_file(task)

    reporter.say("[+] Saved ({0}) -> {1}  ({2})".format(stream_label, destination, human_size(destination.stat().st_size)), "bold green")
    return "downloaded"


async def download_terabox_url(
    raw_url: str,
    opts: Options,
    reporter,
    resume_entry: Optional[dict] = None,
) -> str:
    """Resolve and download single or multi-file TeraBox / 1024tera / terafileshare URLs."""
    cookie_str = load_terabox_cookie(getattr(opts, "terabox_cookie", None))
    try:
        share = await _run_sync(_terabox_resolve_share_sync, raw_url, cookie_str)
    except TMediaError as exc:
        if "password-protected" in str(exc).lower() and opts.interactive and not opts.in_batch:
            pwd_val = _ask_prompt(reporter, "[bold]Enter TeraBox share password[/]", default="").strip()
            if not pwd_val:
                raise
            share = await _run_sync(_terabox_resolve_share_sync, raw_url, cookie_str, pwd_val)
        else:
            raise

    files = share["files"]
    if resume_entry and (resume_entry.get("terabox_meta") or {}).get("fs_id"):
        want_fs = str(resume_entry["terabox_meta"]["fs_id"])
        selected_files = [f for f in files if str(f.get("fs_id")) == want_fs] or [files[0]]
    elif len(files) > 1 and opts.interactive and not opts.in_batch:
        grid = Table.grid(padding=(0, 2))
        grid.add_row(Text("#", style="bold"), Text("FILENAME", style="bold"), Text("SIZE", style="bold"))
        shown = files[:50]
        for idx, fe in enumerate(shown, 1):
            sz_i = int(fe.get("size") or 0)
            grid.add_row(
                Text("[{0}]".format(idx), style="bold cyan"),
                Text(shorten(str(fe.get("server_filename") or "file"), 54), style="white"),
                Text(human_size(sz_i) if sz_i else "-", style="dim"),
            )
        reporter.info(Panel(grid, title="TeraBox Share ({0} file{1})".format(len(files), "" if len(files) == 1 else "s"), border_style="cyan", title_align="left"))
        raw_pick = _ask_prompt(reporter, "[bold]Pick file # (e.g. 1, 1-3, or 'all')[/]", default="all" if len(files) <= 5 else "1").strip()
        if raw_pick.lower() == "all":
            selected_files = shown
        else:
            idxs = _parse_index_selection(raw_pick, len(shown))
            selected_files = [shown[i - 1] for i in idxs] if idxs else [shown[0]]
    else:
        selected_files = [files[0]] if len(files) == 1 else files[:50]

    can_prompt = (not opts.in_batch) and (opts.interactive or sys.stdin.isatty())
    last_status = "downloaded"

    for fentry in selected_files:
        fname = safe_filename(str(fentry.get("server_filename") or "terabox_file"))
        sz_bytes = int(fentry.get("size") or 0) or None
        is_video = str(fentry.get("category") or "") == "1" or _url_ext(fname) in _VIDEO_EXTS
        dur_sec = int(fentry.get("duration") or 0)
        w_px, h_px = fentry.get("width"), fentry.get("height")

        dlink, dl_errno = await _run_sync(_terabox_mint_dlink_sync, share, fentry)

        if not dlink and can_prompt and not getattr(opts, "terabox_preview", False):
            streams = await _run_sync(_terabox_probe_streaming_sync, share, fentry) if is_video else []
            info_txt = Text()
            info_txt.append("  File: ", style="dim")
            info_txt.append(fname + "\n", style="bold white")
            details = []
            if sz_bytes:
                details.append(human_size(sz_bytes))
            if w_px and h_px:
                details.append("{0}x{1}".format(w_px, h_px))
            if dur_sec > 0:
                details.append(_format_duration(dur_sec))
            info_txt.append("  Info: ", style="dim")
            info_txt.append((" · ".join(details) if details else "TeraBox file") + "\n\n", style="white")
            info_txt.append("  TeraBox requires a logged-in 'ndus' cookie for full original file downloads.\n", style="yellow")
            info_txt.append("  [1] ", style="bold cyan")
            info_txt.append("Paste TeraBox 'ndus' cookie for FULL {0} download (saved once)\n".format(human_size(sz_bytes) if sz_bytes else "file"), style="white")
            valid_picks = ["0", "1"]
            if streams:
                info_txt.append("  [2] ", style="bold cyan")
                info_txt.append("Download 30s video preview stream ({0} — no cookie needed)\n".format(streams[0][0]), style="white")
                valid_picks.append("2")
            info_txt.append("  [0] ", style="dim cyan")
            info_txt.append("Cancel\n", style="dim")
            reporter.info(Panel(info_txt, title="TeraBox File Detected", border_style="yellow", title_align="left"))

            pick = _ask_prompt(reporter, "[bold]Choose TeraBox option[/]", choices=valid_picks, default="1" if not streams else "2")
            if pick == "0":
                return "skipped"
            if pick == "1":
                reporter.say("[i] In your browser (logged into terabox.com / 1024tera.com): F12 -> Application -> Cookies -> copy 'ndus' value.", "dim")
                raw_ck = _ask_prompt(reporter, "[bold cyan]Paste TeraBox 'ndus' cookie[/]", default="").strip()
                if not raw_ck:
                    raise TMediaError(_terabox_format_err(dl_errno))
                saved_ck = save_terabox_cookie(raw_ck)
                reporter.say("[+] TeraBox cookie saved for future downloads ({0}).".format(CONFIG_FILE), "bold green")
                share = await _run_sync(_terabox_resolve_share_sync, raw_url, saved_ck)
                match_f = next((x for x in share["files"] if str(x.get("fs_id")) == str(fentry.get("fs_id"))), share["files"][0])
                fentry = match_f
                dlink, dl_errno = await _run_sync(_terabox_mint_dlink_sync, share, fentry)
            elif pick == "2" and streams:
                want_mp3 = (opts.media_choice == "mp3")
                last_status = await _download_terabox_hls(share, fentry, streams[0][0], streams[0][2], opts, reporter, convert_mp3=want_mp3)
                continue

        if not dlink:
            if getattr(opts, "terabox_preview", False) and is_video:
                streams = await _run_sync(_terabox_probe_streaming_sync, share, fentry)
                if streams:
                    last_status = await _download_terabox_hls(
                        share, fentry, streams[0][0], streams[0][2], opts, reporter,
                        convert_mp3=(opts.media_choice == "mp3"),
                    )
                    continue
            raise TMediaError(
                "TeraBox file found: '{0}' ({1}). {2} Use --terabox-cookie \"ndus=VALUE\" (saved once){3}".format(
                    fname,
                    human_size(sz_bytes) if sz_bytes else "unknown size",
                    _terabox_format_err(dl_errno),
                    " or --terabox-preview for a 30s video preview." if is_video else ".",
                )
            )

        cdn_headers = {
            "Referer": share["final_url"],
            "Cookie": share.get("cookie_hdr") or cookie_str or "",
        }
        cdn_probe = await _run_sync(probe_http_url, dlink, 20, cdn_headers)
        probe_obj = WebProbe(
            url=dlink,
            final_url=(cdn_probe.final_url if cdn_probe else dlink),
            content_type=(cdn_probe.content_type if (cdn_probe and cdn_probe.content_type) else ("video/mp4" if is_video else "application/octet-stream")),
            content_length=(cdn_probe.content_length if (cdn_probe and cdn_probe.content_length) else sz_bytes),
            disposition_name=fname,
            status=200,
            extra_headers=cdn_headers,
            terabox_meta={"fs_id": str(fentry.get("fs_id") or ""), "surl": share["surl"]},
        )

        convert_mp3 = False
        transcode_h = None
        if is_video and (opts.media_choice or (can_prompt and opts.media_choice is None)):
            has_ffmpeg = bool(shutil.which("ffmpeg"))
            fake_info = {
                "title": os.path.splitext(fname)[0],
                "extractor_key": "TeraBox",
                "duration": dur_sec,
                "ext": "mp4",
                "formats": ([{"height": int(h_px), "vcodec": "avc1", "acodec": "mp4a", "filesize": sz_bytes}] if h_px else []),
            }
            _, _, quals = summarize_ytdlp_formats(fake_info, has_ffmpeg=has_ffmpeg, probe=probe_obj)
            mode, chosen_q = _choose_video_format_and_quality(fake_info, True, True, quals, opts, reporter)
            convert_mp3 = (mode == "mp3")
            transcode_h = chosen_q.transcode_height if chosen_q else None

        last_status = await download_http_file(
            probe_obj, opts, reporter,
            convert_mp3=convert_mp3,
            transcode_height=transcode_h,
            original_url=raw_url,
            resume_entry=resume_entry,
        )

    return last_status


# ---------------------------------------------------------------------------
# 5e. Native MEGA.nz / MEGA.co.nz Engine (AES-128-CTR + seekable Range resume)
# ---------------------------------------------------------------------------

MEGA_HOSTS = ("mega.nz", "mega.co.nz")
_MEGA_API_ENDPOINTS = ("https://g.api.mega.co.nz/cs", "https://eu.api.mega.co.nz/cs")

_MEGA_ERR_MESSAGES = {
    -2: "Invalid MEGA link or arguments (-2).",
    -3: "MEGA servers are temporarily congested (-3). Please retry.",
    -6: "MEGA rate/request limit reached (-6). Try again shortly.",
    -9: "MEGA file or folder was not found or has been deleted (-9).",
    -11: "MEGA access denied (-11).",
    -14: "Invalid MEGA decryption key (-14). Make sure the full link including '#...' was copied.",
    -16: "MEGA file was removed or blocked (DMCA / Terms, -16).",
    -17: "MEGA free transfer quota exceeded (-17). Resume later or switch IP/VPN.",
    -18: "MEGA resource temporarily unavailable (-18). Try again shortly.",
}


def _mega_aes_backend_label() -> str:
    try:
        import Cryptodome.Cipher.AES  # noqa: F401
        return "pycryptodomex (C accelerated)"
    except Exception:
        pass
    try:
        import Crypto.Cipher.AES  # noqa: F401
        return "pycryptodome (C accelerated)"
    except Exception:
        pass
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher  # noqa: F401
        return "cryptography (C accelerated)"
    except Exception:
        pass
    try:
        import pyaes  # noqa: F401
        return "pyaes (pure-Python fallback — install pycryptodomex for 400+ MB/s)"
    except Exception:
        return "missing (pip install pycryptodomex or pyaes)"


def _mega_b64_decode(s: str) -> bytes:
    cleaned = re.sub(r"\s+", "", s or "").replace("-", "+").replace("_", "/")
    rem = len(cleaned) % 4
    if rem:
        cleaned += "=" * (4 - rem)
    try:
        return base64.b64decode(cleaned)
    except Exception as exc:
        raise TMediaError("Invalid base64 key or payload in MEGA link ({0}).".format(exc))


def _mega_aes_ecb_decrypt(key: bytes, data: bytes) -> bytes:
    if len(data) % 16:
        data = data + b"\x00" * (16 - (len(data) % 16))
    try:
        from Cryptodome.Cipher import AES
        return AES.new(key, AES.MODE_ECB).decrypt(data)
    except ImportError:
        pass
    try:
        from Crypto.Cipher import AES
        return AES.new(key, AES.MODE_ECB).decrypt(data)
    except ImportError:
        pass
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        dec = Cipher(algorithms.AES(key), modes.ECB()).decryptor()
        return dec.update(data) + dec.finalize()
    except ImportError:
        pass
    try:
        import pyaes
        ecb = pyaes.AESModeOfOperationECB(key)
        return b"".join(ecb.decrypt(data[i:i + 16]) for i in range(0, len(data), 16))
    except ImportError as exc:
        raise TMediaError("No AES library installed to decrypt MEGA link. Install pycryptodomex or pyaes.") from exc


def _mega_aes_cbc_decrypt(key: bytes, data: bytes, iv: bytes = b"\x00" * 16) -> bytes:
    if len(data) % 16:
        data = data + b"\x00" * (16 - (len(data) % 16))
    try:
        from Cryptodome.Cipher import AES
        return AES.new(key, AES.MODE_CBC, iv).decrypt(data)
    except ImportError:
        pass
    try:
        from Crypto.Cipher import AES
        return AES.new(key, AES.MODE_CBC, iv).decrypt(data)
    except ImportError:
        pass
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        dec = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
        return dec.update(data) + dec.finalize()
    except ImportError:
        pass
    try:
        import pyaes
        cbc = pyaes.AESModeOfOperationCBC(key, iv=iv)
        return b"".join(cbc.decrypt(data[i:i + 16]) for i in range(0, len(data), 16))
    except ImportError as exc:
        raise TMediaError("No AES library installed to decrypt MEGA link. Install pycryptodomex or pyaes.") from exc


def _mega_make_ctr_decryptor(key: bytes, iv_prefix: bytes, block_offset: int = 0):
    """Return a stateful chunk-decrypt callable positioned at 16-byte block `block_offset`."""
    ctr_bytes = iv_prefix + struct.pack(">Q", block_offset)
    init_val = int.from_bytes(ctr_bytes, "big")
    try:
        from Cryptodome.Cipher import AES
        from Cryptodome.Util import Counter
        return AES.new(key, AES.MODE_CTR, counter=Counter.new(128, initial_value=init_val)).decrypt
    except ImportError:
        pass
    try:
        from Crypto.Cipher import AES
        from Crypto.Util import Counter
        return AES.new(key, AES.MODE_CTR, counter=Counter.new(128, initial_value=init_val)).decrypt
    except ImportError:
        pass
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        return Cipher(algorithms.AES(key), modes.CTR(ctr_bytes)).decryptor().update
    except ImportError:
        pass
    try:
        import pyaes
        aes = pyaes.AESModeOfOperationCTR(key, counter=pyaes.Counter(initial_value=init_val))
        return aes.decrypt
    except ImportError as exc:
        raise TMediaError("No AES library installed to decrypt MEGA file. Install pycryptodomex or pyaes.") from exc


def _mega_unpack_file_key(raw_key: bytes) -> tuple:
    """Return `(aes_key_16, iv_prefix_8, meta_mac_8)` from a 32-byte (or 16-byte) MEGA file key."""
    if len(raw_key) == 32:
        a32 = struct.unpack(">8I", raw_key)
        aes_key = struct.pack(">4I", a32[0] ^ a32[4], a32[1] ^ a32[5], a32[2] ^ a32[6], a32[3] ^ a32[7])
        iv_prefix = struct.pack(">2I", a32[4], a32[5])
        meta_mac = struct.pack(">2I", a32[6], a32[7])
        return aes_key, iv_prefix, meta_mac
    if len(raw_key) == 16:
        return raw_key, b"\x00" * 8, b""
    raise TMediaError("Unexpected MEGA key length ({0} bytes). Copy the full MEGA link.".format(len(raw_key)))


def _mega_decrypt_attrs(aes_key: bytes, at_b64: str) -> dict:
    raw = _mega_b64_decode(at_b64)
    plain = _mega_aes_cbc_decrypt(aes_key, raw, b"\x00" * 16)
    if not plain.startswith(b"MEGA"):
        raise TMediaError("Invalid MEGA decryption key — '#key' in the URL does not match this file.")
    payload = plain[4:].rstrip(b"\x00").decode("utf-8", errors="replace")
    try:
        data = json.loads(payload)
        return data if isinstance(data, dict) else {}
    except Exception:
        m = re.search(r'"n"\s*:\s*"([^"]+)"', payload)
        return {"n": m.group(1)} if m else {}


def is_mega_url(raw: str) -> bool:
    if not raw or "://" not in raw:
        return False
    host = (urlparse(raw).hostname or "").lower()
    return any(host == d or host.endswith("." + d) for d in MEGA_HOSTS)


def _mega_parse_url(raw_url: str) -> dict:
    parsed = urlparse(raw_url)
    path = parsed.path or ""
    frag = parsed.fragment or ""

    # Legacy formats: /#!ID!KEY or /#F!FID!FKEY[!NODE]
    if frag.startswith("F!"):
        parts = [p for p in frag[2:].split("!") if p]
        if len(parts) >= 3:
            return {"kind": "folder_file", "id": parts[0], "key": parts[1], "node_id": parts[2]}
        if len(parts) >= 2:
            return {"kind": "folder", "id": parts[0], "key": parts[1], "node_id": None}
        raise TMediaError("MEGA folder link is missing its decryption key after '!'.")

    if frag.startswith("!"):
        parts = [p for p in frag[1:].split("!") if p]
        if len(parts) >= 2:
            return {"kind": "file", "id": parts[0], "key": parts[1], "node_id": None}
        raise TMediaError("MEGA file link is missing its decryption key after '!'.")

    m_file = re.match(r"^/(?:file|embed)/([A-Za-z0-9_-]{4,})(?:/([A-Za-z0-9_-]+))?/?$", path)
    if m_file:
        key_part = frag.split("/", 1)[0].split("!", 1)[0] or (m_file.group(2) or "")
        if not key_part:
            raise TMediaError("MEGA link is missing the '#decryption-key' fragment. Copy the full URL including '#...'.")
        return {"kind": "file", "id": m_file.group(1), "key": key_part, "node_id": None}

    m_folder = re.match(r"^/folder/([A-Za-z0-9_-]{4,})/?$", path)
    if m_folder:
        m_sub = re.match(r"^([A-Za-z0-9_-]+)/file/([A-Za-z0-9_-]{4,})/?$", frag)
        if m_sub:
            return {"kind": "folder_file", "id": m_folder.group(1), "key": m_sub.group(1), "node_id": m_sub.group(2)}
        key_part = frag.split("/", 1)[0]
        if not key_part:
            raise TMediaError("MEGA folder link is missing the '#decryption-key' fragment.")
        return {"kind": "folder", "id": m_folder.group(1), "key": key_part, "node_id": None}

    raise TMediaError("Unrecognized MEGA URL format. Expected https://mega.nz/file/<ID>#<KEY> or /folder/<ID>#<KEY>.")


def _mega_format_err(code, fallback: str = "") -> str:
    try:
        ci = int(code)
        if ci in _MEGA_ERR_MESSAGES:
            return _MEGA_ERR_MESSAGES[ci]
    except Exception:
        pass
    return fallback or "MEGA API error ({0}).".format(code)


def _mega_api_post(payload: list, folder_id: Optional[str] = None, timeout: int = 20):
    body = json.dumps(payload).encode("utf-8")
    qs = "id=1" + ("&n={0}".format(folder_id) if folder_id else "")
    last_exc = None
    for endpoint in _MEGA_API_ENDPOINTS:
        for attempt in range(3):
            req = Request(
                endpoint + "?" + qs,
                data=body,
                headers={
                    "Content-Type": "application/json",
                    "User-Agent": _WEB_USER_AGENT,
                    "Accept": "application/json",
                    "Connection": "close",
                },
                method="POST",
            )
            try:
                with build_opener().open(req, timeout=timeout) as resp:
                    parsed = json.loads(resp.read().decode("utf-8", errors="replace"))
            except HTTPError as exc:
                last_exc = exc
                if exc.code == 402:
                    raise TMediaError(_mega_format_err(-17)) from exc
                if exc.code in {429, 500, 502, 503, 504} and attempt < 2:
                    time.sleep(1.0 + attempt)
                    continue
                break
            except Exception as exc:
                last_exc = exc
                if attempt < 2:
                    time.sleep(0.5)
                    continue
                break

            if isinstance(parsed, int):
                if parsed == -3 and attempt < 2:
                    time.sleep(1.0 + attempt)
                    continue
                raise TMediaError(_mega_format_err(parsed))
            if isinstance(parsed, list) and parsed:
                first = parsed[0]
                if isinstance(first, int):
                    if first == -3 and attempt < 2:
                        time.sleep(1.0 + attempt)
                        continue
                    raise TMediaError(_mega_format_err(first))
                if isinstance(first, dict) and isinstance(first.get("e"), int):
                    raise TMediaError(_mega_format_err(first["e"]))
                return first
            raise TMediaError("Unexpected empty response from MEGA API.")
    raise TMediaError("Could not contact MEGA servers: {0}".format(humanize_error(last_exc) if last_exc else "network timeout"))


def _mega_resolve_sync(raw_url: str) -> dict:
    spec = _mega_parse_url(raw_url)
    raw_key = _mega_b64_decode(spec["key"])

    if spec["kind"] == "file":
        meta = _mega_api_post([{"a": "g", "g": 1, "p": spec["id"], "ssl": 2}])
        aes_key, iv_prefix, meta_mac = _mega_unpack_file_key(raw_key)
        attrs = _mega_decrypt_attrs(aes_key, str(meta.get("at") or ""))
        fname = safe_filename(str(attrs.get("n") or ("mega_" + spec["id"])))
        size_b = int(meta.get("s") or 0)
        dl_url = str(meta.get("g") or "")
        if not dl_url:
            raise TMediaError("MEGA did not return a download URL for this file (temporary unavailable or quota reached).")
        return {
            "kind": "file",
            "folder_id": None,
            "files": [{
                "node_id": spec["id"],
                "folder_id": None,
                "filename": fname,
                "rel_path": fname,
                "size": size_b,
                "aes_key": aes_key,
                "iv_prefix": iv_prefix,
                "meta_mac": meta_mac,
                "dl_url": dl_url,
                "source_url": raw_url,
            }],
        }

    # Folder or single node inside folder
    if len(raw_key) != 16:
        raise TMediaError("Invalid MEGA folder decryption key length (expected 16 bytes).")
    tree = _mega_api_post([{"a": "f", "c": 1, "r": 1, "ca": 1}], folder_id=spec["id"])
    raw_nodes = tree.get("f") or []
    if not raw_nodes:
        raise TMediaError("MEGA folder is empty or unavailable.")

    node_map = {}
    decrypted_meta = {}
    for nd in raw_nodes:
        nid = str(nd.get("h") or "")
        if not nid:
            continue
        node_map[nid] = nd
        k_field = str(nd.get("k") or "")
        plain_key = None
        for part in k_field.split("/"):
            if ":" in part:
                _, enc_b64 = part.split(":", 1)
                try:
                    plain_key = _mega_aes_ecb_decrypt(raw_key, _mega_b64_decode(enc_b64))
                    break
                except Exception:
                    continue
        if plain_key is None:
            continue
        ntype = int(nd.get("t") or 0)
        try:
            if ntype == 0:
                akey, iv_p, mmac = _mega_unpack_file_key(plain_key)
                attrs = _mega_decrypt_attrs(akey, str(nd.get("a") or ""))
                decrypted_meta[nid] = {"type": 0, "aes_key": akey, "iv_prefix": iv_p, "meta_mac": mmac, "name": str(attrs.get("n") or nid)}
            elif ntype == 1:
                attrs = _mega_decrypt_attrs(plain_key[:16], str(nd.get("a") or ""))
                decrypted_meta[nid] = {"type": 1, "name": str(attrs.get("n") or nid)}
        except TMediaError:
            continue

    def _rel_path(nid: str) -> str:
        segs = []
        cur = nid
        seen = set()
        while cur and cur in node_map and cur not in seen:
            seen.add(cur)
            dm = decrypted_meta.get(cur)
            if dm and dm.get("name"):
                segs.append(dm["name"])
            cur = str(node_map[cur].get("p") or "")
        return "/".join(reversed(segs))

    files_out = []
    for nd in raw_nodes:
        nid = str(nd.get("h") or "")
        dm = decrypted_meta.get(nid)
        if not dm or dm["type"] != 0:
            continue
        if spec["node_id"] and nid != spec["node_id"]:
            continue
        fname = safe_filename(dm["name"])
        rel = _rel_path(nid) or fname
        file_url = "https://mega.nz/folder/{0}#{1}/file/{2}".format(spec["id"], spec["key"], nid)
        files_out.append({
            "node_id": nid,
            "folder_id": spec["id"],
            "filename": fname,
            "rel_path": rel,
            "size": int(nd.get("s") or 0),
            "aes_key": dm["aes_key"],
            "iv_prefix": dm["iv_prefix"],
            "meta_mac": dm["meta_mac"],
            "dl_url": None,
            "source_url": file_url,
        })

    if not files_out:
        if spec["node_id"]:
            raise TMediaError("Requested file inside MEGA folder was not found or could not be decrypted.")
        raise TMediaError("No decryptable files found inside this MEGA folder.")

    return {"kind": spec["kind"], "folder_id": spec["id"], "files": files_out}


def _mega_mint_node_url_sync(folder_id: str, node_id: str) -> str:
    meta = _mega_api_post([{"a": "g", "g": 1, "n": node_id, "ssl": 2}], folder_id=folder_id)
    dl_url = str(meta.get("g") or "")
    if not dl_url:
        raise TMediaError("MEGA did not return a download URL for folder item '{0}'.".format(node_id))
    return dl_url


async def _download_mega_file(
    item: dict,
    opts: Options,
    reporter,
    convert_mp3: bool = False,
    transcode_height: Optional[int] = None,
    resume_entry: Optional[dict] = None,
) -> str:
    """Stream-download and AES-128-CTR decrypt a MEGA file with 16-byte aligned Range resume."""
    filename = safe_filename(str((resume_entry or {}).get("filename") or item["filename"]))
    opts.output.mkdir(parents=True, exist_ok=True)
    if resume_entry and resume_entry.get("destination"):
        destination = Path(resume_entry["destination"]).resolve()
    else:
        target_name = filename
        if convert_mp3 and not target_name.lower().endswith(".mp3"):
            target_name = os.path.splitext(target_name)[0] + ".mp3"
        elif transcode_height and _url_ext(target_name) != ".mp4":
            target_name = os.path.splitext(target_name)[0] + ".mp4"
        destination = (opts.output / target_name).resolve()
    expected_parent = Path(resume_entry["output_dir"]).resolve() if (resume_entry and resume_entry.get("output_dir")) else opts.output.resolve()
    if destination.parent != expected_parent:
        raise TMediaError("Refusing to write outside the download directory (unsafe filename).")
    destination.parent.mkdir(parents=True, exist_ok=True)
    if decide_existing(destination, opts, reporter) == "skip":
        reporter.say("[!] Skipped: '{0}' already exists in {1}".format(filename, destination.parent), "yellow")
        return "skipped"

    mode_tag = "mp3" if convert_mp3 else ("{0}p".format(transcode_height) if transcode_height else "file")
    job_id = (resume_entry or {}).get("id") or _incomplete_job_id("mega_http", destination, mode_tag)
    existing_rec = resume_entry or _get_incomplete_entry(job_id)

    raw_part = (
        Path(existing_rec["part_path"])
        if (existing_rec and existing_rec.get("part_path"))
        else (destination.parent / (".tmedia-" + job_id + ".part"))
    )
    proc_part = destination.parent / (".tmedia-pp-" + job_id + (".mp3" if convert_mp3 else ".mp4"))
    existing_bytes = raw_part.stat().st_size if raw_part.is_file() else 0
    total_size = int(item.get("size") or (existing_rec or {}).get("total_bytes") or 0) or None

    dl_url = item.get("dl_url")
    if not dl_url and item.get("folder_id"):
        dl_url = await _run_sync(_mega_mint_node_url_sync, item["folder_id"], item["node_id"])
    if not dl_url:
        raise TMediaError("MEGA did not provide a download URL for '{0}'.".format(filename))

    if opts.interactive:
        grid = Table.grid(padding=(0, 2))
        grid.add_row(Text("Filename", style="dim"), Text(filename, style="bold white"))
        grid.add_row(Text("Size", style="dim"), Text(human_size(total_size), style="white"))
        if existing_bytes > 0:
            aligned_disp = (existing_bytes // 16) * 16
            grid.add_row(Text("Resuming from", style="dim"), Text(human_size(aligned_disp), style="bold green"))
        grid.add_row(Text("Decrypt", style="dim"), Text("AES-128-CTR · " + _mega_aes_backend_label(), style="cyan"))
        grid.add_row(Text("Source", style="dim"), Text(shorten(item["source_url"], 64), style="dim"))
        grid.add_row(Text("Save to", style="dim"), Text(str(destination), style="cyan"))
        reporter.info(Panel(grid, title="MEGA File Found", border_style="cyan", title_align="left"))

    base_record = {
        "id": job_id,
        "kind": "mega_http",
        "source_url": item["source_url"],
        "final_url": dl_url,
        "title": filename,
        "filename": filename,
        "destination": str(destination),
        "output_dir": str(destination.parent),
        "part_path": str(raw_part),
        "mode": mode_tag,
        "quality_label": mode_tag.upper(),
        "convert_mp3": bool(convert_mp3),
        "transcode_height": transcode_height,
        "content_type": "application/octet-stream",
        "mega_meta": {"node_id": item["node_id"], "folder_id": item.get("folder_id")},
        "downloaded_bytes": existing_bytes,
        "total_bytes": total_size,
        "started_at": (existing_rec or {}).get("started_at") or _now_local_str(),
        "updated_at": _now_local_str(),
        "reason": "Interrupted while decrypting/downloading (power loss / crash / stop)",
    }
    _upsert_incomplete(base_record)

    task = reporter.new_file(filename, total_size)
    if existing_bytes > 0:
        reporter.update(task, existing_bytes)
    loop = asyncio.get_running_loop()
    state_track = {"received": existing_bytes, "total": total_size, "last_flush": time.monotonic()}

    def _set_mega_progress(completed: int, total: Optional[int]) -> None:
        if total and total > 0:
            reporter.progress.update(task, total=total, completed=completed)
        else:
            reporter.update(task, completed)

    def _stream_mega_sync():
        cur_bytes = raw_part.stat().st_size if raw_part.is_file() else 0
        if total_size and cur_bytes == total_size and cur_bytes > 0:
            state_track["received"] = cur_bytes
            state_track["total"] = total_size
            return cur_bytes, total_size
        if total_size and cur_bytes > total_size:
            cur_bytes = 0

        aligned_start = (cur_bytes // 16) * 16
        opener = _make_http_opener()
        headers = {"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}
        if aligned_start > 0:
            headers["Range"] = "bytes={0}-".format(aligned_start)
        req = Request(dl_url, headers=headers, method="GET")

        try:
            resp = opener.open(req, timeout=30)
        except HTTPError as http_exc:
            if http_exc.code == 509:
                raise TMediaError(
                    "MEGA free transfer quota exceeded (HTTP 509) at {0}/{1}. Resume later with 'tmedia --resume' or switch IP/VPN.".format(
                        human_size(aligned_start), human_size(total_size)
                    )
                ) from http_exc
            if http_exc.code == 416 and aligned_start > 0:
                cr = http_exc.headers.get("Content-Range") or ""
                if "/" in cr and cr.rsplit("/", 1)[1].strip().isdigit():
                    tot_r = int(cr.rsplit("/", 1)[1].strip())
                    if tot_r == cur_bytes:
                        return cur_bytes, tot_r
                aligned_start = 0
                req = Request(dl_url, headers={"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}, method="GET")
                resp = opener.open(req, timeout=30)
            else:
                raise

        with resp:
            status = getattr(resp, "status", 200)
            cr = resp.headers.get("Content-Range") or ""
            total_hdr = resp.headers.get("Content-Length")
            content_len = int(total_hdr) if (total_hdr and total_hdr.strip().isdigit()) else None

            if aligned_start > 0 and status == 206:
                received = aligned_start
                if "/" in cr and cr.rsplit("/", 1)[1].strip().isdigit():
                    expected_tot = int(cr.rsplit("/", 1)[1].strip())
                elif content_len is not None:
                    expected_tot = aligned_start + content_len
                else:
                    expected_tot = total_size
                flags = os.O_CREAT | os.O_WRONLY
            else:
                aligned_start = 0
                received = 0
                expected_tot = content_len or total_size
                flags = os.O_CREAT | os.O_WRONLY | os.O_TRUNC

            ctr_decrypt = _mega_make_ctr_decryptor(item["aes_key"], item["iv_prefix"], aligned_start // 16)
            state_track["received"] = received
            state_track["total"] = expected_tot
            base_record["total_bytes"] = expected_tot
            base_record["downloaded_bytes"] = received
            base_record["updated_at"] = _now_local_str()
            _upsert_incomplete(base_record)

            fd = os.open(str(raw_part), flags, 0o600)
            try:
                if aligned_start > 0 and status == 206:
                    os.ftruncate(fd, aligned_start)
                    os.lseek(fd, aligned_start, os.SEEK_SET)
                while True:
                    enc_chunk = resp.read(256 * 1024)
                    if not enc_chunk:
                        break
                    plain_chunk = ctr_decrypt(enc_chunk)
                    os.write(fd, plain_chunk)
                    received += len(plain_chunk)
                    state_track["received"] = received
                    state_track["total"] = expected_tot
                    try:
                        loop.call_soon_threadsafe(_set_mega_progress, received, expected_tot)
                    except RuntimeError:
                        pass
                    now_m = time.monotonic()
                    if now_m - state_track["last_flush"] >= 1.0:
                        state_track["last_flush"] = now_m
                        base_record["downloaded_bytes"] = received
                        base_record["total_bytes"] = expected_tot
                        base_record["updated_at"] = _now_local_str()
                        _upsert_incomplete(base_record)
                os.fsync(fd)
            finally:
                os.close(fd)
        return received, expected_tot

    completed_ok = False
    try:
        received, expected = await _run_sync(_stream_mega_sync)
        if not raw_part.exists() or received == 0:
            raise TMediaError("MEGA returned an empty stream for {0}.".format(filename))
        if expected and received != expected:
            raise TMediaError(
                "Incomplete MEGA download ({0} of {1}). Saved in Incomplete list for exact CTR resume.".format(
                    human_size(received), human_size(expected)
                )
            )

        final_temp = raw_part
        if convert_mp3 or transcode_height:
            ffmpeg_bin = shutil.which("ffmpeg")
            if ffmpeg_bin:
                reporter.say(
                    "[*] Converting with ffmpeg ({0})…".format("MP3 audio" if convert_mp3 else "{0}p MP4".format(transcode_height)),
                    "dim cyan",
                )
                cmd = [ffmpeg_bin, "-y", "-loglevel", "error", "-i", str(raw_part)]
                if convert_mp3:
                    cmd += ["-vn", "-c:a", "libmp3lame", "-q:a", "2", str(proc_part)]
                else:
                    cmd += [
                        "-vf", "scale=-2:{0}".format(transcode_height),
                        "-c:v", "libx264", "-preset", "fast", "-crf", "23",
                        "-c:a", "aac", "-movflags", "+faststart", str(proc_part),
                    ]
                proc = await _run_sync(subprocess.run, cmd, capture_output=True, text=True, check=False)
                if proc.returncode == 0 and proc_part.exists() and proc_part.stat().st_size > 0:
                    final_temp = proc_part
                elif convert_mp3:
                    raise TMediaError("ffmpeg could not convert this MEGA video to MP3.")

        os.replace(str(final_temp), str(destination))
        apply_metadata(destination, None)
        completed_ok = True
    except BaseException as exc:
        base_record["downloaded_bytes"] = raw_part.stat().st_size if raw_part.is_file() else state_track["received"]
        base_record["total_bytes"] = state_track["total"]
        base_record["updated_at"] = _now_local_str()
        base_record["reason"] = humanize_error(exc)
        _upsert_incomplete(base_record)
        raise
    finally:
        if completed_ok:
            _remove_incomplete(job_id)
            for p_tmp in (raw_part, proc_part):
                try:
                    if p_tmp.exists():
                        p_tmp.unlink()
                except OSError:
                    pass
        reporter.finish_file(task)

    reporter.say("[+] Saved & decrypted -> {0}  ({1})".format(destination, human_size(destination.stat().st_size)), "bold green")
    return "downloaded"


async def download_mega_url(
    raw_url: str,
    opts: Options,
    reporter,
    resume_entry: Optional[dict] = None,
) -> str:
    """Resolve, decrypt and download single or multi-file MEGA.nz links."""
    resolved = await _run_sync(_mega_resolve_sync, raw_url)
    files = resolved["files"]

    if resume_entry and (resume_entry.get("mega_meta") or {}).get("node_id"):
        want_id = str(resume_entry["mega_meta"]["node_id"])
        selected = [f for f in files if f["node_id"] == want_id] or [files[0]]
    elif len(files) > 1 and opts.interactive and not opts.in_batch:
        grid = Table.grid(padding=(0, 2))
        grid.add_row(Text("#", style="bold"), Text("FILE / PATH", style="bold"), Text("SIZE", style="bold"))
        shown = files[:50]
        for idx, mf in enumerate(shown, 1):
            grid.add_row(
                Text("[{0}]".format(idx), style="bold cyan"),
                Text(shorten(str(mf["rel_path"]), 54), style="white"),
                Text(human_size(mf["size"]) if mf["size"] else "-", style="dim"),
            )
        reporter.info(Panel(grid, title="MEGA Folder ({0} file{1})".format(len(files), "" if len(files) == 1 else "s"), border_style="cyan", title_align="left"))
        raw_pick = _ask_prompt(reporter, "[bold]Pick file # (e.g. 1, 1-3, or 'all')[/]", default="all" if len(files) <= 5 else "1").strip()
        if raw_pick.lower() == "all":
            selected = shown
        else:
            idxs = _parse_index_selection(raw_pick, len(shown))
            selected = [shown[i - 1] for i in idxs] if idxs else [shown[0]]
    else:
        selected = [files[0]] if len(files) == 1 else files[:50]

    can_prompt = (not opts.in_batch) and (opts.interactive or sys.stdin.isatty())
    last_status = "downloaded"
    for item in selected:
        fname = item["filename"]
        is_video = _url_ext(fname) in _VIDEO_EXTS
        convert_mp3 = bool(resume_entry.get("convert_mp3")) if resume_entry else False
        transcode_h = resume_entry.get("transcode_height") if resume_entry else None

        if resume_entry is None and is_video and (opts.media_choice or (can_prompt and opts.media_choice is None)):
            has_ffmpeg = bool(shutil.which("ffmpeg"))
            fake_info = {
                "title": os.path.splitext(fname)[0],
                "extractor_key": "MEGA",
                "duration": 0,
                "ext": _url_ext(fname).lstrip(".") or "mp4",
                "formats": [],
            }
            fake_probe = WebProbe(
                url=item["source_url"],
                final_url=item["source_url"],
                content_type="video/mp4",
                content_length=item["size"] or None,
                disposition_name=fname,
                status=200,
            )
            _, _, quals = summarize_ytdlp_formats(fake_info, has_ffmpeg=has_ffmpeg, probe=fake_probe)
            mode, chosen_q = _choose_video_format_and_quality(fake_info, True, True, quals, opts, reporter)
            convert_mp3 = (mode == "mp3")
            transcode_h = chosen_q.transcode_height if chosen_q else None

        last_status = await _download_mega_file(
            item,
            opts,
            reporter,
            convert_mp3=convert_mp3,
            transcode_height=transcode_h,
            resume_entry=resume_entry,
        )
    return last_status


async def web_download_once(raw_url: str, opts: Options, reporter, depth: int = 0) -> str:
    """
    Universal web downloader:
      0) Native TeraBox & MEGA.nz engines (files, folders, decryption, resume).
      1) Probe HTTP HEAD/Range: PDFs, ZIPs, docs & direct files download immediately.
      2) Video/audio/streaming URLs: probe via yt-dlp -> ask MP4 vs MP3 -> select quality -> download.
      3) Arbitrary HTML webpages: scan <video>, <audio>, <source>, og:video, .m3u8, PDF/file links.
    """
    url = normalize_web_url(raw_url)
    reporter.say("[*] Inspecting URL: {0}".format(shorten(url, 70)), "dim")
    if is_terabox_url(url):
        return await download_terabox_url(url, opts, reporter)
    if is_mega_url(url):
        return await download_mega_url(url, opts, reporter)

    probe = await _run_sync(probe_http_url, url)

    if probe is not None and is_terabox_url(probe.final_url):
        return await download_terabox_url(probe.final_url, opts, reporter)
    if probe is not None and is_mega_url(probe.final_url):
        return await download_mega_url(probe.final_url, opts, reporter)

    if _is_direct_file_probe(probe, url):
        return await download_http_file(probe, opts, reporter, original_url=url)

    if _is_audio_probe(probe, url):
        want_mp3 = (opts.media_choice == "mp3") and _url_ext(probe.final_url if probe else url) != ".mp3"
        if probe is not None:
            return await download_http_file(probe, opts, reporter, convert_mp3=want_mp3, original_url=url)

    target_url = probe.final_url if probe else url
    info = None
    ytdlp_err = None
    try:
        info = await _extract_ytdlp_info(target_url, allow_playlist=False)
    except Exception as exc:
        ytdlp_err = exc

    if isinstance(info, dict) and info.get("_type") == "playlist":
        entries = [e for e in (info.get("entries") or []) if e]
        if not entries:
            info = None
        elif len(entries) == 1:
            info = entries[0]
        elif opts.interactive and not opts.in_batch and opts.media_choice is None:
            ptitle = shorten(str(info.get("title") or "Playlist"), 55)
            pmsg = Text()
            pmsg.append("  Found {0} items in: ".format(len(entries)), style="white")
            pmsg.append(ptitle + "\n", style="bold white")
            pmsg.append("  [1] ", style="bold cyan")
            pmsg.append("Download first item only\n", style="white")
            pmsg.append("  [2] ", style="bold cyan")
            pmsg.append("Download all {0} items".format(len(entries)), style="white")
            reporter.info(Panel(pmsg, title="Playlist / Gallery", border_style="cyan", title_align="left"))
            ppick = _ask_prompt(reporter, "[bold]Choose playlist option[/]", choices=["1", "2"], default="1")
            if ppick == "2":
                last_status = "downloaded"
                for item in entries:
                    item_url = item.get("webpage_url") or item.get("url")
                    if item_url:
                        last_status = await web_download_once(item_url, opts, reporter, depth=depth + 1)
                return last_status
            info = entries[0]
        else:
            info = entries[0]

    if isinstance(info, dict):
        has_ffmpeg = bool(shutil.which("ffmpeg"))
        has_video, has_audio, qualities = summarize_ytdlp_formats(info, has_ffmpeg=has_ffmpeg, probe=probe)
        mode, chosen_q = _choose_video_format_and_quality(info, has_video, has_audio, qualities, opts, reporter)

        if (
            probe is not None
            and _is_video_probe(probe, url)
            and _url_ext(probe.final_url, probe.disposition_name) in _VIDEO_EXTS
            and (chosen_q is None or chosen_q.transcode_height is not None or mode == "mp3" or (len(qualities) <= 4 and qualities[0].note == "exact source file"))
        ):
            return await download_http_file(
                probe, opts, reporter,
                convert_mp3=(mode == "mp3"),
                transcode_height=(chosen_q.transcode_height if chosen_q else None),
                original_url=url,
            )

        entry_url = info.get("webpage_url") or target_url
        return await _download_ytdlp_entry(entry_url, info, mode, chosen_q, opts, reporter)

    if probe is not None and _is_video_probe(probe, url):
        has_ffmpeg = bool(shutil.which("ffmpeg"))
        fake_info = {"title": os.path.splitext(_derive_http_filename(probe))[0], "ext": "mp4", "formats": []}
        _, _, qualities = summarize_ytdlp_formats(fake_info, has_ffmpeg=has_ffmpeg, probe=probe)
        mode, chosen_q = _choose_video_format_and_quality(fake_info, True, True, qualities, opts, reporter)
        return await download_http_file(
            probe, opts, reporter,
            convert_mp3=(mode == "mp3"),
            transcode_height=(chosen_q.transcode_height if chosen_q else None),
            original_url=url,
        )

    if depth < 1 and (probe is None or probe.content_type in {"text/html", "application/xhtml+xml", ""}):
        candidates = await _run_sync(fetch_html_candidates, target_url)
        if candidates:
            if len(candidates) == 1:
                return await web_download_once(candidates[0][1], opts, reporter, depth=depth + 1)
            if not opts.in_batch and (opts.interactive or sys.stdin.isatty()):
                grid = Table.grid(padding=(0, 2))
                grid.add_row(Text("#", style="bold"), Text("TYPE", style="bold"), Text("FILE / RESOURCE", style="bold"))
                shown = candidates[:25]
                for idx, (kind, _u, label) in enumerate(shown, 1):
                    grid.add_row(
                        Text("[{0}]".format(idx), style="bold cyan"),
                        Text(kind, style="green" if kind in {"VIDEO", "PDF"} else "cyan"),
                        Text(shorten(label, 58), style="white"),
                    )
                reporter.info(Panel(grid, title="Media / files found on page", border_style="cyan", title_align="left"))
                valid = [str(i) for i in range(1, len(shown) + 1)] + ["all"]
                pick = _ask_prompt(reporter, "[bold]Pick number (or 'all')[/]", choices=valid, default="1")
                if pick == "all":
                    last = "downloaded"
                    for _k, cand_url, _l in shown:
                        last = await web_download_once(cand_url, opts, reporter, depth=depth + 1)
                    return last
                return await web_download_once(shown[int(pick) - 1][1], opts, reporter, depth=depth + 1)
            return await web_download_once(candidates[0][1], opts, reporter, depth=depth + 1)

    if ytdlp_err is not None:
        raise TMediaError("Could not extract media or file from this URL: {0}".format(humanize_error(ytdlp_err)))
    raise TMediaError("No downloadable media or file found at that URL.")


async def process_web_link(raw_url: str, opts: Options, reporter) -> str:
    try:
        return await web_download_once(raw_url, opts, reporter)
    except TMediaError as exc:
        reporter.say("[!] Error: {0}".format(exc), "bold red")
        return "failed"
    except KeyboardInterrupt:
        reporter.say("[i] Interrupted mid-download — saved to Incomplete Downloads.", "yellow")
        return "failed"
    except Exception as exc:
        reporter.say("[!] Error: {0}".format(humanize_error(exc)), "bold red")
        return "failed"


# ---------------------------------------------------------------------------
# 6. Download engines, atomic writes and metadata
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Options:
    output: Path
    workers: int
    parallel: bool
    jobs: int
    overwrite: bool
    skip_existing: bool
    interactive: bool
    text_only: bool = False
    text_format: str = "md"
    in_batch: bool = False
    media_choice: Optional[str] = None  # None | 'mp4' | 'mp3'
    quality: Optional[str] = None       # None | '1080' | '720' | 'best'
    terabox_cookie: Optional[str] = None
    terabox_preview: bool = False


async def parallel_download(
    client,
    document,
    tmp: Path,
    size: int,
    reporter,
    task,
    completed_chunks: Optional[set] = None,
    on_progress=None,
) -> bool:
    """
    Fast path: ``workers`` concurrent strided ``iter_download`` streams, each
    writing its own chunks with ``os.pwrite`` into a pre-allocated temp file.
    Supports chunk-set resume across interruptions/reboots.
    """
    if size <= 0 or not isinstance(document, types.Document):
        return False

    location = types.InputDocumentFileLocation(
        id=document.id,
        access_hash=document.access_hash,
        file_reference=document.file_reference,
        thumb_size="",
    )
    chunk = CHUNK_SIZE
    total_chunks = math.ceil(size / chunk)
    workers = max(1, min(max(1, reporter.workers), total_chunks))
    stride = workers * chunk
    can_resume_existing = bool(completed_chunks) and tmp.exists() and tmp.stat().st_size == size
    done_set = {int(c) for c in (completed_chunks or set()) if 0 <= int(c) < total_chunks} if can_resume_existing else set()
    completed = sum(min(chunk, size - c * chunk) for c in done_set)
    if completed > 0:
        reporter.update(task, completed)
    fd = -1

    async def worker(index: int) -> None:
        nonlocal completed
        k = index
        while k < total_chunks and k in done_set:
            k += workers
        if k >= total_chunks:
            return
        offset = k * chunk
        parts = math.ceil((size - offset) / stride)
        stream = client.iter_download(
            location,
            offset=offset,
            stride=stride,
            request_size=chunk,
            chunk_size=chunk,
            file_size=size,
            limit=parts,
            dc_id=getattr(document, "dc_id", None),
        )
        position = offset
        try:
            async for piece in stream:
                data = bytes(piece)
                if position + len(data) > size:
                    data = data[: size - position]
                if not data:
                    break
                c_idx = position // chunk
                if c_idx not in done_set:
                    os.pwrite(fd, data, position)
                    done_set.add(c_idx)
                    completed += len(data)
                    reporter.update(task, completed)
                    if on_progress is not None:
                        on_progress(completed, done_set)
                position += stride
        finally:
            await stream.close()

    try:
        if can_resume_existing:
            fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY, 0o600)
        else:
            fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            os.ftruncate(fd, size)  # sparse pre-allocation; pwrite fills the holes
        tasks = [asyncio.create_task(worker(i)) for i in range(workers)]
        done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_EXCEPTION)
        for pending_task in pending:
            pending_task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
        for finished in done:
            error = finished.exception()
            if error is not None:
                raise error
        os.fsync(fd)
    except Exception:
        reporter.reset(task)
        return False
    finally:
        if fd >= 0:
            os.close(fd)

    # A sparse pre-allocated file always *reports* the right size, so also
    # verify that every worker actually wrote every byte it was assigned.
    # Any shortfall triggers the download_media() fallback.
    return completed == size and tmp.exists() and tmp.stat().st_size == size


def apply_metadata(path: Path, date: Optional[datetime]) -> None:
    """Restore Telegram's message date as mtime/atime; bytes were never touched."""
    try:
        if date is not None:
            stamp = date.timestamp()
            os.utime(path, (stamp, stamp))
        os.chmod(path, 0o644)
    except OSError:
        pass


def _ask_confirm(reporter, prompt_text: str, default: bool = False) -> bool:
    ask_fn = getattr(reporter, "confirm", None)
    if callable(ask_fn):
        return ask_fn(prompt_text, default=default)
    return Confirm.ask(prompt_text, default=default)


def decide_existing(path: Path, opts: Options, reporter=None) -> str:
    """Never silently rename a file: overwrite, skip, or ask (interactive)."""
    if not path.exists():
        return "download"
    if opts.overwrite:
        return "overwrite"
    if opts.skip_existing or not opts.interactive or opts.in_batch:
        return "skip"
    return (
        "overwrite"
        if _ask_confirm(
            reporter,
            "[bold yellow]'{0}' already exists. Overwrite?[/]".format(escape(path.name)),
            default=False,
        )
        else "skip"
    )


def save_text_post(info: TextInfo, link: TelegramLink, opts: Options, reporter) -> str:
    """Atomically write formatted text to a context-named file and restore mtime."""
    destination = (opts.output / info.name).resolve()
    if destination.parent != opts.output.resolve():
        raise TMediaError("Refusing to write outside the download directory (unsafe filename).")

    if decide_existing(destination, opts, reporter) == "skip":
        reporter.say("[!] Skipped: '{0}' already exists in {1}".format(info.name, opts.output), "yellow")
        return "skipped"

    if opts.interactive:
        reporter.info(text_panel(info, destination, link))

    tmp = opts.output / (".tmedia-" + uuid.uuid4().hex + ".part")
    try:
        data = info.content.encode("utf-8")
        fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
        try:
            os.write(fd, data)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.replace(str(tmp), str(destination))
        apply_metadata(destination, info.date)
    except Exception:
        tmp.unlink(missing_ok=True)
        raise

    reporter.say("[+] Saved -> {0}  ({1})".format(destination, human_size(destination.stat().st_size)), "bold green")
    return "downloaded"


async def download_once(client, link: TelegramLink, opts: Options, reporter, resume_entry: Optional[dict] = None) -> str:
    """Fetch + save one link (media or text-only) with crash-safe resume. Returns 'downloaded', 'skipped' or raises."""
    message = await resolve_message(client, link)

    if opts.text_only:
        raw_txt, _ = extract_post_text(message)
        if not raw_txt.strip() and getattr(message, "grouped_id", None):
            message = await resolve_album_text(client, getattr(message, "peer_id", None) or link.entity, message, link)
        tinfo = inspect_text(message, link, opts.text_format)
        return save_text_post(tinfo, link, opts, reporter)

    try:
        info = inspect_media(message, link)
    except TMediaError as media_err:
        raw_txt, _ = extract_post_text(message)
        if raw_txt.strip():
            if opts.interactive and not opts.in_batch:
                if _ask_confirm(
                    reporter,
                    "[bold cyan]Post #{0} has text only (no media). Download formatted Markdown (.md)?[/]".format(link.message_id),
                    default=True,
                ):
                    tinfo = inspect_text(message, link, opts.text_format)
                    return save_text_post(tinfo, link, opts, reporter)
            raise TMediaError(
                "Message #{0} contains text only (no media). Use --text / -t (or Menu [3]) to download as formatted .md.".format(
                    link.message_id
                )
            )
        raise media_err

    out_dir = Path(resume_entry["output_dir"]).resolve() if (resume_entry and resume_entry.get("output_dir")) else opts.output.resolve()
    destination = (
        Path(resume_entry["destination"]).resolve()
        if (resume_entry and resume_entry.get("destination"))
        else (out_dir / info.name).resolve()
    )
    if destination.parent != out_dir:
        raise TMediaError("Refusing to write outside the download directory (unsafe filename).")

    if decide_existing(destination, opts, reporter) == "skip":
        reporter.say("[!] Skipped: '{0}' already exists in {1}".format(info.name, out_dir), "yellow")
        return "skipped"

    if opts.interactive:
        reporter.info(media_panel(info, destination, link))

    job_id = (resume_entry or {}).get("id") or _incomplete_job_id("telegram", destination, "tg")
    existing_rec = resume_entry or _get_incomplete_entry(job_id)

    tmp = (
        Path(existing_rec["part_path"])
        if (existing_rec and existing_rec.get("part_path"))
        else (out_dir / (".tmedia-" + job_id + ".part"))
    )
    fallback_tmp = out_dir / (".tmedia-" + job_id + "-fb.part")
    prior_chunks = _decode_chunk_ranges((existing_rec or {}).get("completed_chunks")) if (existing_rec and existing_rec.get("sparse")) else set()
    prior_done = int((existing_rec or {}).get("downloaded_bytes") or 0)
    if not (existing_rec and existing_rec.get("sparse")) and tmp.is_file():
        prior_done = max(prior_done, tmp.stat().st_size)

    base_record = {
        "id": job_id,
        "kind": "telegram",
        "source_url": (existing_rec or {}).get("source_url") or link.raw,
        "title": info.name,
        "filename": info.name,
        "destination": str(destination),
        "output_dir": str(out_dir),
        "part_path": str(tmp),
        "mode": "telegram",
        "quality_label": "TG",
        "sparse": bool(opts.parallel and info.size and isinstance(info.document, types.Document)),
        "completed_chunks": _encode_chunk_ranges(prior_chunks),
        "downloaded_bytes": prior_done,
        "total_bytes": info.size,
        "started_at": (existing_rec or {}).get("started_at") or _now_local_str(),
        "updated_at": _now_local_str(),
        "reason": "Interrupted while downloading (power loss / crash / stop)",
    }
    _upsert_incomplete(base_record)

    task = reporter.new_file(info.name, info.size)
    if prior_done > 0:
        reporter.update(task, prior_done)
    state_track = {
        "downloaded": prior_done,
        "chunks": set(prior_chunks),
        "sparse": base_record["sparse"],
        "part_path": tmp,
        "last_flush": time.monotonic(),
    }

    def _flush_tg(done_b: int, chunk_set: Optional[set] = None, force: bool = False) -> None:
        now_m = time.monotonic()
        if not force and (now_m - state_track["last_flush"] < 1.0):
            return
        state_track["last_flush"] = now_m
        state_track["downloaded"] = done_b
        if chunk_set is not None:
            state_track["chunks"] = set(chunk_set)
            base_record["completed_chunks"] = _encode_chunk_ranges(chunk_set)
            base_record["sparse"] = True
        base_record["part_path"] = str(state_track["part_path"])
        base_record["downloaded_bytes"] = done_b
        base_record["updated_at"] = _now_local_str()
        _upsert_incomplete(base_record)

    completed_ok = False
    final_part = tmp
    try:
        used_parallel = False
        if opts.parallel and info.size and isinstance(info.document, types.Document):
            def on_par_progress(done_b, c_set):
                state_track["downloaded"] = done_b
                state_track["chunks"] = set(c_set)
                _flush_tg(done_b, c_set)

            used_parallel = await parallel_download(
                client,
                info.document,
                tmp,
                info.size,
                reporter,
                task,
                completed_chunks=prior_chunks if prior_chunks else None,
                on_progress=on_par_progress,
            )

        if not used_parallel:
            # Determine sequential resume target without destroying prior sparse chunks if any
            had_sparse_progress = bool(state_track["chunks"]) and tmp.is_file()
            seq_target = fallback_tmp if had_sparse_progress else tmp
            seq_existing = seq_target.stat().st_size if seq_target.is_file() else 0

            if (
                not (existing_rec and existing_rec.get("sparse"))
                and isinstance(info.document, types.Document)
                and info.size
                and 0 < seq_existing < info.size
                and not getattr(info, "target", None)
            ):
                # Sequential byte-offset resume via iter_download
                reporter.say("[i] Resuming Telegram stream from {0}…".format(human_size(seq_existing)), "cyan")
                location = types.InputDocumentFileLocation(
                    id=info.document.id,
                    access_hash=info.document.access_hash,
                    file_reference=info.document.file_reference,
                    thumb_size="",
                )
                received = seq_existing
                reporter.update(task, received)
                state_track["sparse"] = False
                state_track["part_path"] = seq_target
                stream = client.iter_download(
                    location,
                    offset=seq_existing,
                    request_size=CHUNK_SIZE,
                    file_size=info.size,
                    dc_id=getattr(info.document, "dc_id", None),
                )
                fd = os.open(str(seq_target), os.O_CREAT | os.O_WRONLY | os.O_APPEND, 0o600)
                try:
                    async for piece in stream:
                        data = bytes(piece)
                        if received + len(data) > info.size:
                            data = data[: info.size - received]
                        if not data:
                            break
                        os.write(fd, data)
                        received += len(data)
                        state_track["downloaded"] = received
                        reporter.update(task, received)
                        _flush_tg(received)
                    os.fsync(fd)
                finally:
                    os.close(fd)
                    await stream.close()
                final_part = seq_target
            else:
                reporter.reset(task)
                if not had_sparse_progress:
                    state_track["sparse"] = False
                    state_track["part_path"] = seq_target

                def on_progress(received, total):
                    reporter.update(task, received)
                    if not had_sparse_progress:
                        state_track["downloaded"] = received
                        _flush_tg(received)

                result = await client.download_media(
                    info.target or message, file=str(seq_target), progress_callback=on_progress
                )
                if isinstance(result, (str, Path)) and Path(result) != seq_target:
                    os.replace(str(result), seq_target)
                final_part = seq_target

        if not final_part.exists() or final_part.stat().st_size == 0:
            raise TMediaError("Telegram returned an empty file for message #{0}.".format(link.message_id))
        if info.document is not None and info.size and final_part.stat().st_size != info.size:
            raise TMediaError(
                "Incomplete download ({0} of {1} bytes). Saved in Incomplete list for resume.".format(
                    human_size(final_part.stat().st_size), human_size(info.size)
                )
            )

        os.replace(final_part, destination)
        apply_metadata(destination, info.date)
        completed_ok = True
        reporter.say("[+] Saved: {0}  ({1})".format(destination, human_size(destination.stat().st_size)), "bold green")
        return "downloaded"
    except BaseException as exc:
        if state_track["chunks"]:
            base_record["completed_chunks"] = _encode_chunk_ranges(state_track["chunks"])
            base_record["sparse"] = True
            base_record["part_path"] = str(tmp)
            base_record["downloaded_bytes"] = state_track["downloaded"]
        else:
            p_cur = state_track["part_path"]
            base_record["sparse"] = False
            base_record["part_path"] = str(p_cur)
            base_record["downloaded_bytes"] = p_cur.stat().st_size if p_cur.is_file() else state_track["downloaded"]
        base_record["updated_at"] = _now_local_str()
        base_record["reason"] = humanize_error(exc)
        _upsert_incomplete(base_record)
        raise
    finally:
        reporter.finish_file(task)
        if completed_ok:
            for p_clean in (tmp, fallback_tmp):
                try:
                    p_clean.unlink(missing_ok=True)
                except OSError:
                    pass
            _remove_incomplete(job_id)


async def process_link(client, link: TelegramLink, opts: Options, reporter) -> str:
    """Error boundary for one link. One bad URL can never abort a batch."""
    attempt = 0
    while True:
        attempt += 1
        try:
            return await download_once(client, link, opts, reporter)
        except TMediaError as exc:
            reporter.say("[!] Error: {0}".format(exc), "bold red")
            return "failed"
        except KeyboardInterrupt:
            reporter.say("[i] Interrupted mid-download — saved to Incomplete Downloads.", "yellow")
            return "failed"
        except Exception as exc:
            seconds = flood_seconds(exc)
            if seconds is not None and seconds <= 90 and attempt == 1:
                reporter.say("[!] Telegram rate limit: waiting {0}s before retrying…".format(seconds), "yellow")
                await asyncio.sleep(seconds + 1)
                continue
            reporter.say("[!] Error: {0}".format(humanize_error(exc)), "bold red")
            return "failed"


# ---------------------------------------------------------------------------
# 7. Terminal UI
# ---------------------------------------------------------------------------


class AdaptiveSizeColumn(ProgressColumn):
    """Overall row -> '3/10 links'; file rows -> '12.4/50.0 MB'."""

    def render(self, task) -> Text:
        if task.fields.get("overall"):
            return Text(
                "{0}/{1} links".format(int(task.completed), int(task.total or 0)),
                style="progress.download",
            )
        return DownloadColumn().render(task)


class AdaptiveSpeedColumn(ProgressColumn):
    """Hide transfer speed on the overall row (it counts links, not bytes)."""

    def render(self, task) -> Text:
        if task.fields.get("overall"):
            return Text("", style="progress.data.speed")
        return TransferSpeedColumn().render(task)


class AdaptiveEtaColumn(ProgressColumn):
    """Hide ETA on the overall row (per-link durations vary too much)."""

    def render(self, task) -> Text:
        if task.fields.get("overall"):
            return Text("", style="progress.remaining")
        return TimeRemainingColumn().render(task)


class Reporter:
    """One Rich Progress display shared by the per-file and overall bars."""

    def __init__(self, console_: Console, workers: int):
        self.console = console_
        self.workers = workers
        self.progress = Progress(
            SpinnerColumn(),
            TextColumn("[progress.description]{task.description}"),
            BarColumn(bar_width=30),
            TaskProgressColumn(),
            AdaptiveSizeColumn(),       # bytes for files, "n/m links" for overall
            AdaptiveSpeedColumn(),      # live speed (files only)
            AdaptiveEtaColumn(),        # ETA (files only)
            console=console_,
            refresh_per_second=8,
        )
        self._overall = None

    def __enter__(self) -> "Reporter":
        self.progress.start()
        return self

    def __exit__(self, *args) -> bool:
        self.progress.stop()
        return False

    def say(self, text: str, style: str = "white") -> None:
        self.progress.console.print(Text(text, style=style))

    def confirm(self, prompt_text: str, default: bool = False) -> bool:
        self.progress.stop()
        try:
            return Confirm.ask(prompt_text, default=default)
        finally:
            self.progress.start()

    def ask(self, prompt_text: str, choices=None, default: Optional[str] = None) -> str:
        self.progress.stop()
        try:
            return Prompt.ask(prompt_text, choices=choices, default=default)
        finally:
            self.progress.start()

    def info(self, renderable) -> None:
        self.progress.console.print(renderable)

    def start_overall(self, total: int) -> None:
        self._overall = self.progress.add_task(
            "[bold blue]Overall", total=total, completed=0, overall=True
        )

    def advance_overall(self) -> None:
        if self._overall is not None:
            self.progress.advance(self._overall, 1)

    def new_file(self, name: str, size: Optional[int]):
        label = escape(shorten(name))
        return self.progress.add_task(
            "[cyan]{0}".format(label),
            total=size if size and size > 0 else None,
            completed=0,
        )

    def update(self, task, completed: int) -> None:
        self.progress.update(task, completed=completed)

    def reset(self, task) -> None:
        self.progress.update(task, completed=0)

    def finish_file(self, task) -> None:
        self.progress.remove_task(task)


def pick_txt_file() -> Optional[Path]:
    """Native zenity picker, with a guaranteed terminal fallback."""
    gui = bool(os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))
    zenity = shutil.which("zenity")
    if zenity and gui:
        try:
            completed = subprocess.run(
                [
                    zenity,
                    "--file-selection",
                    "--title=Select URLs Text File",
                    "--file-filter=*.txt",
                ],
                capture_output=True,
                text=True,
                timeout=120,
                check=False,
            )
            if completed.returncode == 0 and completed.stdout.strip():
                return Path(completed.stdout.strip()).expanduser()
            console.print(Text("[i] File dialog cancelled - falling back to terminal input.", style="yellow"))
        except (OSError, subprocess.SubprocessError):
            console.print(Text("[i] GUI file picker unavailable - falling back to terminal input.", style="yellow"))
    else:
        console.print(Text("[i] No graphical session detected - using terminal path input.", style="yellow"))

    while True:
        raw = Prompt.ask("[bold]Path to the .txt file[/] (or 'q' to go back)").strip().strip("\"'")
        if not raw or raw.lower() in {"q", "quit", "exit"}:
            return None
        path = Path(raw).expanduser()
        if path.is_file():
            return path
        console.print(Text("[!] Not a readable file. Please try again.", style="bold red"))


def read_links(path: Path):
    """Parse a batch file: ignore blanks/comments, report bad lines, dedupe."""
    try:
        content = path.read_text(encoding="utf-8-sig", errors="replace")
    except OSError as exc:
        raise TMediaError("Cannot read '{0}': {1}".format(path, humanize_error(exc)))

    links = []
    problems = []
    seen = set()
    duplicates = 0
    for number, raw in enumerate(content.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        try:
            link = parse_link(line)
        except TMediaError as exc:
            problems.append((number, str(exc)))
            continue
        if link.raw in seen:
            duplicates += 1
            continue
        seen.add(link.raw)
        links.append(link)
    return links, problems, duplicates


# ---------------------------------------------------------------------------
# 8. Workflows
# ---------------------------------------------------------------------------


async def direct_mode(client, opts: Options, url: Optional[str] = None) -> None:
    if url is None:
        url = Prompt.ask("[bold cyan]Paste a Telegram message / media URL[/]").strip()
    if not opts.text_only and url.strip().lower().startswith(("http://", "https://")) and not is_telegram_url(url):
        console.print(Text("[i] Website URL detected — using Universal Web Downloader.", style="cyan"))
        await web_direct_mode(opts, url=url)
        return
    try:
        link = parse_link(url)
    except TMediaError as exc:
        console.print(Text("[!] Error: {0}".format(exc), style="bold red"))
        return
    with Reporter(console, opts.workers) as reporter:
        await process_link(client, link, opts, reporter)


async def batch_mode(client, opts: Options, batch_file: Optional[Path] = None) -> None:
    if batch_file is None:
        batch_file = pick_txt_file()
        if batch_file is None:
            return
    batch_file = batch_file.expanduser()
    if not batch_file.is_file():
        console.print(Text("[!] Error: batch file not found: {0}".format(batch_file), style="bold red"))
        return

    try:
        links, problems, duplicates = read_links(batch_file)
    except TMediaError as exc:
        console.print(Text("[!] Error: {0}".format(exc), style="bold red"))
        return

    with Reporter(console, opts.workers) as reporter:
        for number, reason in problems:
            reporter.say("[!] Skipped: line {0} - {1}".format(number, reason), "yellow")
        reporter.say(
            "[i] Loaded {0} valid link(s) from {1}{2}".format(
                len(links), batch_file, " ({0} duplicate(s) ignored)".format(duplicates) if duplicates else ""
            ),
            "cyan",
        )
        if not links:
            return

        batch_opts = dataclass_replace(opts, in_batch=True)
        reporter.start_overall(len(links))
        totals = {"downloaded": 0, "skipped": 0, "failed": 0}

        if opts.jobs > 1:
            semaphore = asyncio.Semaphore(opts.jobs)

            async def run_one(link: TelegramLink) -> None:
                async with semaphore:
                    try:
                        totals[await process_link(client, link, batch_opts, reporter)] += 1
                    finally:
                        reporter.advance_overall()

            await asyncio.gather(*(run_one(item) for item in links))
        else:
            # Sequential, exactly as specified: one clean bar per file.
            for item in links:
                totals[await process_link(client, item, batch_opts, reporter)] += 1
                reporter.advance_overall()

        summary = Text()
        summary.append("  Downloaded: ", style="white")
        summary.append(str(totals["downloaded"]), style="bold green")
        summary.append("    Skipped: ", style="white")
        summary.append(str(totals["skipped"]), style="bold yellow")
        summary.append("    Failed: ", style="white")
        summary.append(str(totals["failed"]), style="bold red")
        reporter.info(Panel(summary, title="Batch summary", border_style="cyan", title_align="left"))


async def text_only_mode(client, opts: Options) -> None:
    raw = Prompt.ask("[bold cyan]Paste a Telegram post URL (or .txt batch file path)[/]").strip().strip("\"'")
    if not raw:
        return
    text_opts = dataclass_replace(opts, text_only=True)
    candidate = Path(raw).expanduser()
    if "://" not in raw and not raw.startswith(("t.me/", "telegram.me/", "telegram.dog/")) and candidate.is_file():
        await batch_mode(client, text_opts, batch_file=candidate)
    else:
        await direct_mode(client, text_opts, url=raw)


async def web_direct_mode(opts: Options, url: Optional[str] = None) -> None:
    if url is None:
        url = Prompt.ask(
            "[bold cyan]Paste any website / YouTube / video / audio / PDF / file URL (or .txt batch path)[/]"
        ).strip().strip("\"'")
    if not url:
        return
    if "://" not in url:
        candidate = Path(url).expanduser()
        if candidate.is_file():
            await web_batch_mode(opts, batch_file=candidate)
            return
    with Reporter(console, opts.workers) as reporter:
        await process_web_link(url, opts, reporter)


async def web_batch_mode(opts: Options, batch_file: Optional[Path] = None) -> None:
    if batch_file is None:
        batch_file = pick_txt_file()
        if batch_file is None:
            return
    batch_file = batch_file.expanduser()
    if not batch_file.is_file():
        console.print(Text("[!] Error: batch file not found: {0}".format(batch_file), style="bold red"))
        return
    try:
        raw_lines = batch_file.read_text(encoding="utf-8-sig", errors="replace").splitlines()
    except OSError as exc:
        console.print(Text("[!] Error: Cannot read '{0}': {1}".format(batch_file, humanize_error(exc)), style="bold red"))
        return

    urls = []
    seen = set()
    for line in raw_lines:
        txt = line.strip()
        if not txt or txt.startswith("#") or txt in seen:
            continue
        seen.add(txt)
        urls.append(txt)
    if not urls:
        console.print(Text("[!] No URLs found in {0}".format(batch_file), style="yellow"))
        return

    batch_opts = dataclass_replace(opts, in_batch=True)
    with Reporter(console, opts.workers) as reporter:
        reporter.say("[i] Loaded {0} web URL(s) from {1}".format(len(urls), batch_file), "cyan")
        reporter.start_overall(len(urls))
        totals = {"downloaded": 0, "skipped": 0, "failed": 0}
        for u in urls:
            totals[await process_web_link(u, batch_opts, reporter)] += 1
            reporter.advance_overall()
        summary = Text()
        summary.append("  Downloaded: ", style="white")
        summary.append(str(totals["downloaded"]), style="bold green")
        summary.append("    Skipped: ", style="white")
        summary.append(str(totals["skipped"]), style="bold yellow")
        summary.append("    Failed: ", style="white")
        summary.append(str(totals["failed"]), style="bold red")
        reporter.info(Panel(summary, title="Web batch summary", border_style="cyan", title_align="left"))


async def resume_incomplete_entry(entry: dict, opts: Options, reporter, client=None) -> str:
    """Resume a single persisted incomplete download from its exact byte/chunk offset."""
    kind = entry.get("kind") or "web_http"
    out_dir = Path(entry.get("output_dir") or opts.output).expanduser()
    out_dir.mkdir(parents=True, exist_ok=True)
    resumed_opts = dataclass_replace(opts, output=out_dir.resolve(), interactive=False)
    url = str(entry.get("source_url") or "")

    try:
        if kind == "terabox_http" or is_terabox_url(url):
            return await download_terabox_url(url, resumed_opts, reporter, resume_entry=entry)

        if kind == "mega_http" or is_mega_url(url):
            return await download_mega_url(url, resumed_opts, reporter, resume_entry=entry)

        if kind == "web_http":
            probe = await _run_sync(probe_http_url, url)
            if probe is None:
                probe = WebProbe(
                    url=url,
                    final_url=str(entry.get("final_url") or url),
                    content_type=str(entry.get("content_type") or "application/octet-stream"),
                    content_length=entry.get("total_bytes"),
                    disposition_name=entry.get("filename"),
                    status=200,
                )
            return await download_http_file(
                probe,
                resumed_opts,
                reporter,
                convert_mp3=bool(entry.get("convert_mp3")),
                transcode_height=entry.get("transcode_height"),
                original_url=url,
                resume_entry=entry,
            )

        if kind == "web_ytdlp":
            mode = str(entry.get("mode") or "mp4")
            q_obj = VideoQuality(
                label=str(entry.get("quality_label") or "Best"),
                height=int(entry.get("quality_height") or 0),
                format_spec=str(entry.get("format_spec") or "best"),
                size_bytes=entry.get("total_bytes"),
                fps=None,
                note=str(entry.get("quality_label") or ""),
            )
            fake_info = {
                "title": entry.get("title") or os.path.splitext(str(entry.get("filename") or "media"))[0],
                "webpage_url": url,
                "ext": os.path.splitext(str(entry.get("filename") or ".mp4"))[1].lstrip(".") or "mp4",
            }
            return await _download_ytdlp_entry(
                url,
                fake_info,
                mode,
                q_obj,
                resumed_opts,
                reporter,
                resume_entry=entry,
            )

        if kind == "telegram":
            link = parse_link(url)
            if client is not None:
                return await download_once(client, link, resumed_opts, reporter, resume_entry=entry)
            reporter.say("[*] Connecting to Telegram to resume {0}…".format(entry.get("filename") or "item"), "dim")
            creds = load_credentials(argparse.Namespace(api_id=None, api_hash=None, phone=None))
            tg_client = await open_client(creds)
            try:
                return await download_once(tg_client, link, resumed_opts, reporter, resume_entry=entry)
            finally:
                await tg_client.disconnect()
                harden_session_permissions()

        return await web_download_once(url, resumed_opts, reporter)
    except TMediaError as exc:
        reporter.say("[!] Error: {0}".format(exc), "bold red")
        return "failed"
    except KeyboardInterrupt:
        reporter.say("[i] Interrupted — progress preserved in Incomplete Downloads.", "yellow")
        return "failed"
    except Exception as exc:
        reporter.say("[!] Error: {0}".format(humanize_error(exc)), "bold red")
        return "failed"


async def resume_all_incomplete(opts: Options, client=None) -> dict:
    items = load_incomplete_items()
    totals = {"downloaded": 0, "skipped": 0, "failed": 0}
    if not items:
        console.print(Text("[+] No incomplete downloads found.", style="green"))
        return totals
    with Reporter(console, opts.workers) as reporter:
        reporter.start_overall(len(items))
        for item in items:
            reporter.say("[*] Resuming: {0}".format(item.get("filename") or item.get("title") or item.get("source_url")), "cyan")
            totals[await resume_incomplete_entry(item, opts, reporter, client=client)] += 1
            reporter.advance_overall()
    remaining = load_incomplete_items()
    if not remaining:
        console.print(Text("[+] All incomplete downloads completed — list cleared.", style="bold green"))
    else:
        console.print(Text("[i] {0} incomplete item(s) still remaining.".format(len(remaining)), style="yellow"))
    return totals


async def incomplete_menu_loop(opts: Options, client=None) -> None:
    while True:
        items = load_incomplete_items()
        if not items:
            console.print(Text("[+] No incomplete downloads left — list is clean.", style="bold green"))
            return
        console.print(render_incomplete_panel(items))
        actions = Text()
        actions.append("  [1] ", style="bold cyan")
        actions.append("View List & Select One by One (choose # e.g. 1 or 1,3 or 1-2)\n", style="white")
        actions.append("  [2] ", style="bold cyan")
        actions.append("Continue Download All ({0} item{1})\n".format(len(items), "" if len(items) == 1 else "s"), style="white")
        actions.append("  [3] ", style="bold red")
        actions.append("Remove Completely (one item or entire list + partial files)\n", style="white")
        actions.append("  [0] ", style="dim cyan")
        actions.append("Back\n", style="dim")
        console.print(Panel(actions, title="Incomplete Downloads Menu", border_style="yellow", title_align="left"))

        pick = Prompt.ask("[bold]Choose option[/]", choices=["0", "1", "2", "3"], default="1")
        if pick == "0":
            return
        if pick == "2":
            await resume_all_incomplete(opts, client=client)
        elif pick == "1":
            raw_sel = Prompt.ask(
                "[bold cyan]Select item # to resume (1..{0}, comma/range like 1,3, or 0 to cancel)[/]".format(len(items)),
                default="1",
            ).strip()
            if raw_sel == "0" or not raw_sel:
                continue
            indices = _parse_index_selection(raw_sel, len(items))
            if not indices:
                console.print(Text("[!] Invalid selection. Enter item numbers from 1 to {0}.".format(len(items)), style="yellow"))
                continue
            with Reporter(console, opts.workers) as reporter:
                if len(indices) > 1:
                    reporter.start_overall(len(indices))
                for idx in indices:
                    target = items[idx - 1]
                    reporter.say("[*] Resuming [{0}]: {1}".format(idx, target.get("filename") or target.get("title") or target.get("source_url")), "cyan")
                    await resume_incomplete_entry(target, opts, reporter, client=client)
                    if len(indices) > 1:
                        reporter.advance_overall()
        elif pick == "3":
            rm_mode = Prompt.ask(
                "[bold]Remove [1] Specific item(s)  [2] Remove ALL completely  [0] Cancel[/]",
                choices=["0", "1", "2"],
                default="1",
            )
            if rm_mode == "0":
                continue
            if rm_mode == "2":
                if Confirm.ask("[bold red]Remove ALL incomplete entries and delete all partial .part files?[/]", default=False):
                    removed = _clear_all_incomplete()
                    console.print(Text("[+] Removed {0} incomplete item(s) completely.".format(removed), style="yellow"))
            else:
                raw_rm = Prompt.ask(
                    "[bold]Enter item # to remove completely (1..{0}, or 0 to cancel)[/]".format(len(items)),
                    default="0",
                ).strip()
                if raw_rm == "0" or not raw_rm:
                    continue
                rm_indices = _parse_index_selection(raw_rm, len(items))
                if not rm_indices:
                    console.print(Text("[!] Invalid item number.", style="yellow"))
                    continue
                for idx in rm_indices:
                    victim = items[idx - 1]
                    _remove_incomplete(victim["id"], cleanup_files=True)
                    console.print(Text("[+] Removed '{0}' completely (entry + partial files).".format(victim.get("filename") or victim["id"]), style="yellow"))


async def web_menu_loop(opts: Options) -> None:
    while True:
        inc_items = load_incomplete_items()
        if inc_items:
            console.print(render_incomplete_panel(inc_items))

        menu = Text()
        menu.append("  [1] ", style="bold cyan")
        menu.append("Download Any Website / Video / Audio / PDF / File URL\n", style="white")
        menu.append("  [2] ", style="bold cyan")
        menu.append("Download Web URLs from a Text File (Batch)\n", style="white")
        valid_choices = ["0", "1", "2"]
        if inc_items:
            menu.append("  [3] ", style="bold yellow")
            menu.append("Incomplete Downloads ({0}) — Resume or Clean Up\n".format(len(inc_items)), style="yellow")
            valid_choices.append("3")
        menu.append("  [0] ", style="dim cyan")
        menu.append("Exit\n", style="dim")
        console.print(Panel(menu, title="Universal Web Downloader", border_style="cyan", title_align="left"))
        choice = Prompt.ask("[bold]Select an option[/]", choices=valid_choices, default="1")
        if choice == "0":
            console.print(Text("[+] Bye!", style="bold cyan"))
            return
        try:
            if choice == "1":
                await web_direct_mode(opts)
            elif choice == "2":
                await web_batch_mode(opts)
            elif choice == "3":
                await incomplete_menu_loop(opts)
        except KeyboardInterrupt:
            console.print(Text("[i] Returning to the menu.", style="yellow"))


async def menu_loop(client, opts: Options) -> None:
    while True:
        inc_items = load_incomplete_items()
        if inc_items:
            console.print(render_incomplete_panel(inc_items))

        menu = Text()
        menu.append("  [1] ", style="bold cyan")
        menu.append("Download Media via Direct Link (Telegram)\n", style="white")
        menu.append("  [2] ", style="bold cyan")
        menu.append("Download Media from a Text File (Batch Mode)\n", style="white")
        menu.append("  [3] ", style="bold cyan")
        menu.append("Download Text Only (Formatted .md File)\n", style="white")
        menu.append("  [4] ", style="bold cyan")
        menu.append("Download from Any Website / URL (Video, Audio, PDF, File)\n", style="white")
        valid_choices = ["0", "1", "2", "3", "4"]
        if inc_items:
            menu.append("  [5] ", style="bold yellow")
            menu.append("Incomplete Downloads ({0}) — Resume or Clean Up\n".format(len(inc_items)), style="yellow")
            valid_choices.append("5")
        menu.append("  [0] ", style="dim cyan")
        menu.append("Exit\n", style="dim")
        console.print(Panel(menu, title="Main Menu", border_style="cyan", title_align="left"))

        choice = Prompt.ask("[bold]Select an option[/]", choices=valid_choices, default="1")
        if choice == "0":
            console.print(Text("[+] Bye!", style="bold cyan"))
            return
        try:
            if choice == "1":
                await direct_mode(client, opts)
            elif choice == "2":
                await batch_mode(client, opts)
            elif choice == "3":
                await text_only_mode(client, opts)
            elif choice == "4":
                await web_direct_mode(opts)
            elif choice == "5":
                await incomplete_menu_loop(opts, client=client)
        except KeyboardInterrupt:
            console.print(Text("[i] Returning to the main menu.", style="yellow"))


# ---------------------------------------------------------------------------
# 9. CLI entry point
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="tmedia",
        description="Download Telegram media from message links, keeping the exact original file.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Examples:\n"
            "  tmedia                                   interactive menu\n"
            "  tmedia -l https://t.me/c/1234567890/42  one private-channel post\n"
            "  tmedia -t -l https://t.me/channel/123   text only as .md (exact format & context name)\n"
            "  tmedia -l https://youtu.be/VIDEO_ID     any website/YouTube (MP4 quality or MP3)\n"
            "  tmedia -l https://example.com/book.pdf  any direct file / PDF / ZIP (no Telegram needed)\n"
            "  tmedia --web                            standalone Web Downloader menu\n"
            "  tmedia -b ~/links.txt                   batch (no GUI picker)\n"
            "  tmedia -o ~/Videos -j 3                 3 concurrent batch links\n"
            "  tmedia --doctor                         offline credential/session check\n"
            "  tmedia --export-profile                 copy this login to another PC\n"
            "  tmedia --import-profile ~/p.tar.gz      zero-login setup on that PC\n"
            "  tmedia --api-id 12345 --api-hash HASH   set credentials non-interactively\n"
            "  tmedia --logout                         remove saved session\n"
        ),
    )
    parser.add_argument("-V", "--version", action="version", version="tmedia {0}".format(__version__))
    source = parser.add_mutually_exclusive_group()
    source.add_argument("-l", "--link", metavar="URL", help="download a single Telegram message link")
    source.add_argument("-b", "--batch", metavar="FILE", help="download all links from a .txt file")
    parser.add_argument("-o", "--output", metavar="DIR", default=None, help="destination directory (default: $TMEDIA_DOWNLOAD_DIR or ~/Downloads)")
    parser.add_argument("-j", "--jobs", type=int, default=1, metavar="N", help="concurrent links in batch mode (default: 1 = sequential)")
    parser.add_argument("-w", "--workers", type=int, default=DEFAULT_WORKERS, metavar="N", help="parallel connections per large file (default: 4)")
    parser.add_argument("-t", "--text", action="store_true", help="download post text only as formatted .md (context-named file)")
    parser.add_argument("--text-format", choices=("md", "txt", "plain"), default="md", help="output format for text downloads: md (default formatted Markdown), txt, or plain raw text")
    web_grp = parser.add_argument_group("universal web / video / file downloader (v1.5)")
    web_grp.add_argument("--web", action="store_true", help="open/force Web Downloader mode (skips Telegram login)")
    web_grp.add_argument("--incomplete", action="store_true", help="view interrupted/incomplete downloads & resume menu")
    web_grp.add_argument("--resume", action="store_true", help="automatically resume all incomplete downloads from where they stopped")
    media_pick = web_grp.add_mutually_exclusive_group()
    media_pick.add_argument("--mp4", action="store_true", help="download web video as MP4 without asking MP4 vs MP3")
    media_pick.add_argument("--mp3", action="store_true", help="extract/download audio as MP3 without asking")
    web_grp.add_argument("-q", "--quality", metavar="Q", default=None, help="preferred video height (e.g. 1080, 720, 480, or best)")
    web_grp.add_argument("--terabox-cookie", metavar="COOKIE", default=None, help="save & use a TeraBox 'ndus' cookie for full original downloads")
    web_grp.add_argument("--terabox-preview", action="store_true", help="download 30s TeraBox video HLS preview when no cookie is configured")
    parser.add_argument("--no-parallel", action="store_true", help="always use Telethon's single-stream downloader")
    collision = parser.add_mutually_exclusive_group()
    collision.add_argument("--overwrite", action="store_true", help="always overwrite an existing file")
    collision.add_argument("--skip-existing", action="store_true", help="always keep an existing file")

    # --- zero-login / credential recovery ---------------------------------
    recovery = parser.add_argument_group("credential & session recovery")
    recovery.add_argument("--api-id", metavar="ID", help="set/save API ID (overrides auto-discovery)")
    recovery.add_argument("--api-hash", metavar="HASH", help="set/save API HASH (32 hex chars)")
    recovery.add_argument("--phone", metavar="NUMBER", help="set/save phone (only needed for a new login code)")
    recovery.add_argument("--export-profile", nargs="?", const="@auto", metavar="FILE", help="bundle config + session for another PC (default: ./tmedia-profile-<date>.tar.gz)")
    recovery.add_argument("--import-profile", metavar="FILE", help="restore a profile: ZERO new login")
    recovery.add_argument("--doctor", action="store_true", help="offline check of credentials, session and Telegram Desktop")

    parser.add_argument("--logout", action="store_true", help="delete the local session and credentials")
    parser.add_argument("--no-banner", action="store_true", help="suppress the ASCII banner")
    return parser


def build_options(args) -> Options:
    # -o > TMEDIA_DOWNLOAD_DIR > ~/Downloads  (Termux / Windows friendly)
    chosen = args.output or os.environ.get("TMEDIA_DOWNLOAD_DIR") or str(DEFAULT_DOWNLOAD_DIR)
    output = Path(chosen).expanduser()
    try:
        output.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise TMediaError("Cannot create download folder '{0}': {1}".format(output, humanize_error(exc)))
    if not os.access(output, os.W_OK):
        raise TMediaError("Download folder is not writable: {0}".format(output))
    jobs = max(1, min(args.jobs, 16))
    workers = max(1, min(args.workers, 16))
    tb_cookie = getattr(args, "terabox_cookie", None)
    if tb_cookie:
        save_terabox_cookie(tb_cookie)
    return Options(
        output=output.resolve(),
        workers=workers,
        parallel=not args.no_parallel,
        jobs=jobs,
        overwrite=bool(args.overwrite),
        skip_existing=bool(args.skip_existing),
        interactive=not (args.link or args.batch),
        text_only=bool(getattr(args, "text", False)),
        text_format=getattr(args, "text_format", "md") or "md",
        media_choice="mp3" if getattr(args, "mp3", False) else ("mp4" if getattr(args, "mp4", False) else None),
        quality=getattr(args, "quality", None),
        terabox_cookie=tb_cookie,
        terabox_preview=bool(getattr(args, "terabox_preview", False)),
    )


def _batch_is_pure_web(batch_file: Path) -> bool:
    try:
        lines = [
            ln.strip()
            for ln in batch_file.expanduser().read_text(encoding="utf-8-sig", errors="replace").splitlines()
            if ln.strip() and not ln.strip().startswith("#")
        ]
    except OSError:
        return False
    return bool(lines) and all(
        ln.lower().startswith(("http://", "https://")) and not is_telegram_url(ln)
        for ln in lines
    )


async def run(args) -> int:
    opts = build_options(args)
    if not args.no_banner:
        print_banner()

    if getattr(args, "resume", False):
        await resume_all_incomplete(opts)
        return 0
    if getattr(args, "incomplete", False):
        await incomplete_menu_loop(opts)
        return 0

    # Non-Telegram URLs and --web never wait for Telegram login or MTProto!
    if (
        getattr(args, "web", False)
        or (args.link and not is_telegram_url(args.link))
        or (args.batch and _batch_is_pure_web(Path(args.batch)))
    ):
        if args.link:
            await web_direct_mode(opts, url=args.link)
        elif args.batch:
            await web_batch_mode(opts, batch_file=Path(args.batch))
        else:
            await web_menu_loop(opts)
        return 0

    creds = load_credentials(args)
    session_note = auto_import_session()
    if session_note:
        console.print(Text("[*] Session: {0}".format(session_note), style="dim green"))

    console.print(Text("[*] Connecting to Telegram…", style="dim"))
    client = await open_client(creds)
    try:
        me = await client.get_me()
        who = "@" + me.username if getattr(me, "username", None) else (getattr(me, "first_name", None) or str(me.id))
        status = Text()
        status.append("  ●  Connected as ", style="green")
        status.append(who, style="bold white")
        status.append("\n  Session:   ", style="dim")
        status.append(str(SESSION_FILE), style="dim")
        status.append("\n  Downloads: ", style="dim")
        status.append(str(opts.output), style="dim")
        console.print(Panel(status, title="Session", border_style="green", title_align="left"))

        if args.link:
            await direct_mode(client, opts, url=args.link)
        elif args.batch:
            await batch_mode(client, opts, batch_file=Path(args.batch))
        else:
            await menu_loop(client, opts)
    finally:
        await client.disconnect()
        harden_session_permissions()
    return 0


def main() -> int:
    try:
        args = build_parser().parse_args()
        if getattr(args, "terabox_cookie", None):
            save_terabox_cookie(args.terabox_cookie)
        # Offline maintenance commands never touch the network or the session.
        if args.import_profile:
            return import_profile(Path(args.import_profile))
        if args.export_profile is not None:
            return export_profile(None if args.export_profile == "@auto" else Path(args.export_profile))
        if args.doctor:
            return doctor()
        if args.logout:
            return do_logout()
        return asyncio.run(run(args))
    except KeyboardInterrupt:
        console.print(Text("\n[i] Cancelled by user. Bye!", style="yellow"))
        return 130
    except TMediaError as exc:
        console.print(Text("[!] Error: {0}".format(exc), style="bold red"))
        return 1
    except Exception as exc:
        # Deliberately never print a traceback, even for unexpected failures.
        console.print(Text("[!] Error: {0}".format(humanize_error(exc)), style="bold red"))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
__TMEDIA_PY_SOURCE_9F3C21__
chmod 0644 "$TM_PY"

# Syntax gate. ast.parse (not py_compile) so no __pycache__ is written.
if ! env PYTHONDONTWRITEBYTECODE=1 "$TM_VENV/bin/python" -c \
        'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$TM_PY"; then
    fail "Embedded Python source failed syntax validation."
fi

# ---------------------------------------------------------------------------
# 7. Register the global 'tmedia' command
# ---------------------------------------------------------------------------
step "Registering 'tmedia' command..."
mkdir -p -- "$(dirname -- "$TM_BIN")"
rm -f -- "$TM_BIN"
cat > "$TM_BIN" <<'__TMEDIA_WRAPPER_9F3C21__'
#!/usr/bin/env bash
# Global launcher: activate the private venv and run the embedded source.
set -euo pipefail
VENV="/opt/tmedia/venv"
APP="/opt/tmedia/tmedia.py"
if [[ ! -x "$VENV/bin/python" || ! -f "$APP" ]]; then
    printf '[!] Error: tmedia installation is incomplete. Re-run install_tmedia.sh.\n' >&2
    exit 1
fi
# shellcheck disable=SC1091
source "$VENV/bin/activate" 2>/dev/null || true
exec "$VENV/bin/python" "$APP" "$@"
__TMEDIA_WRAPPER_9F3C21__
chmod 0755 "$TM_BIN"
chmod 0755 "$TM_PREFIX"

# ---------------------------------------------------------------------------
# 8. Make ~/Downloads and ~/.config/tmedia belong to the REAL user
# ---------------------------------------------------------------------------
step "Preparing ~/Downloads and ~/.config/tmedia for '$REAL_USER' ..."
if command -v runuser >/dev/null 2>&1; then
    runuser -u "$REAL_USER" -- mkdir -p "$REAL_HOME/Downloads" "$REAL_HOME/.config/tmedia"
elif command -v sudo >/dev/null 2>&1; then
    sudo -u "$REAL_USER" mkdir -p "$REAL_HOME/Downloads" "$REAL_HOME/.config/tmedia"
else
    install -d -o "$REAL_UID" -g "$REAL_GID" -m 0755 "$REAL_HOME/Downloads" "$REAL_HOME/.config"
    install -d -o "$REAL_UID" -g "$REAL_GID" -m 0700 "$REAL_HOME/.config/tmedia"
fi
chown "$REAL_UID:$REAL_GID" "$REAL_HOME/Downloads" "$REAL_HOME/.config/tmedia" 2>/dev/null || true
chmod 0700 "$REAL_HOME/.config/tmedia"

# ---------------------------------------------------------------------------
# 9. Success -> the EXIT trap removes build files, pip cache and THIS script
# ---------------------------------------------------------------------------
INSTALL_OK=1
printf '\n[+] tmedia v%s installed successfully.\n' "$TM_VERSION"
printf '[+] Just type  tmedia  in any terminal to launch the tool.\n'
printf '[+] First run asks once for API ID, API HASH and phone login.\n'
