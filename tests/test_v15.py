#!/usr/bin/env python3
"""
Offline test suite for tmedia v1.5.0:
  - single-account deep Telegram link & media detection (v1.3)
  - text-only Markdown (.md) + CommonMark *italic* + context naming (v1.4.1)
  - zero-login credential/session recovery & profile portability (v1.1)
  - universal web / video / MP3 / PDF / HTML media downloader (v1.5.0)
No Telegram account or external network access is required.
Run with:  python3 tests/test_v15.py
"""
from __future__ import annotations

import asyncio
import http.server
import importlib.util
import io
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import threading
import urllib.parse
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src" / "tmedia.py"
WORK = Path(tempfile.mkdtemp(prefix="tmedia-v15-"))
CONFIG = WORK / "config"
DOWNLOADS = WORK / "downloads"
CONFIG.mkdir(parents=True)
DOWNLOADS.mkdir(parents=True)
os.environ["TMEDIA_CONFIG_DIR"] = str(CONFIG)
os.environ["TMEDIA_DOWNLOAD_DIR"] = str(DOWNLOADS)

spec = importlib.util.spec_from_file_location("tmedia", str(SOURCE))
m = importlib.util.module_from_spec(spec)
sys.modules["tmedia"] = m
spec.loader.exec_module(m)


def ok(condition, label):
    if not condition:
        raise AssertionError(label)
    print("  ok:", label)


def make_session(path: Path, key: bytes = b"k" * 256) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(path)
    con.execute(
        "CREATE TABLE IF NOT EXISTS sessions "
        "(dc_id INTEGER PRIMARY KEY, server_address TEXT, port INTEGER, auth_key BLOB)"
    )
    con.execute("INSERT OR REPLACE INTO sessions VALUES (2, '149.154.167.51', 443, ?)", (key,))
    con.commit()
    con.close()


def run(coro):
    return asyncio.run(coro)


class Reporter:
    def __init__(self, answers=None):
        self.lines = []
        self.panels = []
        self._answers = iter(answers or [])
        self.progress = SimpleNamespace(update=lambda *a, **kw: None)

    def say(self, text, style=None):
        self.lines.append(text)

    def info(self, panel):
        self.panels.append(panel)

    def new_file(self, name, size):
        return object()

    def reset(self, task):
        pass

    def update(self, task, value):
        pass

    def finish_file(self, task):
        pass

    def ask(self, prompt_text, choices=None, default=None):
        try:
            ans = next(self._answers)
        except StopIteration:
            return default or (choices[0] if choices else "")
        if choices and ans not in choices:
            raise AssertionError("Test answer {0!r} not in choices {1!r}".format(ans, choices))
        return ans

    def confirm(self, prompt_text, default=False):
        return True


def opts(**overrides):
    base = dict(
        output=DOWNLOADS, workers=1, parallel=False, jobs=1,
        overwrite=True, skip_existing=False, interactive=False,
    )
    base.update(overrides)
    return m.Options(**base)


# ---------------------------------------------------------------------------
print("A) version, CLI flags, pure single-account links, clean errors")
ok(m.__version__ == "1.5.0", "version is 1.5.0")

parser = m.build_parser()
opt_names = {opt for action in parser._actions for opt in action.option_strings}
ok("-t" in opt_names and "--text" in opt_names and "--text-format" in opt_names, "text download flags present")
for web_flag in ("--web", "--mp4", "--mp3", "-q", "--quality"):
    ok(web_flag in opt_names, "web flag present: " + web_flag)
for removed in ("--login-account", "--add-account", "--list-accounts", "--account", "--single-account"):
    ok(removed not in opt_names, "no multi-account flag " + removed)

cases = [
    ("https://t.me/durov/123", "durov", 123, None, None, "public", False),
    ("https://t.me/s/durov/123", "durov", 123, None, None, "public", False),
    ("t.me/durov/123?single", "durov", 123, None, None, "public", True),
    ("https://t.me/c/1234567890/42", -1001234567890, 42, None, None, "private", False),
    ("https://t.me/c/1234567890/12/987", -1001234567890, 987, 12, None, "private", False),
    ("https://t.me/durov/123?comment=45", "durov", 123, None, 45, "public", False),
    ("tg://resolve?domain=durov&post=321&single", "durov", 321, None, None, "public", True),
    ("tg://privatepost?channel=3531073564&post=100", -1003531073564, 100, None, None, "private", False),
]
for raw, entity, msg_id, topic, comment, kind, single in cases:
    link = m.parse_link(raw)
    ok(
        link.entity == entity
        and link.message_id == msg_id
        and link.topic_id == topic
        and link.comment_id == comment
        and link.kind == kind
        and link.single == single,
        "parse " + raw,
    )

for bad in ("https://t.me/+AbCdEfGh", "https://t.me/durov/s/99", "https://t.me/s/durov"):
    try:
        m.parse_link(bad)
        raise AssertionError("should have rejected " + bad)
    except m.TMediaError:
        ok(True, "rejected invalid/story/invite link: " + bad)

class FakeProtectedError(Exception):
    pass

FakeProtectedError.__name__ = "ChatForwardsRestrictedError"
ok("protected content" in m.humanize_error(FakeProtectedError()).lower(), "humanizes ChatForwardsRestrictedError")
ok(
    "docs.telethon.dev"
    not in m.humanize_error(ValueError("Could not find the input entity for PeerChannel(channel_id=1)")),
    "humanize_error suppresses Telethon docs URL on entity ValueError",
)

# ---------------------------------------------------------------------------
print("B) deep single-account private-chat, folder, archive, saved-forward, comment & album recovery")


class FakeChannel:
    def __init__(self, cid):
        self.id = cid


class BaseFakeClient:
    async def get_messages(self, entity, ids=None, **kwargs):
        raise ValueError("Could not find the input entity")

    async def get_entity(self, entity):
        raise ValueError("Could not find the input entity")

    async def get_input_entity(self, entity):
        raise ValueError("Could not find the input entity")

    async def __call__(self, request):
        return SimpleNamespace(chats=[], messages=[], filters=[])

    def iter_dialogs(self, **kwargs):
        async def gen():
            if False:
                yield None
        return gen()


class GetChannelsClient(BaseFakeClient):
    def __init__(self):
        self.calls = []

    async def get_messages(self, entity, ids=None, **kwargs):
        if isinstance(entity, FakeChannel):
            return SimpleNamespace(id=ids, file=None, media=None, date=None)
        return None

    async def __call__(self, request):
        self.calls.append(type(request).__name__)
        if type(request).__name__ == "GetChannelsRequest":
            return SimpleNamespace(chats=[FakeChannel(1234567890)])
        return SimpleNamespace(chats=[], messages=[], filters=[])


gc_client = GetChannelsClient()
ok(run(m.resolve_message(gc_client, m.parse_link("https://t.me/c/1234567890/42"))).id == 42,
   "cold-cache GetChannels([InputChannel(id, 0)]) resolves post")
ok("GetChannelsRequest" in gc_client.calls, "GetChannelsRequest invoked")


class FolderClient(BaseFakeClient):
    async def get_messages(self, entity, ids=None, **kwargs):
        if isinstance(entity, FakeChannel):
            return SimpleNamespace(id=ids, file=None, media=None, date=None)
        raise ValueError("Could not find the input entity")

    async def __call__(self, request):
        name = type(request).__name__
        if name == "GetDialogFiltersRequest":
            peer = m.types.InputPeerChannel(channel_id=3531073564, access_hash=987654321)
            return SimpleNamespace(filters=[SimpleNamespace(pinned_peers=[], include_peers=[peer])])
        if name == "GetChannelsRequest" and request.id[0].access_hash == 987654321:
            return SimpleNamespace(chats=[FakeChannel(3531073564)])
        return SimpleNamespace(chats=[], messages=[], filters=[])


ok(
    run(m.resolve_message(FolderClient(), m.parse_link("tg://privatepost?channel=3531073564&post=100"))).id == 100,
    "custom folder InputPeerChannel resolves private post",
)


class ArchivedClient(BaseFakeClient):
    async def get_messages(self, entity, ids=None, **kwargs):
        if isinstance(entity, FakeChannel):
            return SimpleNamespace(id=ids, file=None, media=None, date=None)
        raise ValueError("Could not find the input entity")

    def iter_dialogs(self, **kwargs):
        async def gen():
            if kwargs.get("folder") == 1:
                yield SimpleNamespace(entity=FakeChannel(3531073564))
        return gen()


ok(
    run(m.resolve_message(ArchivedClient(), m.parse_link("https://t.me/c/3531073564/100"))).id == 100,
    "archived private channel (folder=1) resolved",
)


class SavedDialogClient(BaseFakeClient):
    async def get_messages(self, entity, ids=None, **kwargs):
        if isinstance(entity, FakeChannel):
            return SimpleNamespace(id=ids, file=None, media=None, date=None)
        raise ValueError("Could not find the input entity")

    async def __call__(self, request):
        if type(request).__name__ == "GetSavedDialogsRequest":
            return SimpleNamespace(chats=[FakeChannel(3531073564)])
        return SimpleNamespace(chats=[], messages=[], filters=[])


