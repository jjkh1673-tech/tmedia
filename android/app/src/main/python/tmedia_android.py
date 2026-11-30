# -*- coding: utf-8 -*-
"""
tmedia_android.py -- Chaquopy Python 3.11 engine for the tmedia Android app.

100% feature parity with tmedia CLI v1.5.0:
  * Single-account Telethon MTProto resolver:
      - public t.me/<user>/<id>, t.me/s/<user>/<id>, forum topics, ?single
      - private t.me/c/<id>/<id>, t.me/c/<id>/<topic>/<id>, tg://resolve, tg://privatepost
      - GetChannels(InputChannel(id, 0)), GetChats, GetDialogFiltersRequest,
        active + archived (folder=1) + monoforum dialogs, GetSavedDialogsRequest,
        GetLeftChannelsRequest diagnostics, channels.GetMessages fallback,
        Saved Messages ('me') forward recovery, ?comment= linked discussion groups,
        grouped_id album sibling resolution & full multi-item album extraction
      - MessageMediaWebPage, MessageMediaGame, MessageMediaPaidMedia unwrapping
      - Parallel strided iter_download + os.pwrite chunk writer with automatic
        download_media fallback and message timestamp mtime restoration
      - Portable .tar.gz profile export/import (zero re-login across PC & Android)
  * Formatted Text-Only (.md / .txt / plain) exporter:
      - Exact UTF-16 entity reconstruction (Bold, CommonMark *Italic*, Strike,
        Spoiler, Code, Fenced Pre + language, Multi-line Blockquote, Links,
        Mentions) + context-aware filename detection (Unicode/Bengali & code)
  * Universal Web Downloader (zero Telegram login needed):
      - Direct HTTP/HTTPS files (HEAD + Range GET + Content-Disposition + Dropbox)
      - Video & Social extractor via yt-dlp (MP4 qualities up to 4K + MP3 audio
        via Kotlin FFmpegKit + adaptive video/audio lossless muxing)
      - Arbitrary HTML page media/PDF/ZIP/stream scanner
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import http.cookiejar
import json
import math
import mimetypes
import os
import posixpath
import re
import shutil
import sqlite3
import struct
import tarfile
import threading
import time
import unicodedata
import uuid
from datetime import datetime
from html.parser import HTMLParser
from pathlib import Path
from typing import Optional
from urllib.error import HTTPError
from urllib.parse import parse_qs, unquote, urlencode, urljoin, urlparse, urlunparse
from urllib.request import HTTPCookieProcessor, Request, build_opener

from telethon import TelegramClient, functions, helpers
import telethon.errors as tg_errors
from telethon.tl import types

__version__ = "1.5.0"
CHUNK_SIZE = 256 * 1024

HOME_DIR = Path(os.environ.get("HOME") or os.path.expanduser("~"))
CONFIG_DIR = HOME_DIR / ".config" / "tmedia"
CONFIG_FILE = CONFIG_DIR / "config.json"
SESSION_FILE = CONFIG_DIR / "session.session"
INCOMPLETE_FILE = CONFIG_DIR / "incomplete.json"
STAGING_DIR = HOME_DIR / "staging"
PROFILE_MEMBERS = ("config.json", "session.session")
_INCOMPLETE_LOCK = threading.Lock()


def _now_local_str() -> str:
    return datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S")


def _encode_chunk_ranges(chunk_indices) -> list:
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


def _incomplete_job_id(kind: str, raw_url: str, media_mode: str, quality_height: int, format_id: str, album_msg_id: int) -> str:
    raw = "{0}|{1}|{2}|{3}|{4}|{5}".format(kind, raw_url, media_mode, quality_height, format_id, album_msg_id).encode("utf-8", errors="replace")
    return hashlib.sha256(raw).hexdigest()[:16]


def _dir_bytes(path_str: str) -> int:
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

    if not item.get("sparse"):
        jb = _dir_bytes(item.get("job_dir") or "")
        if jb > dl:
            dl = jb
    if tot_int and dl > tot_int:
        dl = tot_int
    rem = max(0, tot_int - dl) if tot_int else None
    item["downloaded_bytes"] = dl
    item["total_bytes"] = tot_int
    item["remaining_bytes"] = rem
    return item


def _save_incomplete_unlocked(items: list) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    tmp = CONFIG_DIR / (".incomplete-" + uuid.uuid4().hex + ".json")
    payload = json.dumps({"version": 1, "items": items}, ensure_ascii=False, indent=2).encode("utf-8")
    fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
    try:
        os.write(fd, payload)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(str(tmp), str(INCOMPLETE_FILE))


def _load_incomplete_raw() -> list:
    with _INCOMPLETE_LOCK:
        if not INCOMPLETE_FILE.is_file():
            return []
        try:
            data = json.loads(INCOMPLETE_FILE.read_text(encoding="utf-8", errors="replace"))
        except (OSError, ValueError):
            return []
        raw_items = data.get("items") if isinstance(data, dict) else []
        if not isinstance(raw_items, list):
            return []
        out = [_refresh_incomplete_record(e) for e in raw_items if isinstance(e, dict) and e.get("id") and e.get("source_url")]
        out.sort(key=lambda x: str(x.get("updated_at") or x.get("started_at") or ""), reverse=True)
        return out


def _get_incomplete_entry(job_id: str) -> Optional[dict]:
    for item in _load_incomplete_raw():
        if item.get("id") == job_id:
            return item
    return None


def _upsert_incomplete(record: dict) -> None:
    with _INCOMPLETE_LOCK:
        existing = []
        if INCOMPLETE_FILE.is_file():
            try:
                data = json.loads(INCOMPLETE_FILE.read_text(encoding="utf-8", errors="replace"))
                if isinstance(data, dict) and isinstance(data.get("items"), list):
                    existing = [e for e in data["items"] if isinstance(e, dict) and e.get("id")]
            except (OSError, ValueError):
                existing = []
        rid = record["id"]
        prev = next((e for e in existing if e.get("id") == rid), None)
        merged = dict(prev or {})
        merged.update(record)
        if prev and prev.get("started_at"):
            merged["started_at"] = prev["started_at"]
        cleaned = _refresh_incomplete_record(merged)
        kept = [e for e in existing if e.get("id") != rid]
        kept.insert(0, cleaned)
        _save_incomplete_unlocked(kept)


def list_incomplete() -> str:
    return json.dumps({"ok": True, "items": _load_incomplete_raw()})


def remove_incomplete(job_id: str, delete_files: bool = True) -> str:
    if not job_id:
        return json.dumps({"ok": True})
    removed = None
    with _INCOMPLETE_LOCK:
        if INCOMPLETE_FILE.is_file():
            try:
                data = json.loads(INCOMPLETE_FILE.read_text(encoding="utf-8", errors="replace"))
                existing = data.get("items") if isinstance(data, dict) else []
                kept = []
                for e in (existing or []):
                    if isinstance(e, dict) and e.get("id") == job_id:
                        removed = e
                    elif isinstance(e, dict):
                        kept.append(e)
                _save_incomplete_unlocked(kept)
            except (OSError, ValueError):
                pass
    if delete_files:
        jd = (removed or {}).get("job_dir") or str(STAGING_DIR / job_id)
        if jd:
            shutil.rmtree(jd, ignore_errors=True)
    return json.dumps({"ok": True})


def clear_all_incomplete() -> str:
    items = _load_incomplete_raw()
    for it in items:
        remove_incomplete(str(it.get("id") or ""), delete_files=True)
    return json.dumps({"ok": True, "cleared": len(items)})

TELEGRAM_HOSTS = {
    "t.me",
    "www.t.me",
    "telegram.me",
    "www.telegram.me",
    "telegram.dog",
    "www.telegram.dog",
}

_WEB_USER_AGENT = (
    "Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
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
    "application/msword",
    "application/vnd.",
    "application/epub",
    "application/json",
    "application/xml",
    "text/plain",
    "text/csv",
    "image/",
)

_GENERIC_OPENERS = {
    "hi", "hello", "hey", "hey guys", "hey everyone", "hello everyone",
    "assalamu alaikum", "update", "important", "note", "notice", "read this",
    "new post", "announcement",
}


class TMediaError(Exception):
    """User-facing error."""


def ensure_dirs() -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    STAGING_DIR.mkdir(parents=True, exist_ok=True)


def humanize_error(exc: BaseException) -> str:
    if isinstance(exc, TMediaError):
        return str(exc)
    name = type(exc).__name__
    msg = str(exc)
    mapping = {
        "ChannelPrivateError": "Private channel/group is inaccessible (this account is not a member).",
        "ChatForwardsRestrictedError": "Saving/forwarding is restricted by the owner of this chat.",
        "ChannelInvalidError": "Channel does not exist or link is invalid.",
        "MsgIdInvalidError": "Message ID does not exist or was deleted.",
        "UsernameInvalidError": "That Telegram username does not exist.",
        "UsernameNotOccupiedError": "That Telegram username does not exist.",
        "PhoneCodeInvalidError": "Invalid verification code. Please check and retry.",
        "PhoneCodeExpiredError": "Verification code expired. Request a new code.",
        "SessionPasswordNeededError": "Two-factor authentication password is required.",
        "PasswordHashInvalidError": "Incorrect two-factor password.",
        "AuthKeyUnregisteredError": "Telegram session expired. Please reconnect your account.",
        "FloodWaitError": "Telegram rate limit hit. Wait a moment and try again.",
        "ApiIdInvalidError": "Invalid Telegram API ID or API Hash.",
    }
    if name in mapping:
        return mapping[name]
    if "Could not find the input entity" in msg:
        return "Could not resolve this chat with your connected Telegram account."
    return msg.splitlines()[0][:180] if msg else name


def safe_filename(name: str) -> str:
    cleaned = name.replace("\x00", "").replace("\\", "/")
    cleaned = os.path.basename(cleaned)
    cleaned = "".join(ch for ch in cleaned if ch.isprintable()).strip()
    cleaned = re.sub(r'[<>:"/\\|?*]+', " ", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    if cleaned in {"", ".", ".."}:
        return "tmedia_file"
    if len(cleaned.encode("utf-8", "ignore")) <= 200:
        return cleaned
    stem, ext = os.path.splitext(cleaned)
    ext_b = ext.encode("utf-8", "ignore")[:24]
    stem_b = stem.encode("utf-8", "ignore")[: 200 - len(ext_b)]
    return stem_b.decode("utf-8", "ignore") + ext_b.decode("utf-8", "ignore")


# ---------------------------------------------------------------------------
# Telegram Link Parsing & Deep Single-Account Resolution
# ---------------------------------------------------------------------------


def is_telegram_url(raw: str) -> bool:
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        return False
    if text.lower().startswith("tg://"):
        return True
    candidate = text if "://" in text else "https://" + text.lstrip("/")
    host = (urlparse(candidate).hostname or "").lower()
    return host in TELEGRAM_HOSTS


def parse_link(raw: str) -> dict:
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        raise TMediaError("Empty link.")
    if text.lower().startswith("tg://"):
        p = urlparse(text)
        act = (p.netloc or "").lower()
        qs = parse_qs(p.query)
        if act == "resolve":
            dom = (qs.get("domain") or [""])[0].strip().lstrip("@")
            post_raw = (qs.get("post") or [""])[0].strip()
            if not dom or not post_raw.isdigit():
                raise TMediaError("Unsupported tg://resolve link.")
            return {
                "raw": raw,
                "entity": dom,
                "channel_id": None,
                "message_id": int(post_raw),
                "topic_id": int(qs["thread"][0]) if qs.get("thread") and qs["thread"][0].isdigit() else None,
                "comment_id": int(qs["comment"][0]) if qs.get("comment") and qs["comment"][0].isdigit() else None,
                "kind": "public",
                "single": "single" in qs,
            }
        if act == "privatepost":
            ch = (qs.get("channel") or [""])[0].strip()
            post_raw = (qs.get("post") or [""])[0].strip()
            if not ch.isdigit() or not post_raw.isdigit():
                raise TMediaError("Unsupported tg://privatepost link.")
            cid = int(ch)
            return {
                "raw": raw,
                "entity": int("-100" + str(cid)),
                "channel_id": cid,
                "message_id": int(post_raw),
                "topic_id": int(qs["thread"][0]) if qs.get("thread") and qs["thread"][0].isdigit() else None,
                "comment_id": int(qs["comment"][0]) if qs.get("comment") and qs["comment"][0].isdigit() else None,
                "kind": "private",
                "single": "single" in qs,
            }
        raise TMediaError("Unsupported tg:// link.")

    if "://" not in text:
        text = "https://" + text.lstrip("/")
    p = urlparse(text)
    if (p.hostname or "").lower() not in TELEGRAM_HOSTS:
        raise TMediaError("Not a Telegram link.")
    segs = [s for s in posixpath.normpath(p.path).split("/") if s and s != "."]
    if not segs or segs[0].startswith("+") or segs[0].lower() == "joinchat":
        raise TMediaError("Channel invite links cannot download posts directly; open a post link instead.")
    if segs[0].lower() == "s" and len(segs) >= 2:
        segs = segs[1:]
    if len(segs) >= 3 and segs[1].lower() == "s":
        raise TMediaError("Telegram Stories cannot be downloaded via message links.")
    qs = parse_qs(p.query)
    comment_id = int(qs["comment"][0]) if qs.get("comment") and qs["comment"][0].isdigit() else None
    topic_hint = int(qs["thread"][0]) if qs.get("thread") and qs["thread"][0].isdigit() else None
    single = "single" in qs

    if segs[0].lower() == "c":
        if len(segs) == 3 and segs[1].isdigit() and segs[2].isdigit():
            cid = int(segs[1])
            return {
                "raw": raw, "entity": int("-100" + str(cid)), "channel_id": cid,
                "message_id": int(segs[2]), "topic_id": topic_hint, "comment_id": comment_id,
                "kind": "private", "single": single,
            }
        if len(segs) == 4 and segs[1].isdigit() and segs[2].isdigit() and segs[3].isdigit():
            cid = int(segs[1])
            return {
                "raw": raw, "entity": int("-100" + str(cid)), "channel_id": cid,
                "message_id": int(segs[3]), "topic_id": int(segs[2]), "comment_id": comment_id,
                "kind": "private", "single": single,
            }
        raise TMediaError("Invalid private Telegram post link.")

    if len(segs) == 2 and segs[1].isdigit():
        return {
            "raw": raw, "entity": segs[0].lstrip("@"), "channel_id": None,
            "message_id": int(segs[1]), "topic_id": topic_hint, "comment_id": comment_id,
            "kind": "public", "single": single,
        }
    if len(segs) == 3 and segs[1].isdigit() and segs[2].isdigit():
        return {
            "raw": raw, "entity": segs[0].lstrip("@"), "channel_id": None,
            "message_id": int(segs[2]), "topic_id": int(segs[1]), "comment_id": comment_id,
            "kind": "public", "single": single,
        }
    raise TMediaError("Could not parse Telegram post link.")


def _load_creds_dict() -> Optional[dict]:
    if not CONFIG_FILE.is_file():
        return None
    try:
        data = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
        api_id = int(data.get("api_id") or 0)
        api_hash = str(data.get("api_hash") or "").strip()
        phone = str(data.get("phone") or "").strip()
        if api_id > 0 and len(api_hash) == 32:
            return {"api_id": api_id, "api_hash": api_hash, "phone": phone}
    except Exception:
        pass
    return None


def _read_config_json() -> dict:
    try:
        if CONFIG_FILE.is_file():
            d = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
            if isinstance(d, dict):
                return d
    except Exception:
        pass
    return {}


def _write_config_json(data: dict) -> None:
    ensure_dirs()
    CONFIG_FILE.write_text(json.dumps(data, indent=2), encoding="utf-8")


def _save_creds_dict(api_id: int, api_hash: str, phone: str) -> None:
    data = _read_config_json()
    data.update({"api_id": int(api_id), "api_hash": api_hash.strip(), "phone": phone.strip()})
    _write_config_json(data)


def _normalize_terabox_cookie(raw: Optional[str]) -> str:
    val = (raw or "").strip().strip('"').strip("'")
    if not val:
        return ""
    if val.lower().startswith("cookie:"):
        val = val[7:].strip()
    if "=" not in val:
        return "ndus=" + val
    return val


def get_terabox_cookie() -> str:
    return _normalize_terabox_cookie(_read_config_json().get("terabox_cookie"))


def save_terabox_cookie(raw: str) -> str:
    norm = _normalize_terabox_cookie(raw)
    data = _read_config_json()
    if norm:
        data["terabox_cookie"] = norm
    else:
        data.pop("terabox_cookie", None)
    _write_config_json(data)
    return json.dumps({"ok": True, "saved": bool(norm)})


def _is_valid_session() -> bool:
    if not SESSION_FILE.is_file() or SESSION_FILE.stat().st_size == 0:
        return False
    try:
        con = sqlite3.connect(str(SESSION_FILE))
        cur = con.execute("SELECT auth_key FROM sessions LIMIT 1")
        row = cur.fetchone()
        con.close()
        return bool(row and row[0])
    except Exception:
        return False


def get_telegram_status() -> str:
    ensure_dirs()
    creds = _load_creds_dict()
    valid_session = _is_valid_session()
    user_label = ""
    if creds and valid_session:
        async def _probe():
            client = TelegramClient(str(SESSION_FILE), creds["api_id"], creds["api_hash"])
            await client.connect()
            try:
                if await client.is_user_authorized():
                    me = await client.get_me()
                    return ("@" + me.username) if getattr(me, "username", None) else (getattr(me, "first_name", None) or str(me.id))
                return None
            finally:
                await client.disconnect()
        try:
            res = asyncio.run(_probe())
            if res:
                user_label = res
            else:
                valid_session = False
        except Exception:
            pass
    return json.dumps({
        "has_credentials": bool(creds),
        "api_id": str(creds["api_id"]) if creds else "",
        "phone": creds["phone"] if creds else "",
        "authorized": bool(creds and valid_session),
        "account": user_label or (creds["phone"] if (creds and valid_session) else ""),
        "config_dir": str(CONFIG_DIR),
    })


_PENDING_AUTH = {}


def request_telegram_code(api_id_str: str, api_hash: str, phone: str) -> str:
    ensure_dirs()
    try:
        api_id = int(api_id_str.strip())
    except Exception:
        return json.dumps({"ok": False, "error": "API ID must be a valid integer."})
    api_hash = (api_hash or "").strip()
    phone = (phone or "").strip()
    if len(api_hash) != 32 or not re.fullmatch(r"[0-9a-fA-F]{32}", api_hash):
        return json.dumps({"ok": False, "error": "API Hash must be 32 hexadecimal characters."})
    if not phone:
        return json.dumps({"ok": False, "error": "Enter your Telegram phone number (e.g. +8801... )."})
    _save_creds_dict(api_id, api_hash, phone)

    async def _send():
        client = TelegramClient(str(SESSION_FILE), api_id, api_hash)
        await client.connect()
        try:
            if await client.is_user_authorized():
                me = await client.get_me()
                return {"ok": True, "already_authorized": True, "account": "@" + me.username if getattr(me, "username", None) else phone}
            sent = await client.send_code_request(phone)
            _PENDING_AUTH["phone_code_hash"] = sent.phone_code_hash
            _PENDING_AUTH["phone"] = phone
            return {"ok": True, "already_authorized": False}
        finally:
            await client.disconnect()

    try:
        return json.dumps(asyncio.run(_send()))
    except Exception as exc:
        return json.dumps({"ok": False, "error": humanize_error(exc)})


def verify_telegram_code(code: str, password: str = "") -> str:
    creds = _load_creds_dict()
    if not creds:
        return json.dumps({"ok": False, "error": "Save API ID and API Hash first."})

    async def _verify():
        client = TelegramClient(str(SESSION_FILE), creds["api_id"], creds["api_hash"])
        await client.connect()
        try:
            if not await client.is_user_authorized():
                try:
                    if code.strip() and _PENDING_AUTH.get("phone_code_hash"):
                        await client.sign_in(
                            phone=_PENDING_AUTH.get("phone") or creds["phone"],
                            code=code.strip(),
                            phone_code_hash=_PENDING_AUTH["phone_code_hash"],
                        )
                    elif password:
                        await client.sign_in(password=password)
                    else:
                        return {"ok": False, "error": "Enter the verification code sent to Telegram."}
                except tg_errors.SessionPasswordNeededError:
                    if password:
                        await client.sign_in(password=password)
                    else:
                        return {"ok": False, "needs_password": True, "error": "2FA password required."}
            me = await client.get_me()
            who = ("@" + me.username) if getattr(me, "username", None) else (getattr(me, "first_name", None) or creds["phone"])
            return {"ok": True, "account": who}
        finally:
            await client.disconnect()

    try:
        return json.dumps(asyncio.run(_verify()))
    except Exception as exc:
        return json.dumps({"ok": False, "error": humanize_error(exc)})


def import_profile_archive(tar_path: str) -> str:
    ensure_dirs()
    p = Path(tar_path)
    if not p.is_file():
        return json.dumps({"ok": False, "error": "Selected archive does not exist."})
    try:
        restored = []
        with tarfile.open(str(p), "r:*") as tf:
            for member in tf.getmembers():
                if not member.isfile():
                    continue
                base = os.path.basename(member.name.replace("\\", "/"))
                if member.name.startswith("/") or ".." in Path(member.name).parts or base not in PROFILE_MEMBERS:
                    continue
                src = tf.extractfile(member)
                if src is None:
                    continue
                dest = CONFIG_DIR / base
                dest.write_bytes(src.read())
                os.chmod(dest, 0o600)
                restored.append(base)
        if not restored:
            return json.dumps({"ok": False, "error": "Archive does not contain config.json or session.session."})
        return json.dumps({"ok": True, "restored": restored})
    except Exception as exc:
        return json.dumps({"ok": False, "error": humanize_error(exc)})


def export_profile_archive(dest_path: str) -> str:
    ensure_dirs()
    existing = [CONFIG_DIR / n for n in PROFILE_MEMBERS if (CONFIG_DIR / n).is_file()]
    if not existing:
        return json.dumps({"ok": False, "error": "No saved config or session to export yet."})
    try:
        with tarfile.open(dest_path, "w:gz") as tf:
            for item in existing:
                tf.add(str(item), arcname=item.name)
        return json.dumps({"ok": True, "path": dest_path})
    except Exception as exc:
        return json.dumps({"ok": False, "error": humanize_error(exc)})


def logout_telegram() -> str:
    for item in (SESSION_FILE, CONFIG_FILE):
        try:
            item.unlink(missing_ok=True)
        except OSError:
            pass
    _PENDING_AUTH.clear()
    return json.dumps({"ok": True})


# ---------------------------------------------------------------------------
# Deep Single-Account Peer, Comment, Saved Forward & Album Resolution
# ---------------------------------------------------------------------------


async def _find_in_folders(client: TelegramClient, channel_id: int) -> Optional[object]:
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
        except Exception:
            pass

    found = await _find_in_saved_dialogs(client, channel_id)
    if found is not None:
        return found

    if await _was_left_channel(client, channel_id):
        raise TMediaError(
            "Your account left private channel {0}. Rejoin it in Telegram with this account and retry.".format(channel_id)
        )
    if saw_private:
        raise TMediaError(
            "Your account is not a member of private channel {0}. Join it in Telegram first (or forward the post to Saved Messages), then retry.".format(channel_id)
        )
    raise TMediaError(
        "Your account cannot access private channel {0} (not a member, or link invalid). Join it in Telegram (or forward the post to Saved Messages) and retry.".format(channel_id)
    )


async def _fetch_from_entity(client: TelegramClient, entity, message_id: int):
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


async def _recover_saved_forward(client: TelegramClient, link: dict):
    cid = link["channel_id"]
    if link["kind"] != "private" or cid is None:
        return None
    try:
        hist = await client.get_messages("me", limit=100)
    except Exception:
        return None
    for msg in hist or []:
        fwd = getattr(msg, "fwd_from", None)
        if not fwd:
            continue
        for peer, pid in (
            (getattr(fwd, "from_id", None), getattr(fwd, "channel_post", None)),
            (getattr(fwd, "saved_from_peer", None), getattr(fwd, "saved_from_msg_id", None)),
        ):
            if getattr(peer, "channel_id", None) == cid and pid == link["message_id"]:
                return msg
    return None


async def resolve_comment(client: TelegramClient, link: dict, entity, base_message):
    if not link.get("comment_id"):
        return entity, base_message
    target = entity or link["entity"]
    cid = link["comment_id"]
    try:
        message = await client.get_messages(target, ids=cid)
        if message is not None:
            return target, message
    except Exception:
        pass
    try:
        replies = await client.get_messages(target, reply_to=link["message_id"], limit=200)
        for message in replies or []:
            if getattr(message, "id", None) == cid:
                return target, message
    except Exception:
        pass
    try:
        result = await client(
            functions.messages.GetDiscussionMessageRequest(peer=target, msg_id=link["message_id"])
        )
        for message in getattr(result, "messages", None) or []:
            if getattr(message, "id", None) == cid:
                return (getattr(message, "peer_id", None) or target), message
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
            comment_msg = await client.get_messages(discussion_peer, ids=cid)
            if comment_msg is not None:
                return discussion_peer, comment_msg
    except Exception:
        pass
    return target, base_message


async def _resolve_message(client: TelegramClient, link: dict, text_mode: bool = False):
    ent = link["entity"]
    msg = None
    last_error = None

    try:
        msg = await _fetch_from_entity(client, ent, link["message_id"])
    except Exception as exc:
        last_error = exc

    if msg is None and link["kind"] == "private":
        try:
            msg = await _fetch_from_entity(client, types.PeerChannel(link["channel_id"]), link["message_id"])
            if msg is not None:
                ent = types.PeerChannel(link["channel_id"])
        except Exception as exc:
            if not isinstance(exc, ValueError) or last_error is None:
                last_error = exc

    if msg is None and link["kind"] == "private":
        try:
            resolved = await resolve_private_chat(client, link["channel_id"])
            ent = resolved
            msg = await _fetch_from_entity(client, ent, link["message_id"])
        except Exception as exc:
            if isinstance(exc, TMediaError) or not isinstance(exc, ValueError) or isinstance(last_error, ValueError) or last_error is None:
                last_error = exc

    if msg is None and link["kind"] == "private":
        fwd = await _recover_saved_forward(client, link)
        if fwd is not None:
            return ent, fwd

    if msg is None and link["kind"] == "public":
        try:
            ent = await client.get_entity(link["entity"])
            msg = await _fetch_from_entity(client, ent, link["message_id"])
        except Exception as exc:
            if isinstance(exc, TMediaError) or not isinstance(exc, ValueError) or isinstance(last_error, ValueError) or last_error is None:
                last_error = exc

    if msg is None:
        if last_error is not None:
            raise last_error
        raise TMediaError("Post #{0} not found or deleted.".format(link["message_id"]))

    ent, msg = await resolve_comment(client, link, ent, msg)

    if text_mode:
        raw, _ = extract_post_text(msg)
        if not raw.strip() and getattr(msg, "grouped_id", None):
            gid = msg.grouped_id
            probe_ids = list(range(max(1, link["message_id"] - 5), link["message_id"] + 6))
            try:
                sibs = await client.get_messages(getattr(msg, "peer_id", None) or ent, ids=probe_ids)
                for s in sibs or []:
                    if s is not None and getattr(s, "grouped_id", None) == gid:
                        s_raw, _ = extract_post_text(s)
                        if s_raw.strip():
                            return ent, s
            except Exception:
                pass
        return ent, msg

    if getattr(msg, "file", None) is None and getattr(msg, "grouped_id", None):
        gid = msg.grouped_id
        probe_ids = list(range(max(1, link["message_id"] - 5), link["message_id"] + 6))
        try:
            sibs = await client.get_messages(getattr(msg, "peer_id", None) or ent, ids=probe_ids)
            for s in sibs or []:
                if s is not None and getattr(s, "grouped_id", None) == gid and getattr(s, "file", None) is not None:
                    return ent, s
        except Exception:
            pass
    return ent, msg


async def _collect_album_messages(client: TelegramClient, ent, msg, link: dict):
    gid = getattr(msg, "grouped_id", None)
    if not gid or link.get("single"):
        return [msg]
    base_id = getattr(msg, "id", None) or link["message_id"]
    probe_ids = list(range(max(1, base_id - 9), base_id + 10))
    target_ent = getattr(msg, "peer_id", None) or ent
    try:
        sibs = await client.get_messages(target_ent, ids=probe_ids)
        items = [s for s in (sibs or []) if s is not None and getattr(s, "grouped_id", None) == gid and _inspect_media(s, link) is not None]
        if items:
            items.sort(key=lambda m: getattr(m, "id", 0))
            return items
    except Exception:
        pass
    return [msg]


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
    return "Message #{0} contains no downloadable media.".format(msg_id)


def _extract_unwrapped_media(message):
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


def _inspect_media(message, link: dict) -> Optional[dict]:
    media_file = getattr(message, "file", None)
    extra_media = _extract_unwrapped_media(message) if media_file is None else None
    if media_file is None and extra_media is None:
        return None

    source_obj = media_file if media_file is not None else extra_media
    mime = getattr(source_obj, "mime_type", None) or "application/octet-stream"
    size = getattr(source_obj, "size", None)
    date = getattr(message, "date", None)
    try:
        file_ext = getattr(media_file, "ext", None) if media_file is not None else None
    except Exception:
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
        name = "{0}_{1}_{2}{3}".format("photo" if is_photo else "media", stamp, getattr(message, "id", link["message_id"]), ext)

    return {
        "name": safe_filename(name),
        "size": size,
        "mime": mime,
        "date": date,
        "document": document if is_document else None,
        "target": extra_media,
        "message_id": getattr(message, "id", link["message_id"]),
    }


async def _parallel_download(
    client: TelegramClient,
    document,
    tmp: Path,
    size: int,
    workers: int,
    emit_cb,
    cancel_cb,
    completed_chunks: Optional[set] = None,
    on_chunk_cb=None,
) -> bool:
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
    n_workers = max(1, min(max(1, workers), total_chunks))
    stride = n_workers * chunk
    can_resume = bool(completed_chunks) and tmp.exists() and tmp.stat().st_size == size
    done_set = {int(c) for c in (completed_chunks or set()) if 0 <= int(c) < total_chunks} if can_resume else set()
    completed = sum(min(chunk, size - c * chunk) for c in done_set)
    fd = -1
    t0 = time.monotonic()
    if completed > 0:
        emit_cb("Resuming ({0}x)".format(n_workers), completed, size, 0.0)

    async def worker(index: int) -> None:
        nonlocal completed
        k = index
        while k < total_chunks and k in done_set:
            k += n_workers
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
                if cancel_cb():
                    raise TMediaError("Download cancelled.")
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
                    dt = max(0.05, time.monotonic() - t0)
                    emit_cb("Downloading ({0}x)".format(n_workers), completed, size, completed / dt)
                    if on_chunk_cb is not None:
                        on_chunk_cb(completed, done_set)
                position += stride
        finally:
            await stream.close()

    try:
        if can_resume:
            fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY, 0o600)
        else:
            fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            os.ftruncate(fd, size)
        tasks = [asyncio.create_task(worker(i)) for i in range(n_workers)]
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
        return False
    finally:
        if fd >= 0:
            os.close(fd)

    return completed == size and tmp.exists() and tmp.stat().st_size == size


def _apply_metadata(path: Path, date: Optional[datetime]) -> None:
    try:
        if date is not None:
            stamp = date.timestamp()
            os.utime(path, (stamp, stamp))
    except OSError:
        pass


# ---------------------------------------------------------------------------
# Text Formatting & Context-Aware Naming (.md) -- exact v1.4.1 engine
# ---------------------------------------------------------------------------


def format_telegram_text(raw: str, entities=None) -> str:
    if not raw:
        return ""
    if not entities:
        return raw

    u16 = helpers.add_surrogate(raw)
    n = len(u16)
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


def extract_post_text(message):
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


# ---------------------------------------------------------------------------
# Universal Web Probe, yt-dlp Inspector & HTML Scanner
# ---------------------------------------------------------------------------


def normalize_web_url(raw: str) -> str:
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        raise TMediaError("Paste a valid URL.")
    if "://" not in text:
        text = "https://" + text.lstrip("/")
    p = urlparse(text)
    if (p.scheme or "").lower() not in {"http", "https"} or not p.netloc:
        raise TMediaError("Unsupported URL. Use an http://, https://, or Telegram link.")
    if (p.hostname or "").lower().endswith("dropbox.com") and p.path:
        qs = parse_qs(p.query, keep_blank_values=True)
        if qs.get("dl") != ["1"]:
            qs["dl"] = ["1"]
            flat = [(k, v) for k, vals in qs.items() for v in (vals or [""])]
            text = urlunparse(p._replace(query=urlencode(flat)))
    return text


def _parse_content_disposition(header: Optional[str]) -> Optional[str]:
    if not header:
        return None
    m1 = re.search(r"filename\*\s*=\s*(?:UTF-8|utf-8)''([^;\r\n]+)", header)
    if m1:
        return unquote(m1.group(1)).strip().strip("\"'")
    m2 = re.search(r'filename\s*=\s*"([^"\r\n]+)"', header)
    if m2:
        return unquote(m2.group(1)).strip()
    m3 = re.search(r"filename\s*=\s*([^;\r\n]+)", header)
    if m3:
        return unquote(m3.group(1)).strip().strip("\"'")
    return None


def _url_ext(url: str, disp: Optional[str] = None) -> str:
    if disp:
        e = os.path.splitext(disp)[1].lower()
        if e:
            return e
    path = unquote(urlparse(url).path or "")
    return ".tar.gz" if path.lower().endswith(".tar.gz") else os.path.splitext(path)[1].lower()


def probe_http_url(url: str, timeout: int = 16, extra_headers: Optional[dict] = None) -> Optional[dict]:
    opener = build_opener(HTTPCookieProcessor(http.cookiejar.CookieJar()))
    hdrs = {"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}
    if extra_headers:
        for hk, hv in extra_headers.items():
            if hv:
                hdrs[hk] = hv

    def attempt(method: str, extra=None):
        h = dict(hdrs)
        if extra:
            h.update(extra)
        req = Request(url, headers=h, method=method)
        with opener.open(req, timeout=timeout) as resp:
            ctype = (resp.headers.get("Content-Type") or "").split(";")[0].strip().lower()
            clen = None
            cl_raw = resp.headers.get("Content-Length")
            if cl_raw and cl_raw.strip().isdigit():
                clen = int(cl_raw.strip())
            elif resp.headers.get("Content-Range"):
                mcr = re.search(r"/(\d+)$", resp.headers.get("Content-Range", "").strip())
                if mcr:
                    clen = int(mcr.group(1))
            return {
                "url": url,
                "final_url": resp.geturl() or url,
                "content_type": ctype,
                "content_length": clen,
                "disposition_name": _parse_content_disposition(resp.headers.get("Content-Disposition")),
            }

    try:
        return attempt("HEAD")
    except HTTPError as exc:
        if exc.code in {400, 403, 405, 406, 501}:
            try:
                return attempt("GET", {"Range": "bytes=0-4095"})
            except Exception:
                return None
        if exc.code == 404:
            raise TMediaError("Page or file not found (HTTP 404).")
        return None
    except Exception:
        return None


def _derive_http_filename(probe: dict, forced_ext: Optional[str] = None) -> str:
    name = probe.get("disposition_name")
    if not name:
        base = unquote(os.path.basename(urlparse(probe["final_url"]).path.rstrip("/")))
        if base and base not in {"download", "file", "index.php", "index.html"}:
            name = base
    if not name:
        host = (urlparse(probe["final_url"]).hostname or "download").replace("www.", "").split(".")[0] or "file"
        name = "{0}_{1}".format(host, datetime.now().strftime("%Y%m%d_%H%M%S"))
    stem, ext = os.path.splitext(name)
    if forced_ext:
        name = stem + forced_ext
    elif not ext and probe.get("content_type"):
        g = mimetypes.guess_extension(probe["content_type"])
        if g == ".jpe":
            g = ".jpg"
        if g:
            name += g
    return safe_filename(name)


def _is_video_probe(probe: Optional[dict], raw_url: str) -> bool:
    if probe:
        ext = _url_ext(probe["final_url"], probe.get("disposition_name"))
        if probe["content_type"].startswith("video/") or ext in (_VIDEO_EXTS | _STREAM_EXTS):
            return True
    return _url_ext(raw_url) in (_VIDEO_EXTS | _STREAM_EXTS)


def _is_audio_probe(probe: Optional[dict], raw_url: str) -> bool:
    if probe:
        ext = _url_ext(probe["final_url"], probe.get("disposition_name"))
        if probe["content_type"].startswith("audio/") or ext in _AUDIO_EXTS:
            return True
    return _url_ext(raw_url) in _AUDIO_EXTS


def _is_direct_file_probe(probe: Optional[dict], raw_url: str) -> bool:
    if not probe or _is_video_probe(probe, raw_url) or _is_audio_probe(probe, raw_url):
        return False
    ct = probe["content_type"]
    if ct in {"text/html", "application/xhtml+xml"}:
        return False
    ext = _url_ext(probe["final_url"], probe.get("disposition_name"))
    return (
        ct.startswith(_DIRECT_MIME_PREFIXES)
        or ct == "application/octet-stream"
        or ext in _DIRECT_FILE_EXTS
        or bool(probe.get("disposition_name"))
    )


class _HTMLMediaParser(HTMLParser):
    def __init__(self, base_url: str):
        super().__init__()
        self.base_url = base_url
        self.items = []
        self._in_a = False
        self._href = None
        self._text = []

    def _add(self, prio: int, kind: str, raw_url: Optional[str], label: str = ""):
        val = (raw_url or "").strip()
        if not val or val.startswith(("data:", "javascript:", "mailto:", "#")):
            return
        full = urljoin(self.base_url, val)
        if urlparse(full).scheme in {"http", "https"}:
            self.items.append((prio, kind, full, label.strip()))

    def handle_starttag(self, tag: str, attrs):
        attr = dict((k.lower(), v) for k, v in attrs if k)
        t = tag.lower()
        if t == "meta":
            prop = (attr.get("property") or attr.get("name") or "").lower()
            if prop in {"og:video", "og:video:url", "og:video:secure_url", "twitter:player:stream"}:
                self._add(1, "VIDEO", attr.get("content"), prop)
            elif prop in {"og:audio", "og:audio:url"}:
                self._add(2, "AUDIO", attr.get("content"), prop)
        elif t in {"video", "audio", "source"}:
            self._add(1, "AUDIO" if t == "audio" else "VIDEO", attr.get("src") or attr.get("data-src"), attr.get("label") or attr.get("res") or "")
        elif t == "a" and attr.get("href"):
            self._in_a = True
            self._href = attr["href"]
            self._text = []

    def handle_data(self, data: str):
        if self._in_a and data:
            self._text.append(data)

    def handle_endtag(self, tag: str):
        if tag.lower() == "a" and self._in_a:
            href, label = self._href, " ".join(self._text).strip()
            self._in_a = False
            self._href = None
            self._text = []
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
    parser = _HTMLMediaParser(base_url)
    try:
        parser.feed(html_text)
    except Exception:
        pass
    raw_items = list(parser.items)
    unescaped = html_text.replace("\\/", "/")
    for m_url in re.finditer(
        r"https?://[^\s\"'<>\\]+\.(?:m3u8|mpd|mp4|webm|mkv|mp3|m4a|pdf|zip)(?:\?[^\s\"'<>\\]*)?",
        unescaped,
        re.I,
    ):
        u = m_url.group(0).rstrip(".,;)]}")
        ext = _url_ext(u)
        k = "VIDEO" if ext in (_VIDEO_EXTS | _STREAM_EXTS) else ("AUDIO" if ext in _AUDIO_EXTS else ("PDF" if ext == ".pdf" else "FILE"))
        raw_items.append((2, k, u, ""))
    raw_items.sort(key=lambda x: x[0])
    seen = set()
    out = []
    for _prio, kind, u, label in raw_items:
        if u in seen or u == base_url:
            continue
        seen.add(u)
        fname = unquote(os.path.basename(urlparse(u).path)) or label or u[:42]
        out.append({"kind": kind, "url": u, "filename": fname})
    return out


# ---------------------------------------------------------------------------
# Native TeraBox Engine (all mirrors + dlink + HLS preview fallback)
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
_TERABOX_DESKTOP_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)


def is_terabox_url(raw: str) -> bool:
    text = (raw or "").strip().strip("\"'<>,;")
    if not text:
        return False
    cand = text if "://" in text else "https://" + text.lstrip("/")
    p = urlparse(cand)
    h = (p.hostname or "").lower()
    if any(h == d or h.endswith("." + d) for d in TERABOX_HOSTS):
        return True
    return "/sharing/link" in (p.path or "") and "surl=" in (p.query or "")


def _tb_extract_surl(url: str) -> tuple:
    p = urlparse(url)
    qs = parse_qs(p.query)
    surl = (qs.get("surl") or [""])[0]
    pwd = (qs.get("pwd") or [""])[0]
    if not surl and "/s/" in (p.path or ""):
        surl = p.path.split("/s/", 1)[1].split("/")[0].split("?")[0]
    surl = surl.strip()
    short_p = ("1" + surl) if (surl and not surl.startswith("1")) else surl
    clean_p = surl[1:] if (surl.startswith("1") and len(surl) > 10) else surl
    return clean_p, short_p, pwd


def _tb_scrape_js_token(html: str) -> str:
    for pat in (
        r'fn%28%22([0-9A-Fa-f]{32,})%22%29',
        r'fn\(["\']([0-9A-Fa-f]{32,})["\']\)',
        r'jsToken["\']?\s*[:=]\s*["\']([0-9A-Fa-f]{32,})["\']',
    ):
        m = re.search(pat, html or "")
        if m:
            return m.group(1)
    return ""


def _tb_err_msg(errno, fallback: str = "") -> str:
    table = {
        -1: "TeraBox share link not found or deleted (errno=-1).",
        -3: "TeraBox share link expired, removed by sharer, or contains 0 files (errno=-3).",
        -6: "TeraBox rejected session verification; refresh your 'ndus' cookie (errno=-6).",
        -9: "TeraBox share is password-protected (add ?pwd=... to the link).",
        105: "TeraBox share link expired or unavailable (errno=105).",
        2: "TeraBox requires a logged-in 'ndus' cookie for full original file downloads (errno=2).",
        400210: "TeraBox requires an 'ndus' cookie to pass verify_v2 (errno=400210).",
        400310: "TeraBox requires an 'ndus' cookie to unlock direct downloads (errno=400310).",
    }
    try:
        c = int(errno)
        if c in table:
            return table[c]
    except Exception:
        pass
    return fallback or "TeraBox returned error {0}.".format(errno)


def _tb_resolve_share(raw_url: str, cookie_str: str = "") -> dict:
    jar = http.cookiejar.CookieJar()
    opener = build_opener(HTTPCookieProcessor(jar))

    def req_open(u: str, data: Optional[bytes] = None, extra: Optional[dict] = None):
        hdrs = {
            "User-Agent": _TERABOX_DESKTOP_UA,
            "Accept": "text/html,application/json,text/plain,*/*",
            "Accept-Language": "en-US,en;q=0.9",
        }
        if cookie_str:
            jar_kv = "; ".join("{0}={1}".format(c.name, c.value) for c in jar if c.name != "ndus")
            hdrs["Cookie"] = (cookie_str + ("; " + jar_kv if jar_kv else ""))
        if extra:
            hdrs.update(extra)
        return opener.open(Request(u, data=data, headers=hdrs, method="POST" if data is not None else "GET"), timeout=20)

    with req_open(raw_url) as r:
        final_u = r.geturl() or raw_url
        html = r.read(3 * 1024 * 1024).decode("utf-8", errors="replace")

    p_fin = urlparse(final_u)
    scheme = p_fin.scheme or "https"
    r_host = p_fin.netloc or urlparse(raw_url).netloc
    surl, short_p, pwd = _tb_extract_surl(final_u)
    if not surl:
        surl, short_p, pwd2 = _tb_extract_surl(raw_url)
        pwd = pwd or pwd2
    if not surl:
        raise TMediaError("Could not extract TeraBox share ID from URL.")

    js_token = _tb_scrape_js_token(html)
    hosts = []
    for h in (r_host, "www.1024tera.com", "www.terabox.app", "www.terabox.com"):
        if h and h not in hosts:
            hosts.append(h)

    info_data = None
    api_host = r_host
    last_err = None
    for chost in hosts:
        root_u = "{0}://{1}".format(scheme, chost)
        if pwd:
            try:
                vq = urlencode({"app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0", "surl": surl, "pwd": pwd})
                with req_open("{0}/share/verify?{1}".format(root_u, vq), data=urlencode({"pwd": pwd}).encode("utf-8"), extra={"Referer": final_u}) as vr:
                    _ = vr.read()
            except Exception:
                pass
        iq = urlencode({
            "app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0",
            "shorturl": short_p or ("1" + surl), "root": "1",
            **({"jsToken": js_token} if js_token else {}),
        })
        try:
            with req_open("{0}/api/shorturlinfo?{1}".format(root_u, iq), extra={"Referer": final_u}) as ir:
                d = json.loads(ir.read().decode("utf-8", errors="replace"))
            errno = d.get("errno")
            if errno == 0 and (d.get("list") or []):
                info_data = d
                api_host = chost
                break
            if errno in (-3, -1, 105, -9):
                last_err = errno
                if chost == r_host:
                    break
            elif d.get("shareid") and d.get("uk"):
                slq = urlencode({"app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0", "shorturl": surl, "root": "1", "num": "200", **({"jsToken": js_token} if js_token else {})})
                with req_open("{0}/share/list?{1}".format(root_u, slq), extra={"Referer": final_u}) as sr:
                    sd = json.loads(sr.read().decode("utf-8", errors="replace"))
                if sd.get("errno") == 0 and (sd.get("list") or []):
                    d["list"] = sd["list"]
                    info_data = d
                    api_host = chost
                    break
            last_err = errno
        except Exception as exc:
            last_err = str(exc)

    if info_data is None:
        raise TMediaError(_tb_err_msg(last_err))

    shareid = str(info_data.get("shareid") or "")
    uk = str(info_data.get("uk") or "")
    sign = str(info_data.get("sign") or "")
    ts = str(info_data.get("timestamp") or "")
    randsk = unquote(str(info_data.get("randsk") or ""))
    root_u = "{0}://{1}".format(scheme, api_host)
    files = []
    q_items = [(x, 0) for x in (info_data.get("list") or [])]
    while q_items and len(files) < 200:
        entry, lvl = q_items.pop(0)
        is_dir = str(entry.get("isdir") or "0") == "1"
        if is_dir and lvl < 5:
            dp = str(entry.get("path") or "")
            if dp:
                dlq = urlencode({"app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0", "shorturl": surl, "dir": dp, "root": "0", "page": "1", "num": "200", "shareid": shareid, "uk": uk, "sign": sign, "timestamp": ts, **({"jsToken": js_token} if js_token else {})})
                try:
                    with req_open("{0}/share/list?{1}".format(root_u, dlq), extra={"Referer": final_u}) as sr:
                        sd = json.loads(sr.read().decode("utf-8", errors="replace"))
                    for ch in (sd.get("list") or []):
                        q_items.append((ch, lvl + 1))
                except Exception:
                    pass
            continue
        if not is_dir:
            files.append(entry)

    if not files:
        raise TMediaError("TeraBox share contains 0 downloadable files.")

    ck_hdr = "; ".join("{0}={1}".format(c.name, c.value) for c in jar)
    if cookie_str and "ndus=" not in ck_hdr:
        ck_hdr = (cookie_str + ("; " + ck_hdr if ck_hdr else "")).strip("; ")

    return {
        "scheme": scheme, "api_host": api_host, "final_url": final_u, "surl": surl,
        "shareid": shareid, "uk": uk, "sign": sign, "timestamp": ts, "randsk": randsk,
        "js_token": js_token, "cookie_hdr": ck_hdr, "req_open": req_open, "files": files,
    }


def _tb_mint_dlink(share: dict, fentry: dict) -> tuple:
    dl = str(fentry.get("dlink") or "").strip()
    if dl:
        return dl, 0
    root_u = "{0}://{1}".format(share["scheme"], share["api_host"])
    fs_id = str(fentry.get("fs_id") or "")
    q = urlencode({
        "app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0",
        "jsToken": share.get("js_token") or "", "shareid": share["shareid"], "uk": share["uk"],
        "primaryid": share["shareid"], "sign": share["sign"], "timestamp": share["timestamp"],
        "fid_list": "[{0}]".format(fs_id), "extra": json.dumps({"sekey": share.get("randsk") or ""}),
    })
    try:
        with share["req_open"]("{0}/share/download?{1}".format(root_u, q), extra={"Referer": share["final_url"], "X-Requested-With": "XMLHttpRequest"}) as r:
            dres = json.loads(r.read().decode("utf-8", errors="replace"))
    except Exception as exc:
        return "", str(exc)
    lst = dres.get("list") or []
    if lst and isinstance(lst[0], dict) and lst[0].get("dlink"):
        return str(lst[0]["dlink"]), 0
    if dres.get("dlink"):
        return str(dres["dlink"]), 0
    return "", dres.get("errno")


def _tb_probe_streaming(share: dict, fentry: dict) -> list:
    fn = str(fentry.get("server_filename") or "")
    if str(fentry.get("category") or "") != "1" and _url_ext(fn) not in _VIDEO_EXTS:
        return []
    root_u = "{0}://{1}".format(share["scheme"], share["api_host"])
    fs_id = str(fentry.get("fs_id") or "")
    out = []
    for stype, h in (("M3U8_AUTO_1080", 1080), ("M3U8_AUTO_720", 720), ("M3U8_AUTO_480", 480), ("M3U8_AUTO_360", 360)):
        stq = urlencode({
            "app_id": "250528", "web": "1", "channel": "dubox", "clienttype": "0",
            "jsToken": share.get("js_token") or "", "uk": share["uk"], "shareid": share["shareid"],
            "type": stype, "fid": fs_id, "sign": share["sign"], "timestamp": share["timestamp"],
        })
        try:
            with share["req_open"]("{0}/share/streaming?{1}".format(root_u, stq), extra={"Referer": share["final_url"]}) as sr:
                txt = sr.read(512 * 1024).decode("utf-8", errors="replace")
            if "#EXTM3U" in txt and any(ln.strip().startswith("http") for ln in txt.splitlines()):
                out.append({"label": "{0}p Preview (30s)".format(h), "height": h, "stype": stype, "m3u8": txt})
        except Exception:
            continue
    return out


# ── Native MEGA.nz / MEGA.co.nz Engine (AES-128-CTR + seekable Range resume) ──

MEGA_HOSTS = ("mega.nz", "mega.co.nz")
_MEGA_API_ENDPOINTS = ("https://g.api.mega.co.nz/cs", "https://eu.api.mega.co.nz/cs")
_MEGA_ERR_MESSAGES = {
    -2: "Invalid MEGA link or arguments (-2).",
    -3: "MEGA servers are temporarily congested (-3). Retry.",
    -6: "MEGA request limit reached (-6). Try again shortly.",
    -9: "MEGA file or folder does not exist or has been deleted (-9).",
    -11: "MEGA access denied (-11).",
    -14: "Invalid MEGA decryption key (-14). Copy the full link including '#...'.",
    -16: "MEGA file was removed or blocked (DMCA / Terms, -16).",
    -17: "MEGA free transfer quota exceeded (-17). Resume later or switch IP/VPN.",
    -18: "MEGA resource temporarily unavailable (-18).",
}


def _mega_aes_backend_label() -> str:
    try:
        import Cryptodome.Cipher.AES  # noqa: F401
        return "pycryptodomex (C)"
    except Exception:
        pass
    try:
        import Crypto.Cipher.AES  # noqa: F401
        return "pycryptodome (C)"
    except Exception:
        pass
    try:
        import pyaes  # noqa: F401
        return "pyaes (Python)"
    except Exception:
        return "missing"


def _mega_b64_decode(s: str) -> bytes:
    cleaned = re.sub(r"\s+", "", s or "").replace("-", "+").replace("_", "/")
    rem = len(cleaned) % 4
    if rem:
        cleaned += "=" * (4 - rem)
    return base64.b64decode(cleaned)


def _mega_aes_ecb_decrypt(key: bytes, data: bytes) -> bytes:
    if len(data) % 16:
        data = data + b"\x00" * (16 - (len(data) % 16))
    for mod_name in ("Cryptodome.Cipher.AES", "Crypto.Cipher.AES"):
        try:
            AES = __import__(mod_name, fromlist=["AES"])
            return AES.new(key, AES.MODE_ECB).decrypt(data)
        except ImportError:
            continue
    import pyaes
    ecb = pyaes.AESModeOfOperationECB(key)
    return b"".join(ecb.decrypt(data[i:i + 16]) for i in range(0, len(data), 16))


def _mega_aes_cbc_decrypt(key: bytes, data: bytes, iv: bytes = b"\x00" * 16) -> bytes:
    if len(data) % 16:
        data = data + b"\x00" * (16 - (len(data) % 16))
    for mod_name in ("Cryptodome.Cipher.AES", "Crypto.Cipher.AES"):
        try:
            AES = __import__(mod_name, fromlist=["AES"])
            return AES.new(key, AES.MODE_CBC, iv).decrypt(data)
        except ImportError:
            continue
    import pyaes
    cbc = pyaes.AESModeOfOperationCBC(key, iv=iv)
    return b"".join(cbc.decrypt(data[i:i + 16]) for i in range(0, len(data), 16))


def _mega_make_ctr_decryptor(key: bytes, iv_prefix: bytes, block_offset: int = 0):
    ctr_bytes = iv_prefix + struct.pack(">Q", block_offset)
    init_val = int.from_bytes(ctr_bytes, "big")
    for pkg in ("Cryptodome", "Crypto"):
        try:
            AES = __import__(pkg + ".Cipher.AES", fromlist=["AES"])
            Counter = __import__(pkg + ".Util.Counter", fromlist=["Counter"])
            return AES.new(key, AES.MODE_CTR, counter=Counter.new(128, initial_value=init_val)).decrypt
        except ImportError:
            continue
    import pyaes
    return pyaes.AESModeOfOperationCTR(key, counter=pyaes.Counter(initial_value=init_val)).decrypt


def _mega_unpack_file_key(raw_key: bytes) -> tuple:
    if len(raw_key) == 32:
        a32 = struct.unpack(">8I", raw_key)
        aes_key = struct.pack(">4I", a32[0] ^ a32[4], a32[1] ^ a32[5], a32[2] ^ a32[6], a32[3] ^ a32[7])
        iv_prefix = struct.pack(">2I", a32[4], a32[5])
        return aes_key, iv_prefix
    if len(raw_key) == 16:
        return raw_key, b"\x00" * 8
    raise TMediaError("Unexpected MEGA key length ({0} bytes). Copy the full MEGA link.".format(len(raw_key)))


def _mega_decrypt_attrs(aes_key: bytes, at_b64: str) -> dict:
    plain = _mega_aes_cbc_decrypt(aes_key, _mega_b64_decode(at_b64), b"\x00" * 16)
    if not plain.startswith(b"MEGA"):
        raise TMediaError("Invalid MEGA decryption key — '#key' does not match this file.")
    payload = plain[4:].rstrip(b"\x00").decode("utf-8", errors="replace")
    try:
        d = json.loads(payload)
        return d if isinstance(d, dict) else {}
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
    if frag.startswith("F!"):
        parts = [p for p in frag[2:].split("!") if p]
        if len(parts) >= 3:
            return {"kind": "folder_file", "id": parts[0], "key": parts[1], "node_id": parts[2]}
        if len(parts) >= 2:
            return {"kind": "folder", "id": parts[0], "key": parts[1], "node_id": None}
        raise TMediaError("MEGA folder link is missing its decryption key.")
    if frag.startswith("!"):
        parts = [p for p in frag[1:].split("!") if p]
        if len(parts) >= 2:
            return {"kind": "file", "id": parts[0], "key": parts[1], "node_id": None}
        raise TMediaError("MEGA file link is missing its decryption key.")
    m_file = re.match(r"^/(?:file|embed)/([A-Za-z0-9_-]{4,})(?:/([A-Za-z0-9_-]+))?/?$", path)
    if m_file:
        key_part = frag.split("/", 1)[0].split("!", 1)[0] or (m_file.group(2) or "")
        if not key_part:
            raise TMediaError("MEGA link is missing '#decryption-key'. Copy the complete URL.")
        return {"kind": "file", "id": m_file.group(1), "key": key_part, "node_id": None}
    m_folder = re.match(r"^/folder/([A-Za-z0-9_-]{4,})/?$", path)
    if m_folder:
        m_sub = re.match(r"^([A-Za-z0-9_-]+)/file/([A-Za-z0-9_-]{4,})/?$", frag)
        if m_sub:
            return {"kind": "folder_file", "id": m_folder.group(1), "key": m_sub.group(1), "node_id": m_sub.group(2)}
        key_part = frag.split("/", 1)[0]
        if not key_part:
            raise TMediaError("MEGA folder link is missing '#decryption-key'.")
        return {"kind": "folder", "id": m_folder.group(1), "key": key_part, "node_id": None}
    raise TMediaError("Unrecognized MEGA URL format.")


def _mega_err_msg(code) -> str:
    try:
        ci = int(code)
        if ci in _MEGA_ERR_MESSAGES:
            return _MEGA_ERR_MESSAGES[ci]
    except Exception:
        pass
    return "MEGA API error ({0}).".format(code)


def _mega_api_post(payload: list, folder_id: Optional[str] = None, timeout: int = 20):
    body = json.dumps(payload).encode("utf-8")
    qs = "id=1" + ("&n={0}".format(folder_id) if folder_id else "")
    last_exc = None
    for endpoint in _MEGA_API_ENDPOINTS:
        for attempt in range(3):
            req = Request(
                endpoint + "?" + qs,
                data=body,
                headers={"Content-Type": "application/json", "User-Agent": _WEB_USER_AGENT, "Accept": "application/json", "Connection": "close"},
                method="POST",
            )
            try:
                with build_opener().open(req, timeout=timeout) as resp:
                    parsed = json.loads(resp.read().decode("utf-8", errors="replace"))
            except HTTPError as exc:
                last_exc = exc
                if exc.code == 402:
                    raise TMediaError(_mega_err_msg(-17)) from exc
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
                raise TMediaError(_mega_err_msg(parsed))
            if isinstance(parsed, list) and parsed:
                first = parsed[0]
                if isinstance(first, int):
                    if first == -3 and attempt < 2:
                        time.sleep(1.0 + attempt)
                        continue
                    raise TMediaError(_mega_err_msg(first))
                if isinstance(first, dict) and isinstance(first.get("e"), int):
                    raise TMediaError(_mega_err_msg(first["e"]))
                return first
            raise TMediaError("Unexpected empty response from MEGA API.")
    raise TMediaError("Could not reach MEGA API: {0}".format(humanize_error(last_exc) if last_exc else "timeout"))


def _mega_resolve(raw_url: str) -> dict:
    spec = _mega_parse_url(raw_url)
    raw_key = _mega_b64_decode(spec["key"])
    if spec["kind"] == "file":
        meta = _mega_api_post([{"a": "g", "g": 1, "p": spec["id"], "ssl": 2}])
        aes_key, iv_prefix = _mega_unpack_file_key(raw_key)
        attrs = _mega_decrypt_attrs(aes_key, str(meta.get("at") or ""))
        fname = safe_filename(str(attrs.get("n") or ("mega_" + spec["id"])))
        dl_url = str(meta.get("g") or "")
        if not dl_url:
            raise TMediaError("MEGA returned no download URL for this file.")
        return {
            "kind": "file",
            "files": [{
                "node_id": spec["id"], "folder_id": None, "filename": fname,
                "rel_path": fname, "size": int(meta.get("s") or 0),
                "aes_key": aes_key, "iv_prefix": iv_prefix, "dl_url": dl_url, "source_url": raw_url,
            }],
        }
    if len(raw_key) != 16:
        raise TMediaError("Invalid MEGA folder decryption key length.")
    tree = _mega_api_post([{"a": "f", "c": 1, "r": 1, "ca": 1}], folder_id=spec["id"])
    raw_nodes = tree.get("f") or []
    node_map = {}
    decrypted_meta = {}
    for nd in raw_nodes:
        nid = str(nd.get("h") or "")
        if not nid:
            continue
        node_map[nid] = nd
        plain_key = None
        for part in str(nd.get("k") or "").split("/"):
            if ":" in part:
                try:
                    plain_key = _mega_aes_ecb_decrypt(raw_key, _mega_b64_decode(part.split(":", 1)[1]))
                    break
                except Exception:
                    continue
        if plain_key is None:
            continue
        ntype = int(nd.get("t") or 0)
        try:
            if ntype == 0:
                akey, iv_p = _mega_unpack_file_key(plain_key)
                attrs = _mega_decrypt_attrs(akey, str(nd.get("a") or ""))
                decrypted_meta[nid] = {"type": 0, "aes_key": akey, "iv_prefix": iv_p, "name": str(attrs.get("n") or nid)}
            elif ntype == 1:
                attrs = _mega_decrypt_attrs(plain_key[:16], str(nd.get("a") or ""))
                decrypted_meta[nid] = {"type": 1, "name": str(attrs.get("n") or nid)}
        except TMediaError:
            continue

    def _rel_path(nid: str) -> str:
        segs, cur, seen = [], nid, set()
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
        files_out.append({
            "node_id": nid, "folder_id": spec["id"], "filename": fname,
            "rel_path": _rel_path(nid) or fname, "size": int(nd.get("s") or 0),
            "aes_key": dm["aes_key"], "iv_prefix": dm["iv_prefix"], "dl_url": None,
            "source_url": "https://mega.nz/folder/{0}#{1}/file/{2}".format(spec["id"], spec["key"], nid),
        })
    if not files_out:
        raise TMediaError("No decryptable files found in this MEGA folder.")
    return {"kind": spec["kind"], "files": files_out}


def _mega_stream_resume(dl_url: str, aes_key: bytes, iv_prefix: bytes, out_path: Path, expected_tot: Optional[int], emit, cancelled, persist_fn) -> tuple:
    cur_bytes = out_path.stat().st_size if out_path.is_file() else 0
    if expected_tot and cur_bytes == expected_tot and cur_bytes > 0:
        return cur_bytes, expected_tot
    if expected_tot and cur_bytes > expected_tot:
        cur_bytes = 0
    aligned_start = (cur_bytes // 16) * 16
    opener = build_opener(HTTPCookieProcessor(http.cookiejar.CookieJar()))
    hdrs = {"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}
    if aligned_start > 0:
        hdrs["Range"] = "bytes={0}-".format(aligned_start)
    try:
        resp = opener.open(Request(dl_url, headers=hdrs, method="GET"), timeout=30)
    except HTTPError as he:
        if he.code == 509:
            raise TMediaError("MEGA free transfer quota exceeded (HTTP 509). Partial progress saved — tap Resume later.") from he
        if he.code == 416 and aligned_start > 0:
            cr = he.headers.get("Content-Range") or ""
            if "/" in cr and cr.rsplit("/", 1)[1].strip().isdigit() and int(cr.rsplit("/", 1)[1].strip()) == cur_bytes:
                return cur_bytes, cur_bytes
            aligned_start = 0
            resp = opener.open(Request(dl_url, headers={"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}, method="GET"), timeout=30)
        else:
            raise
    with resp:
        status = getattr(resp, "status", 200)
        cr = resp.headers.get("Content-Range") or ""
        cl = resp.headers.get("Content-Length")
        cl_i = int(cl) if (cl and cl.strip().isdigit()) else None
        if aligned_start > 0 and status == 206:
            rec = aligned_start
            tot = int(cr.rsplit("/", 1)[1].strip()) if ("/" in cr and cr.rsplit("/", 1)[1].strip().isdigit()) else (aligned_start + cl_i if cl_i else (expected_tot or 0))
            flags = os.O_CREAT | os.O_WRONLY
        else:
            aligned_start = 0
            rec = 0
            tot = cl_i or expected_tot or 0
            flags = os.O_CREAT | os.O_WRONLY | os.O_TRUNC
        ctr_dec = _mega_make_ctr_decryptor(aes_key, iv_prefix, aligned_start // 16)
        persist_fn(rec, tot or None, force=True)
        t0 = time.monotonic()
        fd = os.open(str(out_path), flags, 0o600)
        try:
            if aligned_start > 0 and status == 206:
                os.ftruncate(fd, aligned_start)
                os.lseek(fd, aligned_start, os.SEEK_SET)
            while True:
                if cancelled():
                    raise TMediaError("Download cancelled.")
                enc = resp.read(256 * 1024)
                if not enc:
                    break
                plain = ctr_dec(enc)
                os.write(fd, plain)
                rec += len(plain)
                persist_fn(rec, tot or None, force=False)
                emit("Decrypting", rec, tot, rec / max(0.05, time.monotonic() - t0))
            os.fsync(fd)
        finally:
            os.close(fd)
    if not out_path.exists() or rec == 0:
        raise TMediaError("MEGA returned an empty file stream.")
    if tot and rec != tot:
        raise TMediaError("Incomplete MEGA download ({0} / {1} bytes). Tap Resume to continue.".format(rec, tot))
    return rec, tot or rec


class _SilentLogger:
    def debug(self, m): pass
    def info(self, m): pass
    def warning(self, m): pass
    def error(self, m): pass


def summarize_ytdlp_formats(info: dict, probe: Optional[dict] = None):
    formats = list(info.get("formats") or [])
    has_video = False
    has_audio = False
    best_by_height = {}
    best_audio = None

    for fmt in formats:
        vc = fmt.get("vcodec") or "unknown"
        ac = fmt.get("acodec") or "unknown"
        if vc != "none":
            has_video = True
        if ac != "none":
            has_audio = True
            if vc == "none":
                if best_audio is None or (fmt.get("abr") or 0) > (best_audio.get("abr") or 0):
                    best_audio = fmt
        h = fmt.get("height")
        if vc != "none" and isinstance(h, int) and h > 0:
            both = ac != "none"
            score = (1 if both else 0, 1 if fmt.get("ext") == "mp4" else 0, float(fmt.get("fps") or 0), float(fmt.get("tbr") or 0))
            prev = best_by_height.get(h)
            if prev is None or score > prev[0]:
                best_by_height[h] = (score, fmt)

    if not has_video and not has_audio:
        has_video = True
        has_audio = True

    aud_size = int((best_audio.get("filesize") or best_audio.get("filesize_approx") or 0)) if best_audio else 0
    qualities = []
    for h in sorted(best_by_height.keys(), reverse=True):
        _, fmt = best_by_height[h]
        both = (fmt.get("acodec") or "unknown") != "none"
        fs = fmt.get("filesize") or fmt.get("filesize_approx")
        est = (int(fs) + (0 if both else aud_size)) if fs else None
        if est is None and probe and probe.get("content_length") and len(best_by_height) == 1:
            est = probe["content_length"]
        tag = "4K" if h >= 2160 else ("2K" if h >= 1440 else ("FullHD" if h == 1080 else ("HD" if h == 720 else "")))
        fps = fmt.get("fps")
        note = " · ".join([p for p in [tag, "{0}fps".format(int(fps)) if (fps and fps >= 45) else "", "FFmpeg merge" if not both else "MP4 direct"] if p])
        qualities.append({
            "label": "{0}p".format(h),
            "height": h,
            "size_bytes": est,
            "note": note,
            "progressive": both,
            "format_id": str(fmt.get("format_id") or ""),
        })

    if has_video and not qualities:
        raw_sz = info.get("filesize") or info.get("filesize_approx") or (probe.get("content_length") if probe else None)
        qualities.append({"label": "Original MP4", "height": 9999, "size_bytes": int(raw_sz) if raw_sz else None, "note": "exact source", "progressive": True, "format_id": "best"})
        for th in (1080, 720, 480, 360):
            qualities.append({"label": "{0}p (MP4)".format(th), "height": th, "size_bytes": None, "note": "FFmpeg scaled", "progressive": True, "format_id": "scale:{0}".format(th)})
    return has_video, has_audio, qualities


def inspect_url(raw_url: str, mode_hint: str = "auto") -> str:
    try:
        raw = (raw_url or "").strip()
        if not raw:
            return json.dumps({"ok": False, "error": "Please enter or paste a link first."})

        if is_telegram_url(raw) or mode_hint in {"telegram", "telegram_text"}:
            link = parse_link(raw)
            creds = _load_creds_dict()
            if not creds or not _is_valid_session():
                return json.dumps({"ok": False, "error": "Connect your Telegram account in the Telegram tab first (one-time setup or .tar.gz profile import)."})

            async def _inspect_tg():
                client = TelegramClient(str(SESSION_FILE), creds["api_id"], creds["api_hash"])
                await client.connect()
                try:
                    if not await client.is_user_authorized():
                        raise TMediaError("Telegram session expired. Reconnect in the Telegram tab.")
                    ent, msg = await _resolve_message(client, link, text_mode=(mode_hint == "telegram_text"))
                    raw_text, ents = extract_post_text(msg)
                    # Check album text sibling if post has media + caption on sibling
                    if not raw_text.strip() and getattr(msg, "grouped_id", None):
                        _, tmsg = await _resolve_message(client, link, text_mode=True)
                        raw_text, ents = extract_post_text(tmsg)

                    media_info = _inspect_media(msg, link)
                    if mode_hint == "telegram_text":
                        if not raw_text.strip():
                            raise TMediaError("This Telegram post has no text content to save.")
                        fname = suggest_text_filename(raw_text, ents, getattr(msg, "id", link["message_id"]), getattr(msg, "date", None), ".md")
                        return {
                            "ok": True,
                            "kind": "telegram_text",
                            "url": raw,
                            "title": fname,
                            "filename": fname,
                            "preview": format_telegram_text(raw_text, ents)[:320],
                            "size_bytes": len(raw_text.encode("utf-8")),
                        }

                    if media_info is None:
                        if raw_text.strip():
                            fname = suggest_text_filename(raw_text, ents, getattr(msg, "id", link["message_id"]), getattr(msg, "date", None), ".md")
                            return {
                                "ok": True,
                                "kind": "telegram_text",
                                "url": raw,
                                "title": fname,
                                "filename": fname,
                                "preview": format_telegram_text(raw_text, ents)[:320],
                                "size_bytes": len(raw_text.encode("utf-8")),
                            }
                        raise TMediaError(_describe_non_downloadable(msg, link["message_id"]))

                    album_msgs = await _collect_album_messages(client, ent, msg, link)
                    album_items = []
                    for am in album_msgs:
                        ai = _inspect_media(am, link)
                        if ai is not None:
                            album_items.append({
                                "message_id": ai["message_id"],
                                "filename": ai["name"],
                                "size_bytes": ai["size"],
                                "mime_type": ai["mime"],
                            })

                    has_meaningful_text = len(raw_text.strip()) >= 12
                    is_multi_album = len(album_items) > 1

                    # In Auto mode, surface the full interactive Telegram Post Inspector whenever
                    # the post has BOTH media & text caption OR contains an album (>1 files)!
                    if mode_hint == "auto" and (has_meaningful_text or is_multi_album):
                        text_name = suggest_text_filename(raw_text, ents, getattr(msg, "id", link["message_id"]), getattr(msg, "date", None), ".md") if raw_text.strip() else ""
                        stamp = media_info["date"].strftime("%Y-%m-%d %H:%M UTC") if media_info.get("date") else ""
                        return {
                            "ok": True,
                            "kind": "telegram_post",
                            "url": raw,
                            "title": media_info["name"],
                            "filename": media_info["name"],
                            "size_bytes": media_info["size"],
                            "mime_type": media_info["mime"],
                            "site": stamp,
                            "preview": format_telegram_text(raw_text, ents)[:380] if raw_text.strip() else "",
                            "text_filename": text_name,
                            "has_text": bool(raw_text.strip()),
                            "album_items": album_items,
                        }

                    return {
                        "ok": True,
                        "kind": "telegram_media",
                        "url": raw,
                        "title": media_info["name"],
                        "filename": media_info["name"],
                        "size_bytes": media_info["size"],
                        "mime_type": media_info["mime"],
                        "album_items": album_items,
                    }
                finally:
                    await client.disconnect()

            return json.dumps(asyncio.run(_inspect_tg()))

        url = normalize_web_url(raw)
        if is_mega_url(url):
            resolved = _mega_resolve(url)
            mfiles = resolved["files"]
            if len(mfiles) > 1:
                return json.dumps({
                    "ok": True,
                    "kind": "html_gallery",
                    "url": raw,
                    "title": "MEGA Folder ({0} files)".format(len(mfiles)),
                    "html_items": [
                        {
                            "kind": "VIDEO" if _url_ext(mf["filename"]) in _VIDEO_EXTS else "FILE",
                            "url": mf["source_url"],
                            "filename": "{0} ({1:.1f} MB)".format(mf["rel_path"], mf["size"] / (1024 * 1024)) if mf["size"] else mf["rel_path"],
                        }
                        for mf in mfiles[:60]
                    ],
                })
            m0 = mfiles[0]
            if _url_ext(m0["filename"]) in _VIDEO_EXTS:
                return json.dumps({
                    "ok": True,
                    "kind": "video",
                    "url": m0["source_url"],
                    "title": os.path.splitext(m0["filename"])[0],
                    "filename": m0["filename"],
                    "site": "MEGA",
                    "duration": 0,
                    "has_video": True,
                    "has_audio": True,
                    "qualities": [
                        {"label": "Original ({0})".format(os.path.splitext(m0["filename"])[1].lstrip(".").upper() or "MP4"), "height": 1080, "format_id": "mega_orig", "filesize": m0["size"] or None},
                    ],
                })
            return json.dumps({
                "ok": True,
                "kind": "direct_file",
                "url": m0["source_url"],
                "title": m0["filename"],
                "filename": m0["filename"],
                "content_type": "application/octet-stream",
                "size_bytes": m0["size"] or None,
            })

        if is_terabox_url(url):
            ck = get_terabox_cookie()
            share = _tb_resolve_share(url, cookie_str=ck)
            files_out = []
            for fe in share["files"]:
                fn = safe_filename(str(fe.get("server_filename") or "terabox_file"))
                sz = int(fe.get("size") or 0) or None
                is_vid = str(fe.get("category") or "") == "1" or _url_ext(fn) in _VIDEO_EXTS
                dlink, dl_err = _tb_mint_dlink(share, fe)
                streams = _tb_probe_streaming(share, fe) if (not dlink and is_vid) else []
                files_out.append({
                    "fs_id": str(fe.get("fs_id") or ""),
                    "filename": fn,
                    "size_bytes": sz,
                    "is_video": is_vid,
                    "duration": int(fe.get("duration") or 0),
                    "has_dlink": bool(dlink),
                    "has_preview": bool(streams),
                    "preview_label": streams[0]["label"] if streams else "",
                })
            f0 = files_out[0]
            return json.dumps({
                "ok": True,
                "kind": "terabox",
                "url": raw,
                "title": f0["filename"],
                "filename": f0["filename"],
                "site": share["api_host"],
                "duration": f0["duration"],
                "size_bytes": f0["size_bytes"],
                "has_video": f0["is_video"],
                "has_audio": f0["is_video"],
                "needs_cookie": not f0["has_dlink"],
                "has_preview": f0["has_preview"],
                "terabox_files": files_out,
            })

        probe = probe_http_url(url)
        if probe and is_mega_url(probe["final_url"]):
            return inspect_url(probe["final_url"], mode_hint=mode_hint)
        if probe and is_terabox_url(probe["final_url"]):
            return inspect_url(probe["final_url"], mode_hint=mode_hint)
        if _is_direct_file_probe(probe, url):
            return json.dumps({
                "ok": True,
                "kind": "direct_file",
                "url": probe["final_url"],
                "title": _derive_http_filename(probe),
                "filename": _derive_http_filename(probe),
                "content_type": probe["content_type"],
                "size_bytes": probe["content_length"],
            })
        if _is_audio_probe(probe, url) and probe:
            return json.dumps({
                "ok": True,
                "kind": "audio",
                "url": probe["final_url"],
                "title": _derive_http_filename(probe),
                "filename": _derive_http_filename(probe),
                "content_type": probe["content_type"],
                "size_bytes": probe["content_length"],
            })

        target = probe["final_url"] if probe else url
        try:
            import yt_dlp
            with yt_dlp.YoutubeDL({"quiet": True, "no_warnings": True, "noplaylist": True, "logger": _SilentLogger(), "http_headers": {"User-Agent": _WEB_USER_AGENT}, "socket_timeout": 18}) as ydl:
                info = ydl.extract_info(target, download=False)
            if isinstance(info, dict) and info.get("_type") == "playlist":
                entries = [e for e in (info.get("entries") or []) if e]
                if entries:
                    info = entries[0]
            if isinstance(info, dict):
                hv, ha, quals = summarize_ytdlp_formats(info, probe=probe)
                return json.dumps({
                    "ok": True,
                    "kind": "video",
                    "url": info.get("webpage_url") or target,
                    "title": str(info.get("title") or "Video"),
                    "site": str(info.get("extractor_key") or info.get("extractor") or "Web"),
                    "duration": int(info.get("duration") or 0),
                    "has_video": hv,
                    "has_audio": ha,
                    "qualities": quals,
                })
        except Exception:
            pass

        if probe and _is_video_probe(probe, url):
            fake = {"title": os.path.splitext(_derive_http_filename(probe))[0], "formats": []}
            _, _, quals = summarize_ytdlp_formats(fake, probe=probe)
            return json.dumps({
                "ok": True,
                "kind": "video",
                "url": probe["final_url"],
                "title": fake["title"],
                "site": urlparse(probe["final_url"]).hostname or "Direct MP4",
                "duration": 0,
                "has_video": True,
                "has_audio": True,
                "qualities": quals,
                "raw_mp4": True,
            })

        opener = build_opener(HTTPCookieProcessor(http.cookiejar.CookieJar()))
        with opener.open(Request(target, headers={"User-Agent": _WEB_USER_AGENT}), timeout=16) as resp:
            final_u = resp.geturl() or target
            html_txt = resp.read(4 * 1024 * 1024).decode("utf-8", errors="replace")
        cands = extract_html_media_candidates(final_u, html_txt)
        if cands:
            return json.dumps({"ok": True, "kind": "html_gallery", "url": final_u, "items": cands[:30]})
        return json.dumps({"ok": False, "error": "No downloadable file, video or media found on that URL."})
    except Exception as exc:
        return json.dumps({"ok": False, "error": humanize_error(exc)})


def _fmt_bytes(num: Optional[int]) -> str:
    if num is None or num < 0:
        return "unknown size"
    val = float(num)
    for unit in ("B", "KB", "MB", "GB"):
        if val < 1024.0 or unit == "GB":
            return "{0} B".format(int(val)) if unit == "B" else "{0:.1f} {1}".format(val, unit)
        val /= 1024.0
    return "{0:.1f} TB".format(val)


def _http_stream_resume(
    final_url: str,
    dest_path: Path,
    known_total: Optional[int],
    emit_cb,
    cancel_cb,
    flush_cb,
    extra_headers: Optional[dict] = None,
) -> tuple:
    """Download HTTP(S) URL with Range byte-resume and periodic progress persistence."""
    resume_from = dest_path.stat().st_size if dest_path.is_file() else 0
    if known_total and known_total > 0 and resume_from == known_total:
        emit_cb("Resumed", resume_from, known_total, 0.0)
        return resume_from, known_total

    opener = build_opener(HTTPCookieProcessor(http.cookiejar.CookieJar()))
    headers = {"User-Agent": _WEB_USER_AGENT, "Accept": "*/*", "Connection": "close"}
    if extra_headers:
        for hk, hv in extra_headers.items():
            if hv:
                headers[hk] = hv
    if resume_from > 0:
        headers["Range"] = "bytes={0}-".format(resume_from)
    req = Request(final_url, headers=headers, method="GET")
    try:
        resp = opener.open(req, timeout=30)
    except HTTPError as http_exc:
        if http_exc.code == 416 and resume_from > 0:
            cr = http_exc.headers.get("Content-Range") or ""
            if "/" in cr and cr.rsplit("/", 1)[1].strip().isdigit() and int(cr.rsplit("/", 1)[1].strip()) == resume_from:
                return resume_from, resume_from
            resume_from = 0
            r_hdrs = {"User-Agent": _WEB_USER_AGENT}
            if extra_headers:
                for hk, hv in extra_headers.items():
                    if hv:
                        r_hdrs[hk] = hv
            resp = opener.open(Request(final_url, headers=r_hdrs, method="GET"), timeout=30)
        else:
            raise

    t0 = time.monotonic()
    with resp:
        status = getattr(resp, "status", 200)
        cr = resp.headers.get("Content-Range") or ""
        cl = resp.headers.get("Content-Length")
        cl_int = int(cl) if (cl and cl.strip().isdigit()) else None
        if resume_from > 0 and status == 206:
            received = resume_from
            if "/" in cr and cr.rsplit("/", 1)[1].strip().isdigit():
                tot = int(cr.rsplit("/", 1)[1].strip())
            elif cl_int is not None:
                tot = resume_from + cl_int
            else:
                tot = int(known_total or 0)
            mode = "ab"
        else:
            received = 0
            tot = cl_int if cl_int is not None else int(known_total or 0)
            mode = "wb"

        flush_cb(received, tot or None, force=True)
        with open(dest_path, mode) as fh:
            while True:
                if cancel_cb():
                    raise TMediaError("Download cancelled.")
                chunk = resp.read(65536)
                if not chunk:
                    break
                fh.write(chunk)
                received += len(chunk)
                emit_cb("Downloading", received, tot, (received - (resume_from if status == 206 else 0)) / max(0.05, time.monotonic() - t0))
                flush_cb(received, tot or None, force=False)
            fh.flush()
            os.fsync(fh.fileno())
    if received == 0:
        raise TMediaError("Server returned an empty file.")
    if tot and tot > 0 and received != tot:
        raise TMediaError(
            "Incomplete download ({0} of {1}). Saved in Incomplete Downloads for resume.".format(
                _fmt_bytes(received), _fmt_bytes(tot)
            )
        )
    return received, tot


def execute_download(
    raw_url: str,
    kind: str,
    media_mode: str = "mp4",
    quality_height: int = 0,
    format_id: str = "",
    text_format: str = "md",
    progress_cb=None,
    cancel_flag=None,
    workers: int = 4,
    album_msg_id: int = 0,
    title_hint: str = "",
) -> str:
    """
    Download into persistent STAGING_DIR/<job_id> with byte/chunk resume across
    errors, cancellations or power loss, and return JSON describing the file(s).
    """
    ensure_dirs()
    job_id = _incomplete_job_id(kind, raw_url, media_mode, quality_height, format_id, album_msg_id)
    job_dir = STAGING_DIR / job_id
    job_dir.mkdir(parents=True, exist_ok=True)
    prev_rec = _get_incomplete_entry(job_id)

    def emit(phase: str, done: int, total: int, speed: float):
        if progress_cb is not None:
            try:
                progress_cb.onProgress(phase, int(done), int(total or 0), float(speed or 0.0))
            except Exception:
                pass

    def cancelled() -> bool:
        try:
            return bool(cancel_flag is not None and cancel_flag.get())
        except Exception:
            return False

    state_track = {
        "title": title_hint or (prev_rec or {}).get("title") or raw_url,
        "downloaded": int((prev_rec or {}).get("downloaded_bytes") or 0),
        "total": (prev_rec or {}).get("total_bytes"),
        "sparse": bool((prev_rec or {}).get("sparse")),
        "chunks": _decode_chunk_ranges((prev_rec or {}).get("completed_chunks")) if (prev_rec or {}).get("sparse") else set(),
        "last_flush": 0.0,
    }

    def persist_state(
        done_b: Optional[int] = None,
        tot_b: Optional[int] = None,
        reason: str = "Interrupted / stopped mid-download",
        title_override: Optional[str] = None,
        force: bool = False,
        chunk_set: Optional[set] = None,
        sparse_flag: Optional[bool] = None,
    ) -> None:
        now_m = time.monotonic()
        if not force and (now_m - state_track["last_flush"] < 1.0):
            return
        state_track["last_flush"] = now_m
        if title_override:
            state_track["title"] = title_override
        if done_b is not None:
            state_track["downloaded"] = int(done_b)
        if tot_b is not None and int(tot_b) > 0:
            state_track["total"] = int(tot_b)
        if sparse_flag is not None:
            state_track["sparse"] = bool(sparse_flag)
        if chunk_set is not None:
            state_track["chunks"] = set(chunk_set)
            state_track["sparse"] = True

        rec = {
            "id": job_id,
            "source_url": raw_url,
            "kind": kind,
            "media_mode": media_mode,
            "quality_height": int(quality_height),
            "format_id": format_id,
            "text_format": text_format,
            "album_msg_id": int(album_msg_id),
            "title": str(state_track["title"]),
            "job_dir": str(job_dir),
            "sparse": state_track["sparse"],
            "completed_chunks": _encode_chunk_ranges(state_track["chunks"]),
            "downloaded_bytes": state_track["downloaded"],
            "total_bytes": state_track["total"],
            "started_at": (prev_rec or {}).get("started_at") or _now_local_str(),
            "updated_at": _now_local_str(),
            "reason": reason,
        }
        _upsert_incomplete(rec)

    persist_state(force=True)

    try:
        if kind in {"telegram_media", "telegram_text"}:
            link = parse_link(raw_url)
            if album_msg_id and album_msg_id > 0:
                link = dict(link)
                link["message_id"] = int(album_msg_id)
                link["comment_id"] = None
            creds = _load_creds_dict()
            if not creds or not _is_valid_session():
                raise TMediaError("Telegram account not connected.")

            async def _tg_dl():
                client = TelegramClient(str(SESSION_FILE), creds["api_id"], creds["api_hash"])
                await client.connect()
                try:
                    ent, msg = await _resolve_message(client, link, text_mode=(kind == "telegram_text"))
                    if kind == "telegram_text":
                        raw_txt, ents = extract_post_text(msg)
                        if not raw_txt.strip():
                            raise TMediaError("No text found in this Telegram post.")
                        if text_format == "plain":
                            body = raw_txt
                            ext = ".txt"
                        else:
                            body = format_telegram_text(raw_txt, ents)
                            ext = ".txt" if text_format == "txt" else ".md"
                        if not body.endswith("\n"):
                            body += "\n"
                        fname = suggest_text_filename(raw_txt, ents, getattr(msg, "id", link["message_id"]), getattr(msg, "date", None), ext=ext)
                        out_p = job_dir / fname
                        out_p.write_text(body, encoding="utf-8")
                        _apply_metadata(out_p, getattr(msg, "date", None))
                        sz = out_p.stat().st_size
                        emit("Done", sz, sz, 0.0)
                        persist_state(done_b=sz, tot_b=sz, title_override=fname, reason="Ready to save", force=True)
                        return {"ok": True, "job_id": job_id, "file_path": str(out_p), "filename": fname, "mime_type": "text/markdown" if fname.endswith(".md") else "text/plain", "ffmpeg_action": "none"}

                    info = _inspect_media(msg, link)
                    if info is None:
                        raise TMediaError(_describe_non_downloadable(msg, link["message_id"]))
                    out_p = job_dir / info["name"]
                    tot_sz = info.get("size")
                    persist_state(tot_b=tot_sz, title_override=info["name"], force=True)

                    used_parallel = False
                    if workers > 1 and info.get("document") is not None and (tot_sz or 0) > CHUNK_SIZE:
                        def on_chunk_prog(done_b, c_set):
                            persist_state(done_b=done_b, tot_b=tot_sz, chunk_set=c_set, sparse_flag=True)

                        used_parallel = await _parallel_download(
                            client,
                            info["document"],
                            out_p,
                            int(tot_sz),
                            workers,
                            emit,
                            cancelled,
                            completed_chunks=state_track["chunks"] if state_track["chunks"] else None,
                            on_chunk_cb=on_chunk_prog,
                        )

                    if not used_parallel:
                        seq_p = (job_dir / ("seq_" + info["name"])) if (state_track["chunks"] and out_p.exists()) else out_p
                        seq_existing = seq_p.stat().st_size if seq_p.is_file() else 0
                        if (
                            not (prev_rec and prev_rec.get("sparse"))
                            and isinstance(info.get("document"), types.Document)
                            and tot_sz
                            and 0 < seq_existing < int(tot_sz)
                            and info.get("target") is None
                        ):
                            doc = info["document"]
                            loc = types.InputDocumentFileLocation(
                                id=doc.id, access_hash=doc.access_hash, file_reference=doc.file_reference, thumb_size=""
                            )
                            rec_b = seq_existing
                            t0 = time.monotonic()
                            emit("Resuming", rec_b, int(tot_sz), 0.0)
                            stream = client.iter_download(loc, offset=seq_existing, request_size=CHUNK_SIZE, file_size=int(tot_sz), dc_id=getattr(doc, "dc_id", None))
                            with open(seq_p, "ab") as fh:
                                async for piece in stream:
                                    if cancelled():
                                        raise TMediaError("Download cancelled.")
                                    data = bytes(piece)
                                    if rec_b + len(data) > int(tot_sz):
                                        data = data[: int(tot_sz) - rec_b]
                                    if not data:
                                        break
                                    fh.write(data)
                                    rec_b += len(data)
                                    emit("Downloading", rec_b, int(tot_sz), (rec_b - seq_existing) / max(0.05, time.monotonic() - t0))
                                    persist_state(done_b=rec_b, tot_b=int(tot_sz), sparse_flag=False)
                                fh.flush()
                                os.fsync(fh.fileno())
                            await stream.close()
                            out_p = seq_p
                        else:
                            t0 = time.monotonic()

                            def cb(rec, tot):
                                if cancelled():
                                    raise TMediaError("Download cancelled.")
                                dt = max(0.05, time.monotonic() - t0)
                                emit("Downloading", rec, tot, rec / dt)
                                persist_state(done_b=rec, tot_b=tot, sparse_flag=False)

                            target = info.get("target") if info.get("target") is not None else msg
                            await client.download_media(target, file=str(seq_p), progress_callback=cb)
                            out_p = seq_p

                    if not out_p.exists() or out_p.stat().st_size == 0:
                        raise TMediaError("Downloaded file is empty.")
                    _apply_metadata(out_p, info.get("date"))
                    sz_done = out_p.stat().st_size
                    persist_state(done_b=sz_done, tot_b=sz_done, reason="Ready to save", force=True, sparse_flag=False)
                    return {"ok": True, "job_id": job_id, "file_path": str(out_p), "filename": info["name"], "mime_type": info["mime"], "ffmpeg_action": "none"}
                finally:
                    await client.disconnect()

            return json.dumps(asyncio.run(_tg_dl()))

        url = normalize_web_url(raw_url)
        if kind == "mega" or is_mega_url(url):
            resolved = _mega_resolve(url)
            m0 = resolved["files"][0]
            dl_url = m0.get("dl_url")
            if not dl_url and m0.get("folder_id"):
                dl_url = str(_mega_api_post([{"a": "g", "g": 1, "n": m0["node_id"], "ssl": 2}], folder_id=m0["folder_id"]).get("g") or "")
            if not dl_url:
                raise TMediaError("MEGA returned no download URL for this file.")
            fname = m0["filename"]
            out_p = job_dir / fname
            tot_hint = m0["size"] or None
            persist_state(tot_b=tot_hint, title_override=fname, force=True, sparse_flag=False)
            rec_b, tot_b = _mega_stream_resume(
                dl_url,
                m0["aes_key"],
                m0["iv_prefix"],
                out_p,
                tot_hint,
                emit,
                cancelled,
                lambda d, t, force=False: persist_state(done_b=d, tot_b=t, force=force, sparse_flag=False),
            )
            is_vid = _url_ext(fname) in _VIDEO_EXTS
            want_mp3 = (media_mode == "mp3" and is_vid and not fname.lower().endswith(".mp3"))
            target_name = (os.path.splitext(fname)[0] + ".mp3") if want_mp3 else fname
            persist_state(done_b=rec_b, tot_b=tot_b or rec_b, reason="Ready to save", force=True)
            return json.dumps({
                "ok": True,
                "job_id": job_id,
                "file_path": str(out_p),
                "filename": target_name,
                "mime_type": "audio/mpeg" if want_mp3 else ("video/mp4" if is_vid else "application/octet-stream"),
                "ffmpeg_action": "to_mp3" if want_mp3 else "none",
            })

        if kind == "terabox" or is_terabox_url(url):
            ck = get_terabox_cookie()
            share = _tb_resolve_share(url, cookie_str=ck)
            want_fs = format_id.replace("preview:", "").strip() if format_id else ""
            fentry = next((f for f in share["files"] if str(f.get("fs_id")) == want_fs), share["files"][0])
            fname = safe_filename(str(fentry.get("server_filename") or "terabox_file"))
            sz_tot = int(fentry.get("size") or 0) or None
            is_vid = str(fentry.get("category") or "") == "1" or _url_ext(fname) in _VIDEO_EXTS
            persist_state(tot_b=sz_tot, title_override=fname, force=True, sparse_flag=False)

            is_preview_req = format_id.startswith("preview")
            dlink, dl_err = ("", None) if is_preview_req else _tb_mint_dlink(share, fentry)
            if dlink:
                cdn_hdrs = {
                    "User-Agent": _TERABOX_DESKTOP_UA,
                    "Referer": share["final_url"],
                    "Cookie": share.get("cookie_hdr") or ck or "",
                }
                cdn_probe = probe_http_url(dlink, extra_headers=cdn_hdrs)
                dl_url = cdn_probe["final_url"] if cdn_probe else dlink
                tot_hint = (cdn_probe["content_length"] if (cdn_probe and cdn_probe.get("content_length")) else sz_tot)
                out_p = job_dir / fname
                rec_b, tot_b = _http_stream_resume(
                    dl_url, out_p, tot_hint, emit, cancelled,
                    lambda d, t, force=False: persist_state(done_b=d, tot_b=t, force=force, sparse_flag=False),
                    extra_headers=cdn_hdrs,
                )
                want_mp3 = (media_mode == "mp3" and is_vid and not fname.lower().endswith(".mp3"))
                target_name = (os.path.splitext(fname)[0] + ".mp3") if want_mp3 else fname
                persist_state(done_b=rec_b, tot_b=tot_b or rec_b, reason="Ready to save", force=True)
                return json.dumps({
                    "ok": True,
                    "job_id": job_id,
                    "file_path": str(out_p),
                    "filename": target_name,
                    "mime_type": "audio/mpeg" if want_mp3 else ("video/mp4" if is_vid else "application/octet-stream"),
                    "ffmpeg_action": "to_mp3" if want_mp3 else "none",
                })

            if is_preview_req and is_vid:
                streams = _tb_probe_streaming(share, fentry)
                if not streams:
                    raise TMediaError("No TeraBox video preview stream available for this file.")
                seg_urls = [ln.strip() for ln in streams[0]["m3u8"].splitlines() if ln.strip().startswith(("http://", "https://"))]
                if not seg_urls:
                    raise TMediaError("TeraBox preview playlist contained 0 segments.")
                stem = os.path.splitext(fname)[0]
                ts_path = job_dir / (stem + "_preview.ts")
                rec_b = 0
                t0 = time.monotonic()
                for su in seg_urls:
                    with share["req_open"](su, extra={"Referer": share["final_url"]}) as sr:
                        with open(ts_path, "ab") as fh:
                            while True:
                                if cancelled():
                                    raise TMediaError("Download cancelled.")
                                ch = sr.read(65536)
                                if not ch:
                                    break
                                fh.write(ch)
                                rec_b += len(ch)
                                emit("Preview stream", rec_b, 0, rec_b / max(0.05, time.monotonic() - t0))
                want_mp3 = (media_mode == "mp3")
                target_name = safe_filename(stem + " (preview)" + (".mp3" if want_mp3 else ".mp4"))
                persist_state(done_b=rec_b, tot_b=rec_b, reason="Ready to save", force=True)
                return json.dumps({
                    "ok": True,
                    "job_id": job_id,
                    "file_path": str(ts_path),
                    "filename": target_name,
                    "mime_type": "audio/mpeg" if want_mp3 else "video/mp4",
                    "ffmpeg_action": "to_mp3" if want_mp3 else "remux_mp4",
                })

            raise TMediaError(_tb_err_msg(dl_err))

        probe = probe_http_url(url)
        if kind in {"direct_file", "audio"} or (probe and (_is_direct_file_probe(probe, url) or _is_audio_probe(probe, url))):
            p = probe or {"final_url": url, "content_type": "application/octet-stream", "content_length": None, "disposition_name": None}
            fname = _derive_http_filename(p)
            out_p = job_dir / fname
            persist_state(tot_b=p.get("content_length"), title_override=fname, force=True, sparse_flag=False)
            rec_b, tot_b = _http_stream_resume(
                p["final_url"],
                out_p,
                p.get("content_length"),
                emit,
                cancelled,
                lambda d, t, force=False: persist_state(done_b=d, tot_b=t, force=force, sparse_flag=False),
            )
            want_mp3 = (media_mode == "mp3" and not fname.lower().endswith(".mp3"))
            target_name = (os.path.splitext(fname)[0] + ".mp3") if want_mp3 else fname
            persist_state(done_b=rec_b, tot_b=tot_b or rec_b, reason="Ready to save", force=True)
            return json.dumps({
                "ok": True,
                "job_id": job_id,
                "file_path": str(out_p),
                "filename": target_name,
                "mime_type": "audio/mpeg" if want_mp3 else (p.get("content_type") or "application/octet-stream"),
                "ffmpeg_action": "to_mp3" if want_mp3 else "none",
            })

        if probe and _is_video_probe(probe, url) and _url_ext(probe["final_url"], probe.get("disposition_name")) in _VIDEO_EXTS and (format_id in {"", "best"} or format_id.startswith("scale:")):
            fname = _derive_http_filename(probe, forced_ext=".mp3" if media_mode == "mp3" else ".mp4")
            raw_p = job_dir / ("raw_" + fname)
            persist_state(tot_b=probe.get("content_length"), title_override=fname, force=True, sparse_flag=False)
            rec_b, tot_b = _http_stream_resume(
                probe["final_url"],
                raw_p,
                probe.get("content_length"),
                emit,
                cancelled,
                lambda d, t, force=False: persist_state(done_b=d, tot_b=t, force=force, sparse_flag=False),
            )
            persist_state(done_b=rec_b, tot_b=tot_b or rec_b, reason="Ready to save", force=True)
            if media_mode == "mp3":
                return json.dumps({"ok": True, "job_id": job_id, "file_path": str(raw_p), "filename": fname, "mime_type": "audio/mpeg", "ffmpeg_action": "to_mp3"})
            if format_id.startswith("scale:"):
                return json.dumps({"ok": True, "job_id": job_id, "file_path": str(raw_p), "filename": fname, "mime_type": "video/mp4", "ffmpeg_action": "scale_mp4", "scale_height": int(format_id.split(":")[1])})
            return json.dumps({"ok": True, "job_id": job_id, "file_path": str(raw_p), "filename": fname, "mime_type": "video/mp4", "ffmpeg_action": "none"})

        import yt_dlp
        with yt_dlp.YoutubeDL({"quiet": True, "no_warnings": True, "noplaylist": True, "logger": _SilentLogger(), "http_headers": {"User-Agent": _WEB_USER_AGENT}}) as ydl:
            info = ydl.extract_info(url, download=False)
        if isinstance(info, dict) and info.get("_type") == "playlist":
            entries = [e for e in (info.get("entries") or []) if e]
            if entries:
                info = entries[0]
        title = safe_filename(str(info.get("title") or info.get("id") or "video"))
        stem = os.path.splitext(title)[0]
        persist_state(title_override=title, force=True, sparse_flag=False)

        def hook_factory(phase_lbl: str):
            t0 = time.monotonic()
            def _h(d):
                if cancelled():
                    raise TMediaError("Download cancelled.")
                if d.get("status") == "downloading":
                    dl = int(d.get("downloaded_bytes") or 0)
                    tot = int(d.get("total_bytes") or d.get("total_bytes_estimate") or 0)
                    emit(phase_lbl, dl, tot, dl / max(0.05, time.monotonic() - t0))
                    persist_state(done_b=max(dl, _dir_bytes(str(job_dir))), tot_b=tot or None, sparse_flag=False)
            return _h

        if media_mode == "mp3":
            out_tmpl = str(job_dir / "audio_src.%(ext)s")
            with yt_dlp.YoutubeDL({
                "quiet": True, "no_warnings": True, "noplaylist": True,
                "continuedl": True,
                "logger": _SilentLogger(),
                "format": "bestaudio/best",
                "outtmpl": out_tmpl,
                "progress_hooks": [hook_factory("Fetching audio")],
                "http_headers": {"User-Agent": _WEB_USER_AGENT},
            }) as ydl:
                ydl.download([info.get("webpage_url") or url])
            produced = max((p for p in job_dir.iterdir() if p.is_file() and not p.name.endswith((".part", ".ytdl"))), key=lambda p: p.stat().st_size)
            sz_done = produced.stat().st_size
            persist_state(done_b=sz_done, tot_b=sz_done, reason="Converting to MP3", force=True)
            return json.dumps({
                "ok": True,
                "job_id": job_id,
                "file_path": str(produced),
                "filename": safe_filename(stem + ".mp3"),
                "mime_type": "audio/mpeg",
                "ffmpeg_action": "to_mp3",
            })

        _, _, quals = summarize_ytdlp_formats(info, probe=probe)
        chosen = None
        if quality_height > 0:
            exact = [q for q in quals if q["height"] == quality_height]
            chosen = exact[0] if exact else (next((q for q in quals if q["height"] <= quality_height), quals[-1]) if quals else None)
        elif quals:
            chosen = quals[0]

        if chosen and chosen.get("size_bytes"):
            persist_state(tot_b=chosen.get("size_bytes"), force=True)

        entry_url = info.get("webpage_url") or url
        if chosen and chosen["progressive"]:
            is_scale = chosen["format_id"].startswith("scale:")
            fmt_spec = (
                "best[vcodec!=none][acodec!=none]/best"
                if is_scale
                else ("{0}/best[vcodec!=none][acodec!=none]/best".format(chosen["format_id"]) if chosen["format_id"] else "best[vcodec!=none][acodec!=none]/best")
            )
            with yt_dlp.YoutubeDL({
                "quiet": True, "no_warnings": True, "noplaylist": True,
                "continuedl": True,
                "logger": _SilentLogger(),
                "format": fmt_spec,
                "outtmpl": str(job_dir / "video_prog.%(ext)s"),
                "progress_hooks": [hook_factory("Downloading MP4")],
                "http_headers": {"User-Agent": _WEB_USER_AGENT},
            }) as ydl:
                ydl.download([entry_url])
            produced = max((p for p in job_dir.iterdir() if p.is_file() and not p.name.endswith((".part", ".ytdl"))), key=lambda p: p.stat().st_size)
            sz_done = produced.stat().st_size
            persist_state(done_b=sz_done, tot_b=sz_done, reason="Ready to save", force=True)
            if is_scale:
                return json.dumps({
                    "ok": True,
                    "job_id": job_id,
                    "file_path": str(produced),
                    "filename": safe_filename(stem + ".mp4"),
                    "mime_type": "video/mp4",
                    "ffmpeg_action": "scale_mp4",
                    "scale_height": int(chosen["format_id"].split(":")[1]),
                })
            return json.dumps({
                "ok": True,
                "job_id": job_id,
                "file_path": str(produced),
                "filename": safe_filename(stem + (produced.suffix or ".mp4")),
                "mime_type": "video/mp4",
                "ffmpeg_action": "none",
            })

        h_target = chosen["height"] if chosen else 1080
        v_fmt = "{0}/bestvideo[height={1}]/bestvideo[height<={1}]/bestvideo".format(chosen["format_id"], h_target) if (chosen and chosen["format_id"]) else "bestvideo"
        with yt_dlp.YoutubeDL({
            "quiet": True, "no_warnings": True, "noplaylist": True,
            "continuedl": True,
            "logger": _SilentLogger(),
            "format": v_fmt,
            "outtmpl": str(job_dir / "vpart.%(ext)s"),
            "progress_hooks": [hook_factory("Video stream")],
            "http_headers": {"User-Agent": _WEB_USER_AGENT},
        }) as ydl:
            ydl.download([entry_url])
        v_file = next((p for p in job_dir.iterdir() if p.name.startswith("vpart.") and not p.name.endswith((".part", ".ytdl"))), None)

        with yt_dlp.YoutubeDL({
            "quiet": True, "no_warnings": True, "noplaylist": True,
            "continuedl": True,
            "logger": _SilentLogger(),
            "format": "bestaudio[ext=m4a]/bestaudio",
            "outtmpl": str(job_dir / "apart.%(ext)s"),
            "progress_hooks": [hook_factory("Audio stream")],
            "http_headers": {"User-Agent": _WEB_USER_AGENT},
        }) as ydl:
            ydl.download([entry_url])
        a_file = next((p for p in job_dir.iterdir() if p.name.startswith("apart.") and not p.name.endswith((".part", ".ytdl"))), None)

        if v_file and a_file:
            tot_mux = v_file.stat().st_size + a_file.stat().st_size
            persist_state(done_b=tot_mux, tot_b=tot_mux, reason="Muxing MP4", force=True)
            return json.dumps({
                "ok": True,
                "job_id": job_id,
                "file_path": str(v_file),
                "audio_path": str(a_file),
                "filename": safe_filename(stem + ".mp4"),
                "mime_type": "video/mp4",
                "ffmpeg_action": "mux_mp4",
            })
        produced = max((p for p in job_dir.iterdir() if p.is_file() and not p.name.endswith((".part", ".ytdl"))), key=lambda p: p.stat().st_size)
        sz_done = produced.stat().st_size
        persist_state(done_b=sz_done, tot_b=sz_done, reason="Ready to save", force=True)
        return json.dumps({"ok": True, "job_id": job_id, "file_path": str(produced), "filename": safe_filename(stem + ".mp4"), "mime_type": "video/mp4", "ffmpeg_action": "none"})
    except BaseException as exc:
        err_msg = humanize_error(exc)
        if not state_track["sparse"]:
            disk_now = _dir_bytes(str(job_dir))
            if disk_now > state_track["downloaded"]:
                state_track["downloaded"] = disk_now
        persist_state(done_b=state_track["downloaded"], reason=err_msg, force=True)
        return json.dumps({"ok": False, "job_id": job_id, "error": err_msg})


def doctor_info() -> str:
    import sys as _sys
    import telethon
    try:
        import yt_dlp
        yt_ver = getattr(getattr(yt_dlp, "version", None), "__version__", "installed")
    except Exception:
        yt_ver = "missing"
    return json.dumps({
        "app_version": __version__,
        "python": "{0}.{1}.{2}".format(*_sys.version_info[:3]),
        "telethon": getattr(telethon, "__version__", "installed"),
        "yt_dlp": yt_ver,
        "config_dir": str(CONFIG_DIR),
        "session_valid": _is_valid_session(),
        "terabox_cookie_set": bool(get_terabox_cookie()),
        "mega_crypto": _mega_aes_backend_label(),
    })
