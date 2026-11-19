#!/usr/bin/env python3
"""
Offline test suite for tmedia v1.3.0 (single-account deep link & media detection).
No Telegram account or network is needed: Telethon clients are faked locally.
Run with:  python3 tests/test_v13.py
"""
from __future__ import annotations

import asyncio
import importlib.util
import io
import json
import os
import sqlite3
import sys
import tarfile
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src" / "tmedia.py"
WORK = Path(tempfile.mkdtemp(prefix="tmedia-v13-"))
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
    def __init__(self):
        self.lines = []

    def say(self, text, style=None):
        self.lines.append(text)

    def info(self, panel):
        pass

    def new_file(self, name, size):
        return object()

    def reset(self, task):
        pass

    def update(self, task, value):
        pass

    def finish_file(self, task):
        pass


def opts(**overrides):
    base = dict(
        output=DOWNLOADS, workers=1, parallel=False, jobs=1,
        overwrite=True, skip_existing=False, interactive=False,
    )
    base.update(overrides)
    return m.Options(**base)


# ---------------------------------------------------------------------------
print("A) version, pure single-account CLI, rich link normalization, clean errors")
ok(m.__version__ == "1.4.1", "version is 1.4.1")

parser = m.build_parser()
opt_names = {opt for action in parser._actions for opt in action.option_strings}
ok("-t" in opt_names and "--text" in opt_names and "--text-format" in opt_names, "text download flags present")
for removed in ("--login-account", "--add-account", "--list-accounts", "--account", "--single-account"):
    ok(removed not in opt_names, f"no multi-account flag {removed}")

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


# 1) Cold-cache GetChannels([InputChannel(id, 0)])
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


# 2) Custom Dialog Folder (GetDialogFiltersRequest) peer access_hash recovery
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


# 3) Archived dialog (folder=1) recovery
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


# 4) Saved / monoforum dialogs recovery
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


# 5) Saved Messages ('me') forwarded post recovery even when NOT a channel member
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


# 6) Left-channel vs non-member clean single-account diagnostics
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


# 7) Linked discussion group ?comment= + grouped_id album anchor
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
print("E) text-only mode: exact formatting preservation + context-aware naming (v1.4)")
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
ok("**bold *italic***" in formatted, "nested bold+italic uses CommonMark *italic* and closes cleanly around emojis")
ok("> Quote line 1\n> Quote line 2" in formatted, "multi-line blockquote preserved")
ok("```bash\nsudo ufw enable\n```" in formatted, "fenced code block + language preserved")
ok("[Official docs](https://ubuntu.com/docs)" in formatted, "embedded hyperlink preserved")

# Context filename checks (default .md!)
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


# End-to-end save via download_once with text_only=True + interactive fallback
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
ok(saved_md.is_file(), "context-named .md file created by default")
ok(saved_md.read_text(encoding="utf-8") == formatted + "\n", "saved .md matches exact formatted Markdown")
ok(int(saved_md.stat().st_mtime) == int(STAMP_TXT.timestamp()), "message timestamp restored as mtime")

# --text-format txt and plain
res_txt_fmt = run(m.download_once(TextMsgClient(msg_obj), text_link, opts(text_only=True, text_format="txt"), rep_txt))
saved_txt = DOWNLOADS / "Ubuntu Server Hardening Checklist.txt"
ok(res_txt_fmt == "downloaded" and saved_txt.is_file(), "--text-format txt writes .txt")
saved_txt.unlink()
res_plain = run(m.download_once(TextMsgClient(msg_obj), text_link, opts(text_only=True, text_format="plain"), rep_txt))
ok(res_plain == "downloaded" and saved_txt.read_text(encoding="utf-8") == raw_post + "\n", "--text-format plain writes verbatim raw_text")

# Non-interactive media mode rejects text-only with helpful -t / Menu [3] hint
try:
    run(m.download_once(TextMsgClient(msg_obj), text_link, opts(text_only=False, interactive=False), rep_txt))
    raise AssertionError("expected TMediaError hint")
except m.TMediaError as exc:
    ok("--text" in str(exc) and "Menu [3]" in str(exc), "clear -t / Menu [3] tip on text-only post in media mode")

# Interactive media mode prompts and saves .md when confirmed
saved_md.unlink()
orig_confirm = m.Confirm.ask
m.Confirm.ask = lambda *a, **kw: True
try:
    res_interactive = run(
        m.download_once(TextMsgClient(msg_obj), text_link, opts(text_only=False, interactive=True), rep_txt)
    )
    ok(res_interactive == "downloaded" and saved_md.is_file(), "interactive media mode saves .md when user confirms")
finally:
    m.Confirm.ask = orig_confirm

# Main Menu option [3] dispatches text_only_mode
menu_calls = []
orig_text_mode, orig_prompt = m.text_only_mode, m.Prompt.ask
async def fake_text_mode(client, options):
    menu_calls.append("text_only")
answers_m = iter(["3", "0"])
m.text_only_mode = fake_text_mode
m.Prompt.ask = lambda *a, **kw: next(answers_m)
try:
    run(m.menu_loop(TextMsgClient(msg_obj), opts()))
    ok(menu_calls == ["text_only"], "Main Menu [3] dispatches text_only_mode")
finally:
    m.text_only_mode, m.Prompt.ask = orig_text_mode, orig_prompt

print("\n*** V1.4 SINGLE-ACCOUNT + TEXT-ONLY TEST SUITE PASSED ***")