ok(
    run(m.resolve_message(SavedDialogClient(), m.parse_link("https://t.me/c/3531073564/100"))).id == 100,
    "GetSavedDialogsRequest resolves monoforum/saved peer",
)


class SavedForwardClient(BaseFakeClient):
    async def get_messages(self, entity, ids=None, **kwargs):
        if entity == "me":
            fwd = SimpleNamespace(
                from_id=m.types.PeerChannel(3531073564),
                channel_post=100,
                saved_from_peer=None,
                saved_from_msg_id=None,
            )
            return [SimpleNamespace(id=777, fwd_from=fwd, file=object(), media=None, date=None)]
        raise ValueError("Could not find the input entity")


ok(
    run(m.resolve_message(SavedForwardClient(), m.parse_link("https://t.me/c/3531073564/100"))).id == 777,
    "Saved Messages forwarded copy recovers inaccessible private post",
)


class LeftChannelClient(BaseFakeClient):
    async def __call__(self, request):
        if type(request).__name__ == "GetLeftChannelsRequest":
            return SimpleNamespace(chats=[FakeChannel(3531073564)])
        return SimpleNamespace(chats=[], messages=[], filters=[])


try:
    run(m.resolve_message(LeftChannelClient(), m.parse_link("https://t.me/c/3531073564/100")))
    raise AssertionError("expected TMediaError")
except m.TMediaError as exc:
    ok("left private channel 3531073564" in str(exc), "clear diagnostic when account left private channel")

try:
    run(m.resolve_message(BaseFakeClient(), m.parse_link("https://t.me/c/3531073564/100")))
    raise AssertionError("expected TMediaError")
except m.TMediaError as exc:
    msg_txt = str(exc)
    ok("private channel 3531073564" in msg_txt and "second" not in msg_txt.lower(),
       "clean single-account non-member error (never asks for a second account)")

DISCUSSION_PEER = m.types.PeerChannel(999888)


class CommentAndAlbumClient(BaseFakeClient):
    async def get_messages(self, entity, ids=None, **kwargs):
        if entity == "durov" and ids == 123:
            return SimpleNamespace(id=123, file=None, media=None, date=None)
        if entity == DISCUSSION_PEER and ids == 45:
            return SimpleNamespace(id=45, peer_id=DISCUSSION_PEER, grouped_id=5555, file=None, media=None, date=None)
        if entity == DISCUSSION_PEER and isinstance(ids, list):
            return [
                SimpleNamespace(id=45, grouped_id=5555, file=None),
                SimpleNamespace(id=46, grouped_id=5555, file=SimpleNamespace(name="album.mp4", mime_type="video/mp4", size=12, ext=".mp4"), media=None, date=None),
            ]
        return None

    async def __call__(self, request):
        if type(request).__name__ == "GetDiscussionMessageRequest":
            return SimpleNamespace(
                messages=[SimpleNamespace(id=40, peer_id=DISCUSSION_PEER)],
                chats=[],
            )
        return SimpleNamespace(chats=[], messages=[], filters=[])


resolved_comment_album = run(
    m.resolve_message(CommentAndAlbumClient(), m.parse_link("https://t.me/durov/123?comment=45"))
)
ok(resolved_comment_album.id == 46, "linked discussion ?comment= + grouped_id album anchor resolved")

# ---------------------------------------------------------------------------
print("C) media inspection (WebPage, Game, PaidMedia, non-downloadable diagnostics)")
STAMP = datetime(2025, 1, 2, 3, 4, 5, tzinfo=timezone.utc)
pub_link = m.parse_link("https://t.me/s/durov/55")

web_doc = m.types.Document(
    id=7, access_hash=8, file_reference=b"r", date=STAMP, dc_id=2,
    mime_type="video/mp4", size=512,
    attributes=[m.types.DocumentAttributeFilename("preview_clip.mp4")],
    thumbs=None,
)
web_msg = SimpleNamespace(
    id=55,
    date=STAMP,
    media=m.types.MessageMediaWebPage(
        webpage=m.types.WebPage(id=1, url="https://example.com", display_url="example.com", hash=0, document=web_doc)
    ),
    web_preview=SimpleNamespace(document=web_doc, photo=None),
    document=web_doc,
    file=SimpleNamespace(name="preview_clip.mp4", mime_type="video/mp4", size=512, ext=".mp4"),
)
info_web = m.inspect_media(web_msg, pub_link)
ok(info_web.name == "preview_clip.mp4" and info_web.document is web_doc, "WebPage document detected cleanly")

game_doc = m.types.Document(
    id=9, access_hash=10, file_reference=b"g", date=STAMP, dc_id=2,
    mime_type="video/mp4", size=256,
    attributes=[m.types.DocumentAttributeFilename("game.mp4")],
    thumbs=None,
)
game_msg = SimpleNamespace(
    id=56,
    date=STAMP,
    file=None,
    document=None,
    web_preview=None,
    media=SimpleNamespace(game=SimpleNamespace(document=game_doc, photo=None)),
)
info_game = m.inspect_media(game_msg, pub_link)
ok(info_game.name == "game.mp4" and info_game.target is game_doc, "MessageMediaGame media unwrapped cleanly")

poll_msg = SimpleNamespace(id=57, date=STAMP, file=None, media=m.types.MessageMediaPoll(
    poll=SimpleNamespace(id=1), results=SimpleNamespace()
))
try:
    m.inspect_media(poll_msg, pub_link)
    raise AssertionError("poll should raise TMediaError")
except m.TMediaError as exc:
    ok("poll" in str(exc).lower(), "clear non-downloadable diagnostic for poll")

# ---------------------------------------------------------------------------
print("D) zero-login credential/session recovery + profile portability + traversal guard")
session_file = CONFIG / "session.session"
make_session(session_file, b"a" * 256)
ok(m.is_telethon_session(session_file), "session SQLite validates")
m.save_credentials(m.Credentials(12345, "a" * 32, "+8801000000000"))
m.doctor()

profile_tar = WORK / "profile.tar.gz"
ok(m.export_profile(profile_tar) == 0, "profile exported")
ok((profile_tar.stat().st_mode & 0o777) == 0o600, "profile tarball is 0600")

evil_tar = WORK / "evil.tar.gz"
with tarfile.open(str(profile_tar), "r:gz") as src_tf, tarfile.open(str(evil_tar), "w:gz") as dst_tf:
    for mem in src_tf.getmembers():
        dst_tf.addfile(mem, src_tf.extractfile(mem))
    evil = tarfile.TarInfo("../pwned")
    evil.size = 4
    dst_tf.addfile(evil, io.BytesIO(b"evil"))

new_cfg = WORK / "new-pc"
old_cfg, old_cf, old_sf = m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE
m.CONFIG_DIR = new_cfg
m.CONFIG_FILE = new_cfg / "config.json"
m.SESSION_FILE = new_cfg / "session.session"
try:
    ok(m.import_profile(evil_tar) == 0, "profile imported cleanly")
    ok((new_cfg / "config.json").is_file() and (new_cfg / "session.session").is_file(),
       "config.json + session.session restored with zero login")
    ok(not (WORK / "pwned").exists() and not (new_cfg.parent / "pwned").exists(),
       "path traversal rejected")
finally:
    m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = old_cfg, old_cf, old_sf

# ---------------------------------------------------------------------------
print("E) text-only mode: exact formatting preservation + context-aware naming (v1.4.1)")
STAMP_TXT = datetime(2026, 11, 19, 9, 10, 11, tzinfo=timezone.utc)


def u16_span(full_text: str, sub: str):
    u = m.helpers.add_surrogate(full_text)
    idx = u.index(m.helpers.add_surrogate(sub))
    return idx, len(m.helpers.add_surrogate(sub))


raw_post = (
    "━━━━━━━━━━━━━━\n"
    "@tech_tips | #Linux\n"
    "━━━━━━━━━━━━━━\n\n"
    "🔥 Ubuntu Server Hardening Checklist \n\n"
    "1. Enable bold italic defense\n"
    "Quote line 1\nQuote line 2\n"
    "sudo ufw enable\n"
    "Official docs"
)
ents_post = [
    m.types.MessageEntityBold(*u16_span(raw_post, "Ubuntu Server Hardening Checklist \n")),
    m.types.MessageEntityBold(*u16_span(raw_post, "bold italic")),
    m.types.MessageEntityItalic(*u16_span(raw_post, "italic")),
    m.types.MessageEntityBlockquote(*u16_span(raw_post, "Quote line 1\nQuote line 2")),
    m.types.MessageEntityPre(*u16_span(raw_post, "sudo ufw enable"), language="bash"),
    m.types.MessageEntityTextUrl(*u16_span(raw_post, "Official docs"), url="https://ubuntu.com/docs"),
]

formatted = m.format_telegram_text(raw_post, ents_post)
ok("**Ubuntu Server Hardening Checklist**" in formatted, "bold heading trimmed cleanly off trailing newline")
ok("**bold *italic***" in formatted, "nested bold+italic uses CommonMark *italic*")
ok("> Quote line 1\n> Quote line 2" in formatted, "multi-line blockquote preserved")
ok("```bash\nsudo ufw enable\n```" in formatted, "fenced code block + language preserved")
ok("[Official docs](https://ubuntu.com/docs)" in formatted, "embedded hyperlink preserved")

ok(
    m.suggest_text_filename(raw_post, ents_post, 50, STAMP_TXT) == "Ubuntu Server Hardening Checklist.md",
    "context naming skips dividers/@mentions/#tags and identifies heading (.md default)",
)
bn_post = "📌 আজকে আমরা শিখবো কীভাবে Linux সার্ভারে Firewall সেটআপ করতে হয়\n\nপ্রথমে..."
bn_name = m.suggest_text_filename(bn_post, None, 51, STAMP_TXT)
ok(bn_name.startswith("আজকে আমরা শিখবো") and bn_name.endswith(".md"), "Bengali context title preserved safely (.md)")
code_post = "import socket\n\ndef scan_ports(host):\n    return []"
ok(
    m.suggest_text_filename(code_post, [m.types.MessageEntityPre(0, len(code_post), language="python")], 52, STAMP_TXT)
    == "python scan_ports snippet.md",
    "code-only post named from language + symbol (.md)",
)


class TextMsgClient:
    def __init__(self, msg):
        self.msg = msg

    async def get_messages(self, entity, ids=None, **kwargs):
        if isinstance(ids, list):
            return [self.msg]
        return self.msg


text_link = m.parse_link("https://t.me/tech_tips/50")
msg_obj = SimpleNamespace(
    id=50, date=STAMP_TXT, file=None, media=None,
    message=raw_post, raw_text=raw_post, entities=ents_post, web_preview=None,
)
rep_txt = Reporter()
res_md = run(m.download_once(TextMsgClient(msg_obj), text_link, opts(text_only=True), rep_txt))
ok(res_md == "downloaded", "download_once(text_only=True) defaults to .md")
saved_md = DOWNLOADS / "Ubuntu Server Hardening Checklist.md"
ok(saved_md.is_file() and saved_md.read_text(encoding="utf-8") == formatted + "\n",
   "saved .md matches exact formatted Markdown")

res_plain = run(m.download_once(TextMsgClient(msg_obj), text_link, opts(text_only=True, text_format="plain"), rep_txt))
saved_txt = DOWNLOADS / "Ubuntu Server Hardening Checklist.txt"
ok(res_plain == "downloaded" and saved_txt.read_text(encoding="utf-8") == raw_post + "\n",
   "--text-format plain writes verbatim raw_text")

menu_calls = []
orig_text_mode, orig_web_mode, orig_prompt = m.text_only_mode, m.web_direct_mode, m.Prompt.ask


async def fake_text_mode(client, options):
    menu_calls.append("text_only")


async def fake_web_mode(options, url=None):
    menu_calls.append("web")


answers_m = iter(["3", "4", "0"])
m.text_only_mode = fake_text_mode
m.web_direct_mode = fake_web_mode
m.Prompt.ask = lambda *a, **kw: next(answers_m)
try:
    run(m.menu_loop(TextMsgClient(msg_obj), opts()))
    ok(menu_calls == ["text_only", "web"], "Main Menu [3] -> text_only and [4] -> web_direct_mode")
finally:
    m.text_only_mode, m.web_direct_mode, m.Prompt.ask = orig_text_mode, orig_web_mode, orig_prompt

# ---------------------------------------------------------------------------
print("F) Universal Web Downloader (v1.5.0): PDFs, MP4 qualities, MP3 audio, HTML scan & zero-login")

ok(m.is_telegram_url("https://t.me/durov/1") and m.is_telegram_url("tg://resolve?domain=durov&post=1"),
   "is_telegram_url True for Telegram links")
ok(not m.is_telegram_url("https://youtu.be/abc") and not m.is_telegram_url("https://example.com/a.pdf"),
   "is_telegram_url False for general web links")
ok(
    m.normalize_web_url("https://www.dropbox.com/s/xyz/file.pdf?dl=0")
    == "https://www.dropbox.com/s/xyz/file.pdf?dl=1",
    "Dropbox share URLs normalized to dl=1",
)
ok(m.normalize_web_url("example.com/guide.pdf") == "https://example.com/guide.pdf",
   "missing scheme normalized to https://")

PDF_BYTES = b"%PDF-1.4\n%fake pdf payload for tmedia v1.5\n%%EOF\n"
MP4_BYTES = b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom" + (b"\xaa" * 512)
ZIP_BYTES = b"PK\x03\x04fakezipbytes"


class LocalWebHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send_bytes(self, code, data, ctype, extra_headers=None, send_body=True):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if send_body:
            self.wfile.write(data)

    def do_HEAD(self):
        if self.path == "/range_only.pdf":
            self.send_response(405)
            self.end_headers()
            return
        if self.path == "/docs/manual":
            self._send_bytes(
                200, PDF_BYTES, "application/pdf",
                {"Content-Disposition": "attachment; filename*=UTF-8''User%20Manual%202026.pdf"},
                send_body=False,
            )
        elif self.path == "/video/sample.mp4":
            self._send_bytes(200, MP4_BYTES, "video/mp4", send_body=False)
        elif self.path == "/files/archive.zip":
            self._send_bytes(200, ZIP_BYTES, "application/zip", send_body=False)
        else:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()

    def do_GET(self):
        if self.path in {"/docs/manual", "/range_only.pdf"}:
            hdrs = (
                {"Content-Disposition": "attachment; filename*=UTF-8''User%20Manual%202026.pdf"}
                if self.path == "/docs/manual"
                else {"Content-Disposition": 'attachment; filename="range_manual.pdf"'}
            )
            if self.headers.get("Range") == "bytes=0-4095":
                hdrs["Content-Range"] = "bytes 0-{0}/{1}".format(len(PDF_BYTES) - 1, len(PDF_BYTES))
                self._send_bytes(206, PDF_BYTES, "application/pdf", hdrs)
            else:
                self._send_bytes(200, PDF_BYTES, "application/pdf", hdrs)
        elif self.path == "/video/sample.mp4":
            self._send_bytes(200, MP4_BYTES, "video/mp4")
        elif self.path == "/files/archive.zip":
            self._send_bytes(200, ZIP_BYTES, "application/zip")
        elif self.path == "/page/landing":
            html = (
                "<html><head>"
                '<meta property="og:video" content="/video/sample.mp4">'
                "</head><body>"
                '<video><source src="/video/sample.mp4" label="720p"></video>'
                '<a href="/files/archive.zip">Bundle ZIP</a>'
                '<script>var u = "https:\\/\\/cdn.example.com\\/hls\\/master.m3u8";</script>'
                "</body></html>"
            ).encode("utf-8")
            self._send_bytes(200, html, "text/html; charset=utf-8")
        else:
            self.send_response(404)
            self.end_headers()


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), LocalWebHandler)
port = server.server_address[1]
srv_thread = threading.Thread(target=server.serve_forever, daemon=True)
srv_thread.start()
base_url = "http://127.0.0.1:{0}".format(port)

try:
    # 1. Direct PDF download + Range GET fallback on HTTP 405 HEAD
    p1 = m.probe_http_url(base_url + "/docs/manual")
    ok(p1 is not None and p1.disposition_name == "User Manual 2026.pdf" and p1.content_length == len(PDF_BYTES),
       "HEAD probe reads Content-Disposition UTF-8 filename and Content-Length")
    p2 = m.probe_http_url(base_url + "/range_only.pdf")
    ok(p2 is not None and p2.disposition_name == "range_manual.pdf" and p2.content_length == len(PDF_BYTES),
       "Range GET fallback works when HEAD returns HTTP 405")

    res_pdf = run(m.web_download_once(base_url + "/docs/manual", opts(), Reporter()))
    pdf_out = DOWNLOADS / "User Manual 2026.pdf"
    ok(res_pdf == "downloaded" and pdf_out.read_bytes() == PDF_BYTES, "direct PDF downloaded byte-for-byte")

    # 2. Direct MP4 URL -> asks MP4 vs MP3, shows MP4 quality options, downloads MP4 cleanly
    orig_extract = m._extract_ytdlp_info
    async def no_ytdlp(u, allow_playlist=False):
        raise RuntimeError("not needed for raw mp4")
    m._extract_ytdlp_info = no_ytdlp
    try:
        # Mock ffmpeg missing -> still offers MP4 vs MP3 and Original MP4 quality
        orig_which = shutil.which
        shutil.which = lambda name: None if name in {"ffmpeg", "ffprobe"} else orig_which(name)
        try:
            rep_mp4 = Reporter(answers=["1", "1"])
            res_mp4 = run(m.web_download_once(base_url + "/video/sample.mp4", opts(interactive=True), rep_mp4))
            ok(res_mp4 == "downloaded" and (DOWNLOADS / "sample.mp4").read_bytes() == MP4_BYTES,
               "direct MP4 URL offers format+quality choices and saves exact sample.mp4")

            # Now mock ffmpeg present -> summarize_ytdlp_formats exposes 1080/720/480/360 and MP3 converts via ffmpeg
            shutil.which = lambda name: "/usr/bin/ffmpeg" if name == "ffmpeg" else (None if name == "ffprobe" else orig_which(name))
            _, _, mp4_quals = m.summarize_ytdlp_formats({"ext": "mp4", "formats": []}, has_ffmpeg=True)
            ok(any(q.transcode_height == 720 for q in mp4_quals), "raw MP4 exposes ffmpeg resize qualities (720p/480p/360p)")

            orig_subproc_run = subprocess.run
            ffmpeg_cmds = []
            def fake_subproc(cmd, **kw):
                ffmpeg_cmds.append(cmd)
                Path(cmd[-1]).write_bytes(b"ID3fakemp3bytes")
                return SimpleNamespace(returncode=0, stdout="", stderr="")
            subprocess.run = fake_subproc
            try:
                rep_mp3 = Reporter(answers=["2"])  # choose Audio Only (MP3)
                res_mp3 = run(m.web_download_once(base_url + "/video/sample.mp4", opts(interactive=True), rep_mp3))
                ok(res_mp3 == "downloaded" and (DOWNLOADS / "sample.mp3").read_bytes() == b"ID3fakemp3bytes",
                   "MP4 URL converted to MP3 when user chooses [2] Audio Only (MP3)")
                ok(any("libmp3lame" in cmd for cmd in ffmpeg_cmds), "ffmpeg invoked with libmp3lame for MP3")
            finally:
                subprocess.run = orig_subproc_run
        finally:
            shutil.which = orig_which
    finally:
        m._extract_ytdlp_info = orig_extract

    # 3. yt-dlp adaptive video inspector: lists 1080p/720p/480p/360p, interactive MP4/MP3 + quality, CLI -q / --mp3
    fake_info = {
        "id": "demo123",
        "title": "Demo Video / Talk: 2026",
        "extractor_key": "YouTube",
        "duration": 185,
        "webpage_url": "https://youtu.be/demo123",
        "formats": [
            {"format_id": "137", "vcodec": "avc1", "acodec": "none", "height": 1080, "fps": 60, "ext": "mp4", "filesize": 50_000_000},
            {"format_id": "22", "vcodec": "avc1", "acodec": "mp4a", "height": 720, "fps": 30, "ext": "mp4", "filesize": 22_000_000},
            {"format_id": "135", "vcodec": "avc1", "acodec": "none", "height": 480, "fps": 30, "ext": "mp4", "filesize": 12_000_000},
            {"format_id": "18", "vcodec": "avc1", "acodec": "mp4a", "height": 360, "fps": 30, "ext": "mp4", "filesize": 6_000_000},
            {"format_id": "140", "vcodec": "none", "acodec": "mp4a", "ext": "m4a", "filesize": 3_000_000},
        ],
    }
    has_v, has_a, quals = m.summarize_ytdlp_formats(fake_info, has_ffmpeg=True)
    ok(has_v and has_a and [q.height for q in quals] == [1080, 720, 480, 360],
       "summarize_ytdlp_formats returns descending supported heights [1080, 720, 480, 360]")
    ok(quals[0].size_bytes == 53_000_000, "adaptive video size includes best audio estimate")

    # Interactive choice: [1] MP4, then [2] 720p
    rep_pick = Reporter(answers=["1", "2"])
    mode_picked, q_picked = m._choose_video_format_and_quality(fake_info, has_v, has_a, quals, opts(interactive=True), rep_pick)
    ok(mode_picked == "mp4" and q_picked.height == 720, "interactive prompt selects MP4 720p")

    # CLI -q 480 --mp4
    mode_cli, q_cli = m._choose_video_format_and_quality(fake_info, has_v, has_a, quals, opts(media_choice="mp4", quality="480"), Reporter())
    ok(mode_cli == "mp4" and q_cli.height == 480, "--mp4 -q 480 selects 480p directly")

    # Mock yt_dlp.YoutubeDL for end-to-end MP3 & MP4 download test
    import yt_dlp
    orig_ydl_cls = yt_dlp.YoutubeDL
    captured_ydl_opts = []

    class FakeYDL:
        def __init__(self, ydl_opts):
            self.opts = ydl_opts
            captured_ydl_opts.append(ydl_opts)

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def extract_info(self, url, download=False):
            return fake_info

        def download(self, urls):
            for hook in self.opts.get("progress_hooks", []):
                hook({"status": "downloading", "downloaded_bytes": 512, "total_bytes": 1024})
                hook({"status": "downloading", "downloaded_bytes": 768, "total_bytes_estimate": 1536})
                hook({"status": "downloading", "downloaded_bytes": 1024, "total_bytes": None})
            home = Path(self.opts["paths"]["home"])
            is_mp3 = any(pp.get("preferredcodec") == "mp3" for pp in self.opts.get("postprocessors", []))
            out = home / ("download.mp3" if is_mp3 else "download.mp4")
            out.write_bytes(b"MP3DATA" if is_mp3 else b"MP4DATA")

    yt_dlp.YoutubeDL = FakeYDL
    orig_which2 = shutil.which
    shutil.which = lambda name: "/usr/bin/ffmpeg" if name == "ffmpeg" else orig_which2(name)
    try:
        r_yt_mp4 = run(m.web_download_once("https://youtu.be/demo123", opts(media_choice="mp4", quality="720"), Reporter()))
        ok(r_yt_mp4 == "downloaded" and (DOWNLOADS / "Demo Video Talk 2026.mp4").read_bytes() == b"MP4DATA",
           "yt-dlp MP4 720p downloaded cleanly with sanitized title")

        r_yt_mp3 = run(m.web_download_once("https://youtu.be/demo123", opts(media_choice="mp3"), Reporter()))
        ok(r_yt_mp3 == "downloaded" and (DOWNLOADS / "Demo Video Talk 2026.mp3").read_bytes() == b"MP3DATA",
           "yt-dlp --mp3 invokes FFmpegExtractAudio and saves .mp3")
        ok(captured_ydl_opts[-1]["postprocessors"][0]["preferredcodec"] == "mp3", "postprocessor requested mp3")
    finally:
        yt_dlp.YoutubeDL = orig_ydl_cls
        shutil.which = orig_which2

    # 4. Arbitrary webpage HTML media scanner (ssvid/fsaved style HTML + og:video + ZIP + inline .m3u8)
    cands = m.fetch_html_candidates(base_url + "/page/landing")
    cand_kinds = [c[0] for c in cands]
    cand_urls = [c[1] for c in cands]
    ok("VIDEO" in cand_kinds and "FILE" in cand_kinds, "HTML scanner discovers embedded video and ZIP file")
    ok(any("master.m3u8" in u for u in cand_urls), "HTML scanner discovers escaped JSON .m3u8 stream")

    # Pick candidate #2 (archive.zip) interactively from HTML landing page
    orig_ext2 = m._extract_ytdlp_info
    m._extract_ytdlp_info = no_ytdlp
    try:
        zip_idx = next(i for i, (_k, u, _l) in enumerate(cands, 1) if u.endswith("archive.zip"))
        res_html = run(m.web_download_once(base_url + "/page/landing", opts(interactive=True), Reporter(answers=[str(zip_idx)])))
        ok(res_html == "downloaded" and (DOWNLOADS / "archive.zip").read_bytes() == ZIP_BYTES,
           "arbitrary HTML page interactive pick downloads target file")
    finally:
        m._extract_ytdlp_info = orig_ext2

    # 5. Zero-Telegram-login routing via m.run() for non-Telegram URL & pure-web batch file
    empty_cfg = WORK / "empty-cfg"
    empty_cfg.mkdir(exist_ok=True)
    old_c = (m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE)
    m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = empty_cfg, empty_cfg / "config.json", empty_cfg / "session.session"
    pdf_out.unlink(missing_ok=True)
    try:
        cli_args = m.build_parser().parse_args([
            "--no-banner", "-o", str(DOWNLOADS), "--overwrite", "-l", base_url + "/docs/manual",
        ])
        rc = run(m.run(cli_args))
        ok(rc == 0 and pdf_out.read_bytes() == PDF_BYTES,
           "tmedia -l <http_pdf_url> succeeds with ZERO Telegram credentials/session")

        # Batch of pure web URLs also skips Telegram login
        (DOWNLOADS / "archive.zip").unlink(missing_ok=True)
        web_txt = WORK / "web_urls.txt"
        web_txt.write_text("# web links\n" + base_url + "/files/archive.zip\n", encoding="utf-8")
        batch_args = m.build_parser().parse_args([
            "--no-banner", "-o", str(DOWNLOADS), "--overwrite", "-b", str(web_txt),
        ])
        rc2 = run(m.run(batch_args))
        ok(rc2 == 0 and (DOWNLOADS / "archive.zip").read_bytes() == ZIP_BYTES,
           "tmedia -b <web_urls.txt> auto-routes to web batch with ZERO Telegram login")
    finally:
        m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = old_c
finally:
    server.shutdown()
    server.server_close()

# ---------------------------------------------------------------------------
print("G) Crash-safe Incomplete Downloads + Byte-Level Resume (CLI & Android)")

BIG_PAYLOAD = bytes((i * 131) % 256 for i in range(600_000))
range_requests = []
drop_first_http = {"drop": True}


class ResumeWebHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_HEAD(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(len(BIG_PAYLOAD)))
        self.send_header("Content-Disposition", 'attachment; filename="resume_movie.bin"')
        self.end_headers()

    def do_GET(self):
        rng = self.headers.get("Range") or ""
        if rng.startswith("bytes="):
            range_requests.append(rng)
            part = rng[6:].split(",")[0].strip()
            s_str, e_str = part.split("-", 1)
            start = int(s_str) if s_str else 0
            end = int(e_str) if e_str else (len(BIG_PAYLOAD) - 1)
            chunk = BIG_PAYLOAD[start : end + 1]
            self.send_response(206)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Range", f"bytes {start}-{start + len(chunk) - 1}/{len(BIG_PAYLOAD)}")
            self.send_header("Content-Length", str(len(chunk)))
            self.end_headers()
            self.wfile.write(chunk)
            return

        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(len(BIG_PAYLOAD)))
        self.end_headers()
        if drop_first_http["drop"]:
            drop_first_http["drop"] = False
            # Write first 200,000 bytes and close socket abruptly (simulates network drop / mid-download stop)
            self.wfile.write(BIG_PAYLOAD[:200_000])
            self.wfile.flush()
            return
        self.wfile.write(BIG_PAYLOAD)


inc_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), ResumeWebHandler)
inc_url = f"http://127.0.0.1:{inc_srv.server_port}/files/resume_movie.bin"
threading.Thread(target=inc_srv.serve_forever, daemon=True).start()

inc_cfg = WORK / "inc-cfg"
inc_cfg.mkdir(exist_ok=True)
old_cfg_tup = (m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE)
m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = inc_cfg, inc_cfg / "config.json", inc_cfg / "session.session"
(DOWNLOADS / "resume_movie.bin").unlink(missing_ok=True)

try:
    # 1. Interrupted HTTP download persists record + exact timestamp + remaining bytes + partial file
    res_fail = run(m.process_web_link(inc_url, opts(interactive=False), Reporter()))
    ok(res_fail == "failed", "abruptly truncated HTTP download returns failed status")
    inc_items = m.load_incomplete_items()
    ok(len(inc_items) == 1, "incomplete.json recorded interrupted HTTP download")
    item0 = inc_items[0]
    ok(bool(re.match(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$", item0["updated_at"])),
       f"exact YYYY-MM-DD HH:MM:SS date & time saved ({item0['updated_at']})")
    ok(item0["downloaded_bytes"] == 200_000 and item0["total_bytes"] == 600_000 and item0["remaining_bytes"] == 400_000,
       "exact downloaded (200KB), total (600KB) and remaining (400KB) tracked")
    ok(Path(item0["part_path"]).is_file() and Path(item0["part_path"]).stat().st_size == 200_000,
       ".part file preserved on disk for byte-level resume")

    # 2. Opening tmedia --web (web_menu_loop) immediately displays Incomplete section & option [3]
    captured_choices = []
    orig_prompt_ask = m.Prompt.ask
    orig_con_print = m.console.print
    printed_renders = []
    m.console.print = lambda obj, *a, **kw: printed_renders.append(obj)
    def fake_ask_web(prompt_text, choices=None, default=None):
        captured_choices.append(list(choices or []))
        return "0"
    m.Prompt.ask = fake_ask_web
    try:
        run(m.web_menu_loop(opts(interactive=True)))
    finally:
        m.Prompt.ask = orig_prompt_ask
        m.console.print = orig_con_print
    ok(captured_choices and "3" in captured_choices[0], "tmedia --web exposes [3] Incomplete Downloads when items exist")
    ok(any(getattr(r, "title", "") and "Incomplete Downloads" in str(r.title) for r in printed_renders),
       "tmedia --web renders Incomplete Downloads panel automatically on startup")

    # 3. Resume via resume_all_incomplete uses Range 206 & cleans incomplete.json on completion
    run(m.resume_all_incomplete(opts(interactive=False)))
    ok(any(r.startswith("bytes=200000-") for r in range_requests), f"HTTP Range resume sent bytes=200000- ({range_requests})")
    ok((DOWNLOADS / "resume_movie.bin").read_bytes() == BIG_PAYLOAD, "resumed file is 100% byte-identical")
    ok(m.load_incomplete_items() == [], "completed item auto-removed from incomplete.json")
    ok(not Path(item0["part_path"]).exists(), ".part temp file cleaned up after completion")

    # 4. Opening tmedia --web AFTER completion hides Incomplete panel & option [3]
    captured_choices2 = []
    printed_renders2 = []
    m.console.print = lambda obj, *a, **kw: printed_renders2.append(obj)
    m.Prompt.ask = lambda prompt_text, choices=None, default=None: (captured_choices2.append(list(choices or [])) or "0")
    try:
        run(m.web_menu_loop(opts(interactive=True)))
    finally:
        m.Prompt.ask = orig_prompt_ask
        m.console.print = orig_con_print
    ok(captured_choices2 and "3" not in captured_choices2[0], "tmedia --web hides [3] once all incomplete items finish")
    ok(not any("Incomplete Downloads" in str(getattr(r, "title", "")) for r in printed_renders2),
       "tmedia --web hides Incomplete Downloads panel when list is empty")

    # 5. Interrupted yt-dlp download preserves .part + resumes with continuedl=True & auto-cleans
    import yt_dlp
    orig_ydl_cls2 = yt_dlp.YoutubeDL
    yt_calls = {"n": 0}
    yt_opts_seen = []

    class ResumableFakeYDL:
        def __init__(self, ydl_opts):
            self.opts = ydl_opts
            yt_opts_seen.append(ydl_opts)

        def __enter__(self):
            return self

        def __exit__(self, *a):
            return False

        def extract_info(self, url, download=False):
            return {
                "id": "ytres1",
                "title": "Crash Safe Lecture",
                "webpage_url": url,
                "ext": "mp4",
                "formats": [{"format_id": "22", "vcodec": "avc1", "acodec": "mp4a", "height": 720, "ext": "mp4", "filesize": 10000}],
            }

        def download(self, urls):
            yt_calls["n"] += 1
            home = Path(self.opts["paths"]["home"])
            part = home / "download.mp4.part"
            if yt_calls["n"] == 1:
                part.write_bytes(b"A" * 4000)
                for h in self.opts.get("progress_hooks", []):
                    h({"status": "downloading", "downloaded_bytes": 4000, "total_bytes": 10000})
                raise RuntimeError("power drop simulation")
            ok(part.is_file() and part.stat().st_size == 4000, "yt-dlp resume still finds 4000B .part in persistent temp_dir")
            part.unlink(missing_ok=True)
            (home / "download.mp4").write_bytes(b"A" * 4000 + b"B" * 6000)

    yt_dlp.YoutubeDL = ResumableFakeYDL
    try:
        r_yt_fail = run(m.web_download_once("https://youtu.be/ytres1", opts(media_choice="mp4", quality="720"), Reporter()))
    except m.TMediaError:
        r_yt_fail = "failed"
    ok(r_yt_fail == "failed", "interrupted yt-dlp download raises friendly error")
    yt_inc = m.load_incomplete_items()
    ok(len(yt_inc) == 1 and yt_inc[0]["downloaded_bytes"] == 4000 and yt_inc[0]["remaining_bytes"] == 6000,
       "yt-dlp interruption saved 4000B done / 6000B left + temp_dir")
    ok(yt_opts_seen[-1].get("continuedl") is True, "yt-dlp configures continuedl=True")

    run(m.resume_all_incomplete(opts(media_choice="mp4", quality="720")))
    ok((DOWNLOADS / "Crash Safe Lecture.mp4").read_bytes() == (b"A" * 4000 + b"B" * 6000),
       "resumed yt-dlp video saved complete bytes")
    ok(m.load_incomplete_items() == [], "resumed yt-dlp entry auto-cleaned from incomplete.json")
    yt_dlp.YoutubeDL = orig_ydl_cls2

    # 6. Android tmedia_android.py incomplete tracking + HTTP Range resume parity
    android_py_dir = str(Path(__file__).resolve().parent.parent / "android" / "app" / "src" / "main" / "python")
    if android_py_dir not in sys.path:
        sys.path.insert(0, android_py_dir)
    import tmedia_android as ta
    and_home = WORK / "android-home"
    and_home.mkdir(exist_ok=True)
    ta.HOME_DIR = and_home
    ta.CONFIG_DIR = and_home / ".config" / "tmedia"
    ta.CONFIG_FILE = ta.CONFIG_DIR / "config.json"
    ta.SESSION_FILE = ta.CONFIG_DIR / "session.session"
    ta.INCOMPLETE_FILE = ta.CONFIG_DIR / "incomplete.json"
    ta.STAGING_DIR = and_home / "staging"

    drop_first_http["drop"] = True
    res_and1 = json.loads(ta.execute_download(inc_url, "direct_file", title_hint="resume_movie.bin"))
    ok(not res_and1["ok"], "Android execute_download fails cleanly on mid-stream drop")
    and_items = json.loads(ta.list_incomplete())["items"]
    ok(len(and_items) == 1 and and_items[0]["downloaded_bytes"] == 200_000 and and_items[0]["remaining_bytes"] == 400_000,
       "Android list_incomplete reports exact 200KB done / 400KB remaining + timestamp")
    res_and2 = json.loads(ta.execute_download(inc_url, "direct_file", title_hint="resume_movie.bin"))
    ok(res_and2["ok"] and Path(res_and2["file_path"]).read_bytes() == BIG_PAYLOAD,
       "Android execute_download resumes via HTTP Range to exact 600KB")
    ta.remove_incomplete(res_and2["job_id"], delete_files=True)
    ok(json.loads(ta.list_incomplete())["items"] == [], "Android remove_incomplete cleans entry and staging files")

    # 7. Incomplete Menu UX: selection parser, total footer row, [1] select one by one, [2] continue all, [3] remove completely
    ok(m._parse_index_selection("1", 3) == [1], "single selection parses")
    ok(m._parse_index_selection("1, 3, 1", 4) == [1, 3], "comma selection deduplicates cleanly")
    ok(m._parse_index_selection("2-4", 4) == [2, 3, 4], "range selection parses")
    ok(m._parse_index_selection("99", 2) == [], "out-of-range selection rejected safely")

    p1 = inc_cfg / "a.part"
    p2 = inc_cfg / "b.part"
    p3 = inc_cfg / "c.part"
    for p in (p1, p2, p3):
        p.write_bytes(b"1234")
    for idx_k, part_p in enumerate((p1, p2, p3), 1):
        m._upsert_incomplete({
            "id": f"ux-{idx_k}",
            "kind": "http",
            "title": f"Item {idx_k}",
            "filename": f"item_{idx_k}.bin",
            "source_url": inc_url,
            "dest_dir": str(DOWNLOADS),
            "part_path": str(part_p),
            "downloaded_bytes": 1000 * idx_k,
            "total_bytes": 5000,
            "remaining_bytes": 5000 - (1000 * idx_k),
            "reason": "Stopped",
        })
    pnl = m.render_incomplete_panel(m.load_incomplete_items())
    ok("TOTAL (3 items)" in str(pnl.renderable.columns[1]._cells), "incomplete table includes TOTAL summary row")

    # Test [1] Select one by one (e.g. "2") & [3] Remove specific item ("1") & [3]->[2] Remove ALL completely
    answers = iter(["1", "2", "3", "1", "1", "3", "2"])
    confirms = iter([True])
    resumed_ids = []
    orig_resume_one = m.resume_incomplete_entry
    orig_confirm_ask = m.Confirm.ask
    async def fake_resume_one(entry, *a, **kw):
        resumed_ids.append(entry["id"])
        m._remove_incomplete(entry["id"], cleanup_files=True)
        return "downloaded"
    m.resume_incomplete_entry = fake_resume_one
    m.Prompt.ask = lambda *a, **kw: next(answers, "0")
    m.Confirm.ask = lambda *a, **kw: next(confirms, False)
    m.console.print = lambda *a, **kw: None
    try:
        run(m.incomplete_menu_loop(opts(interactive=True)))
    finally:
        m.resume_incomplete_entry = orig_resume_one
        m.Prompt.ask = orig_prompt_ask
        m.Confirm.ask = orig_confirm_ask
        m.console.print = orig_con_print
    ok(resumed_ids == ["ux-2"], "option [1] resumed selected item #2 and cleaned it up")
    ok(m.load_incomplete_items() == [], "option [3] removed remaining entries completely")
    ok(not p1.exists() and not p2.exists() and not p3.exists(), "option [3] deleted all .part files completely")
finally:
    m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = old_cfg_tup
    inc_srv.shutdown()
    inc_srv.server_close()

# ---------------------------------------------------------------------------
print("H) Native TeraBox & Mirror Engine (expired shares, folder recursion, ndus dlink + Range resume, HLS preview)")

for tb_host in (
    "https://terafileshare.com/s/1XCW5wZ5yNuXQiva7GGMKiw",
    "https://1024terabox.com/s/1O2yRZEFF7C2mRnQI5R6zyg",
    "https://www.1024tera.com/sharing/link?surl=O2yRZEFF7C2mRnQI5R6zyg",
    "https://www.terabox.app/s/1AbCdEfGh",
    "https://freeterabox.com/s/1XyZ",
):
    ok(m.is_terabox_url(tb_host), f"detects TeraBox host: {tb_host}")
ok(not m.is_terabox_url("https://youtu.be/dQw4w9WgXcQ"), "non-TeraBox URL stays False")

TB_FULL_BYTES = b"TB_FULL_MP4_" * 30_000  # 360,000 bytes
TB_SEG1 = b"\x47\x40\x11\x10" + b"S1" * 200
TB_SEG2 = b"\x47\x40\x11\x10" + b"S2" * 200
tb_drop_once = {"drop": True}
tb_range_seen = []


class MockTeraBoxHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send_json(self, obj):
        raw = json.dumps(obj).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_HEAD(self):
        if self.path.startswith("/cdn/bd_ex_bf.mp4"):
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(len(TB_FULL_BYTES)))
            self.end_headers()
            return
        self.send_response(405)
        self.end_headers()

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        base_url = f"http://127.0.0.1:{self.server.server_port}"

        if parsed.path == "/sharing/link":
            tok = "AABBCCDD" * 8
            html = f'<html><script>decodeURIComponent("jsToken%20%3D%20a%7D%3Bfn%28%22{tok}%22%29")</script></html>'.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)
            return

        if parsed.path == "/api/shorturlinfo":
            surl = (qs.get("shorturl") or [""])[0]
            if "EXPIRED" in surl:
                return self._send_json({"errno": -3, "fcount": 0, "list": [], "shareid": 1, "uk": 2})
            return self._send_json({
                "errno": 0, "shareid": 34705058808, "uk": 4398831130259,
                "sign": "testsig", "timestamp": 1796000000, "randsk": "rk%3D",
                "list": [
                    {"fs_id": "111", "server_filename": "FolderA", "path": "/FolderA", "isdir": "1", "size": "0"},
                ],
            })

        if parsed.path == "/share/list":
            return self._send_json({
                "errno": 0,
                "list": [
                    {"fs_id": "200457999779179", "server_filename": "BD Ex BF.mp4", "size": str(len(TB_FULL_BYTES)), "isdir": "0", "category": "1", "duration": 464, "width": 360, "height": 480},
                ],
            })

        if parsed.path == "/share/download":
            ck = self.headers.get("Cookie") or ""
            if "ndus=VALID_TB_COOKIE" not in ck:
                return self._send_json({"errno": 2, "errmsg": "login required"})
            return self._send_json({
                "errno": 0,
                "list": [{"fs_id": "200457999779179", "dlink": f"{base_url}/cdn/bd_ex_bf.mp4"}],
            })

        if parsed.path == "/share/streaming":
            if (qs.get("type") or [""])[0] == "M3U8_AUTO_480":
                pl = f"#EXTM3U\n#EXTINF:10,\n{base_url}/seg/1.ts\n#EXTINF:10,\n{base_url}/seg/2.ts\n#EXT-X-ENDLIST\n".encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/x-mpegURL")
                self.send_header("Content-Length", str(len(pl)))
                self.end_headers()
                self.wfile.write(pl)
                return
            return self._send_json({"errno": 130})

        if parsed.path == "/seg/1.ts":
            self.send_response(200)
            self.send_header("Content-Length", str(len(TB_SEG1)))
            self.end_headers()
            self.wfile.write(TB_SEG1)
            return

        if parsed.path == "/seg/2.ts":
            self.send_response(200)
            self.send_header("Content-Length", str(len(TB_SEG2)))
            self.end_headers()
            self.wfile.write(TB_SEG2)
            return

        if parsed.path == "/cdn/bd_ex_bf.mp4":
            ck = self.headers.get("Cookie") or ""
            if "ndus=VALID_TB_COOKIE" not in ck:
                self.send_response(403)
                self.end_headers()
                return
            rng = self.headers.get("Range") or ""
            if rng.startswith("bytes="):
                tb_range_seen.append(rng)
                s_str = rng[6:].split("-", 1)[0]
                start = int(s_str) if s_str else 0
                chunk = TB_FULL_BYTES[start:]
                self.send_response(206)
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Range", f"bytes {start}-{len(TB_FULL_BYTES)-1}/{len(TB_FULL_BYTES)}")
                self.send_header("Content-Length", str(len(chunk)))
                self.end_headers()
                self.wfile.write(chunk)
                return
            self.send_response(200)
            self.send_header("Content-Length", str(len(TB_FULL_BYTES)))
            self.end_headers()
            if tb_drop_once["drop"]:
                tb_drop_once["drop"] = False
                self.wfile.write(TB_FULL_BYTES[:120_000])
                self.wfile.flush()
                return
            self.wfile.write(TB_FULL_BYTES)
            return


tb_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockTeraBoxHandler)
tb_base = f"http://127.0.0.1:{tb_srv.server_port}"
threading.Thread(target=tb_srv.serve_forever, daemon=True).start()

tb_cfg = WORK / "tb-cfg"
tb_cfg.mkdir(exist_ok=True)
old_cfg_tb = (m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE)
m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = tb_cfg, tb_cfg / "config.json", tb_cfg / "session.session"
(DOWNLOADS / "BD Ex BF.mp4").unlink(missing_ok=True)
(DOWNLOADS / "BD Ex BF (preview).ts").unlink(missing_ok=True)
(DOWNLOADS / "BD Ex BF (preview).mp4").unlink(missing_ok=True)

try:
    # 1. Expired TeraBox share returns clean errno=-3 diagnostic (never yt-dlp Unsupported URL)
    try:
        run(m.web_download_once(f"{tb_base}/sharing/link?surl=EXPIRED999", opts(interactive=False), Reporter()))
        raise AssertionError("expected expired TeraBox error")
    except m.TMediaError as exc:
        ok("expired" in str(exc).lower() and "-3" in str(exc) and "unsupported url" not in str(exc).lower(),
           "expired TeraBox share produces crisp diagnostic without yt-dlp fallback error")

    # 2. Anonymous preview stream without cookie works cleanly via --terabox-preview
    pv_opts = m.dataclass_replace(opts(interactive=False, media_choice="mp4"), terabox_preview=True)
    ok(run(m.web_download_once(f"{tb_base}/sharing/link?surl=LIVE999", pv_opts, Reporter())) == "downloaded",
       "TeraBox anonymous HLS preview downloads cleanly without cookie")
    pv_files = [p for p in DOWNLOADS.iterdir() if p.name.startswith("BD Ex BF (preview)")]
    ok(bool(pv_files), "TeraBox preview saved output file")
    for p in pv_files:
        p.unlink(missing_ok=True)

    # 3. Saving ndus cookie (preserving existing config keys!) + full resumable download after mid-stream drop
    m.save_credentials(m.Credentials(12345, "a" * 32, "+8801000000000"))
    m.save_terabox_cookie("VALID_TB_COOKIE")
    ok(m.load_terabox_cookie() == "ndus=VALID_TB_COOKIE", "normalized & persisted TeraBox ndus cookie")
    ok(m.discover_credentials()[0].api_id == 12345, "saving TeraBox cookie preserved Telegram API credentials")

    full_opts = opts(interactive=False, media_choice="mp4", quality="best")
    r_tb1 = run(m.process_web_link(f"{tb_base}/sharing/link?surl=LIVE999", full_opts, Reporter()))
    ok(r_tb1 == "failed", "truncated TeraBox CDN stream fails cleanly and records incomplete item")
    tb_inc = m.load_incomplete_items()
    ok(len(tb_inc) == 1 and tb_inc[0]["downloaded_bytes"] == 120_000 and tb_inc[0]["kind"] == "terabox_http",
       "TeraBox interruption saved exact 120KB progress & terabox_http metadata")

    run(m.resume_all_incomplete(full_opts))
    ok(any(r == "bytes=120000-" for r in tb_range_seen), f"TeraBox resume re-minted dlink & sent Range bytes=120000- ({tb_range_seen})")
    ok((DOWNLOADS / "BD Ex BF.mp4").read_bytes() == TB_FULL_BYTES, "resumed TeraBox MP4 is 100% byte-identical")
    ok(m.load_incomplete_items() == [], "resumed TeraBox item auto-removed from incomplete.json")

    # 4. Android tmedia_android.py TeraBox parity (inspect + save cookie + download + resume)
    import tmedia_android as ta2
    and_tb = WORK / "and-tb"
    and_tb.mkdir(exist_ok=True)
    ta2.HOME_DIR = and_tb
    ta2.CONFIG_DIR = and_tb / ".config" / "tmedia"
    ta2.CONFIG_FILE = ta2.CONFIG_DIR / "config.json"
    ta2.SESSION_FILE = ta2.CONFIG_DIR / "session.session"
    ta2.INCOMPLETE_FILE = ta2.CONFIG_DIR / "incomplete.json"
    ta2.STAGING_DIR = and_tb / "staging"

    insp_nocookie = json.loads(ta2.inspect_url(f"{tb_base}/sharing/link?surl=LIVE999", "auto"))
    ok(insp_nocookie["ok"] and insp_nocookie["kind"] == "terabox" and insp_nocookie["needs_cookie"] and insp_nocookie["has_preview"],
       "Android inspect_url detects TeraBox folder file, needs_cookie & preview availability")
    ta2.save_terabox_cookie("VALID_TB_COOKIE")
    insp_cookie = json.loads(ta2.inspect_url(f"{tb_base}/sharing/link?surl=LIVE999", "auto"))
    ok(insp_cookie["ok"] and not insp_cookie["needs_cookie"] and insp_cookie["terabox_files"][0]["has_dlink"],
       "Android inspect_url unlocks full TeraBox dlink once ndus cookie is saved")
    dl_and_tb = json.loads(ta2.execute_download(f"{tb_base}/sharing/link?surl=LIVE999", "terabox", format_id="200457999779179"))
    ok(dl_and_tb["ok"] and Path(dl_and_tb["file_path"]).read_bytes() == TB_FULL_BYTES,
       "Android execute_download downloads full TeraBox file byte-for-byte")
    ta2.remove_incomplete(dl_and_tb["job_id"], delete_files=True)
finally:
    m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = old_cfg_tb
    tb_srv.shutdown()
    tb_srv.server_close()

# ---------------------------------------------------------------------------
print("I) Native MEGA.nz / MEGA.co.nz Engine (AES-128-CTR + Folders + Aligned Resume + Android)")

import base64
import struct
import pyaes as _pyaes_mod

ok(m.is_mega_url("https://mega.nz/file/Cf5TxCqb#wBOaI8Ht6ftEOsZ0C0PEJQBSEcKIaTxKWMkgj1Ewj7E"),
   "detects modern mega.nz/file URL")
ok(m.is_mega_url("https://mega.co.nz/#!Cf5TxCqb!wBOaI8Ht6ftEOsZ0C0PEJQBSEcKIaTxKWMkgj1Ewj7E"),
   "detects legacy mega.co.nz/#! URL")
ok(m.is_mega_url("https://mega.nz/folder/AbCd1234#0123456789abcdefABCDEF/file/Node9999"),
   "detects mega.nz/folder/.../file/... URL")

p_mod = m._mega_parse_url("https://mega.nz/file/Cf5TxCqb#wBOaI8Ht6ftEOsZ0C0PEJQBSEcKIaTxKWMkgj1Ewj7E")
p_leg = m._mega_parse_url("https://mega.co.nz/#!Cf5TxCqb!wBOaI8Ht6ftEOsZ0C0PEJQBSEcKIaTxKWMkgj1Ewj7E")
p_fld = m._mega_parse_url("https://mega.nz/folder/FoldId12#FoldKey1234567890ABcdef/file/SubNode1")
ok(p_mod == {"kind": "file", "id": "Cf5TxCqb", "key": "wBOaI8Ht6ftEOsZ0C0PEJQBSEcKIaTxKWMkgj1Ewj7E", "node_id": None}
   and p_mod == p_leg, "modern & legacy MEGA file URL parsing match")
ok(p_fld == {"kind": "folder_file", "id": "FoldId12", "key": "FoldKey1234567890ABcdef", "node_id": "SubNode1"},
   "MEGA folder sub-file URL parsing exact")


def _b64u_enc(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).decode("ascii").rstrip("=")


def _aes_ecb_enc(key: bytes, data: bytes) -> bytes:
    ecb = _pyaes_mod.AESModeOfOperationECB(key)
    return b"".join(ecb.encrypt(data[i:i + 16]) for i in range(0, len(data), 16))


def _aes_cbc_enc(key: bytes, data: bytes) -> bytes:
    pad = (16 - (len(data) % 16)) % 16
    raw = data + (b"\x00" * pad)
    cbc = _pyaes_mod.AESModeOfOperationCBC(key, iv=b"\x00" * 16)
    return b"".join(cbc.encrypt(raw[i:i + 16]) for i in range(0, len(raw), 16))


def _aes_ctr_enc(key: bytes, iv_prefix: bytes, data: bytes) -> bytes:
    init = int.from_bytes(iv_prefix + b"\x00" * 8, "big")
    return _pyaes_mod.AESModeOfOperationCTR(key, counter=_pyaes_mod.Counter(initial_value=init)).encrypt(data)


MEGA_RAW_KEY = bytes((i * 19 + 7) % 256 for i in range(32))
MEGA_KEY_B64 = _b64u_enc(MEGA_RAW_KEY)
MEGA_AES_KEY, MEGA_IV_PREF, _ = m._mega_unpack_file_key(MEGA_RAW_KEY)
MEGA_PLAIN = bytes((i * 47 + 3) % 256 for i in range(512_345))
MEGA_ENC = _aes_ctr_enc(MEGA_AES_KEY, MEGA_IV_PREF, MEGA_PLAIN)
MEGA_AT = _b64u_enc(_aes_cbc_enc(MEGA_AES_KEY, b'MEGA{"n":"PhoenixOSInstaller_test.iso"}'))

# Folder fixture
FLD_MASTER_KEY = bytes((i * 23 + 11) % 256 for i in range(16))
FLD_MASTER_B64 = _b64u_enc(FLD_MASTER_KEY)
FLD_SUB_KEY = bytes((i * 31 + 5) % 256 for i in range(16))
FLD_FILE2_RAW_KEY = bytes((i * 41 + 9) % 256 for i in range(32))
FLD_FILE2_AES, FLD_FILE2_IV, _ = m._mega_unpack_file_key(FLD_FILE2_RAW_KEY)
FLD_FILE2_PLAIN = b"MEGA_FOLDER_ALPHA_" * 1500
FLD_FILE2_ENC = _aes_ctr_enc(FLD_FILE2_AES, FLD_FILE2_IV, FLD_FILE2_PLAIN)

mega_ranges = []
mega_drop = {"drop": True, "quota_509": False}


class MockMegaHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_POST(self):
        cl = int(self.headers.get("Content-Length") or "0")
        body = json.loads(self.rfile.read(cl).decode("utf-8"))
        cmd = body[0]
        if cmd.get("a") == "g" and cmd.get("p") == "MISSING9":
            out = [-9]
        elif cmd.get("a") == "g" and cmd.get("p") == "MegaFile1":
            out = [{"s": len(MEGA_ENC), "at": MEGA_AT, "g": f"{mega_base}/dl/MegaFile1"}]
        elif cmd.get("a") == "g" and cmd.get("n") == "FldFileNode":
            out = [{"s": len(FLD_FILE2_ENC), "g": f"{mega_base}/dl/FldFileNode"}]
        elif cmd.get("a") == "f":
            out = [{
                "f": [
                    {
                        "h": "RootSub1", "p": "", "t": 1,
                        "k": "owner:" + _b64u_enc(_aes_ecb_enc(FLD_MASTER_KEY, FLD_SUB_KEY)),
                        "a": _b64u_enc(_aes_cbc_enc(FLD_SUB_KEY, b'MEGA{"n":"ISO_Folder"}')),
                    },
                    {
                        "h": "FldFileNode", "p": "RootSub1", "t": 0, "s": len(FLD_FILE2_PLAIN),
                        "k": "owner:" + _b64u_enc(_aes_ecb_enc(FLD_MASTER_KEY, FLD_FILE2_RAW_KEY)),
                        "a": _b64u_enc(_aes_cbc_enc(FLD_FILE2_AES, b'MEGA{"n":"alpha_item.bin"}')),
                    },
                ]
            }]
        else:
            out = [-2]
        raw_json = json.dumps(out).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw_json)))
        self.end_headers()
        self.wfile.write(raw_json)

    def do_GET(self):
        if mega_drop["quota_509"]:
            self.send_response(509)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        payload = FLD_FILE2_ENC if self.path.endswith("/FldFileNode") else MEGA_ENC
        rng = self.headers.get("Range") or ""
        if rng.startswith("bytes="):
            mega_ranges.append(rng)
            s_str = rng[6:].split("-")[0]
            start = int(s_str or "0")
            chunk = payload[start:]
            self.send_response(206)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Range", f"bytes {start}-{len(payload)-1}/{len(payload)}")
            self.send_header("Content-Length", str(len(chunk)))
            self.end_headers()
            self.wfile.write(chunk)
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        if self.path.endswith("/MegaFile1") and mega_drop["drop"]:
            mega_drop["drop"] = False
            # Drop at UNALIGNED offset 123,451 (not a multiple of 16) to test 16-byte CTR seek alignment!
            self.wfile.write(payload[:123_451])
            self.wfile.flush()
            return
        self.wfile.write(payload)


mega_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockMegaHandler)
mega_base = f"http://127.0.0.1:{mega_srv.server_port}"
threading.Thread(target=mega_srv.serve_forever, daemon=True).start()

old_mega_endpoints = m._MEGA_API_ENDPOINTS
m._MEGA_API_ENDPOINTS = (f"{mega_base}/cs",)
mega_cfg = WORK / "mega-cfg"
mega_cfg.mkdir(exist_ok=True)
old_cfg_mega = (m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE)
m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = mega_cfg, mega_cfg / "config.json", mega_cfg / "session.session"
(DOWNLOADS / "PhoenixOSInstaller_test.iso").unlink(missing_ok=True)
(DOWNLOADS / "alpha_item.bin").unlink(missing_ok=True)

try:
    # 1. Missing file returns crisp errno -9 error (never yt-dlp Unsupported URL)
    try:
        run(m.web_download_once(f"https://mega.nz/file/MISSING9#{MEGA_KEY_B64}", opts(interactive=False), Reporter()))
        raise AssertionError("expected MEGA -9 error")
    except m.TMediaError as exc:
        ok("-9" in str(exc) and "not found" in str(exc).lower(), "deleted MEGA link raises crisp -9 diagnostic")

    # 2. Bad #KEY returns crisp invalid key error
    bad_key = _b64u_enc(bytes(32))
    try:
        run(m.web_download_once(f"https://mega.nz/file/MegaFile1#{bad_key}", opts(interactive=False), Reporter()))
        raise AssertionError("expected bad MEGA key error")
    except m.TMediaError as exc:
        ok("decryption key" in str(exc).lower(), "wrong MEGA #key fails fast with explicit decryption-key error")

    # 3. Single MEGA file: unaligned mid-stream drop at 123,451 bytes -> aligned 16-byte CTR Range resume at 123,440!
    mega_opts = opts(interactive=False)
    r_m1 = run(m.process_web_link(f"https://mega.nz/file/MegaFile1#{MEGA_KEY_B64}", mega_opts, Reporter()))
    ok(r_m1 == "failed", "interrupted MEGA transfer reports failure cleanly")
    m_inc = m.load_incomplete_items()
    ok(len(m_inc) == 1 and m_inc[0]["downloaded_bytes"] == 123_451 and m_inc[0]["kind"] == "mega_http",
       "MEGA crash saved exact unaligned 123,451 bytes & mega_http metadata")

    # Check HTTP 509 quota error preserves incomplete item cleanly with exact quota reason
    mega_drop["quota_509"] = True
    res_509 = run(m.resume_incomplete_entry(m_inc[0], mega_opts, Reporter()))
    m_inc_after_509 = m.load_incomplete_items()
    ok(res_509 == "failed" and len(m_inc_after_509) == 1
       and "509" in m_inc_after_509[0]["reason"] and "quota" in m_inc_after_509[0]["reason"].lower(),
       "MEGA HTTP 509 quota error mapped cleanly and preserved incomplete entry")
    mega_drop["quota_509"] = False

    run(m.resume_all_incomplete(mega_opts))
    ok(any(r == "bytes=123440-" for r in mega_ranges), f"MEGA resume re-aligned to 16-byte block 123440 ({mega_ranges})")
    ok((DOWNLOADS / "PhoenixOSInstaller_test.iso").read_bytes() == MEGA_PLAIN,
       "resumed & AES-128-CTR decrypted MEGA file is 100% byte-identical across unaligned crash")
    ok(m.load_incomplete_items() == [], "completed MEGA transfer auto-removed from incomplete.json")

    # 4. MEGA shared folder (subfolder ECB + CBC + CTR file decrypt)
    r_fld = run(m.web_download_once(f"https://mega.nz/folder/MegaFld1#{FLD_MASTER_B64}", mega_opts, Reporter()))
    ok(r_fld == "downloaded" and (DOWNLOADS / "alpha_item.bin").read_bytes() == FLD_FILE2_PLAIN,
       "MEGA folder traversal decrypts subfolder + file key (ECB) + attributes (CBC) + stream (CTR) byte-for-byte")

    # 5. Android tmedia_android.py MEGA parity
    import tmedia_android as ta3
    old_and_ep = ta3._MEGA_API_ENDPOINTS
    ta3._MEGA_API_ENDPOINTS = (f"{mega_base}/cs",)
    and_mg = WORK / "and-mg"
    and_mg.mkdir(exist_ok=True)
    ta3.HOME_DIR = and_mg
    ta3.CONFIG_DIR = and_mg / ".config" / "tmedia"
    ta3.CONFIG_FILE = ta3.CONFIG_DIR / "config.json"
    ta3.SESSION_FILE = ta3.CONFIG_DIR / "session.session"
    ta3.INCOMPLETE_FILE = ta3.CONFIG_DIR / "incomplete.json"
    ta3.STAGING_DIR = and_mg / "staging"
    try:
        insp_mg = json.loads(ta3.inspect_url(f"https://mega.nz/file/MegaFile1#{MEGA_KEY_B64}", "auto"))
        ok(insp_mg["ok"] and insp_mg["kind"] == "direct_file" and insp_mg["filename"] == "PhoenixOSInstaller_test.iso"
           and insp_mg["size_bytes"] == len(MEGA_PLAIN), "Android inspect_url decrypts MEGA filename & exact size")
        insp_mf = json.loads(ta3.inspect_url(f"https://mega.nz/folder/MegaFld1#{FLD_MASTER_B64}", "auto"))
        ok(insp_mf["ok"] and insp_mf["kind"] == "direct_file" and insp_mf["filename"] == "alpha_item.bin",
           "Android inspect_url resolves single-item MEGA folder cleanly")
        dl_mg = json.loads(ta3.execute_download(f"https://mega.nz/file/MegaFile1#{MEGA_KEY_B64}", "direct_file"))
        ok(dl_mg["ok"] and Path(dl_mg["file_path"]).read_bytes() == MEGA_PLAIN,
           "Android execute_download decrypts MEGA AES-128-CTR stream byte-for-byte")
        ta3.remove_incomplete(dl_mg["job_id"], delete_files=True)
    finally:
        ta3._MEGA_API_ENDPOINTS = old_and_ep
finally:
    m._MEGA_API_ENDPOINTS = old_mega_endpoints
    m.CONFIG_DIR, m.CONFIG_FILE, m.SESSION_FILE = old_cfg_mega
    mega_srv.shutdown()
    mega_srv.server_close()

print("\n*** V1.5.0 FULL REGRESSION + UNIVERSAL WEB + TERABOX + MEGA + INCOMPLETE RESUME PASSED ***")
