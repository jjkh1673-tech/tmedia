#!/usr/bin/env bash
# =============================================================================
#  build_deb.sh -- Build tmedia_<version>_all.deb for Ubuntu / BackBox / Debian
#
#  Installs the exact CLI-based tmedia tool cleanly via apt / double-click:
#    - /opt/tmedia/tmedia.py
#    - /usr/bin/tmedia
#    - /usr/share/applications/tmedia.desktop (Terminal=true launcher)
#    - postinst provisions /opt/tmedia/venv (Telethon, rich, yt-dlp, cryptg)
#    - NEVER touches ~/.config/tmedia user credentials or sessions
# =============================================================================
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="${1:-$ROOT/dist}"
SRC_PY="$ROOT/src/tmedia.py"

[[ -f "$SRC_PY" ]] || { printf '[!] Missing %s\n' "$SRC_PY" >&2; exit 1; }
command -v dpkg-deb >/dev/null 2>&1 || { printf '[!] dpkg-deb is required.\n' >&2; exit 1; }

VERSION="$(python3 -c 'import re, pathlib; m=re.search(r"^__version__\s*=\s*\"([^\"]+)\"", pathlib.Path(r"'"$SRC_PY"'").read_text(), re.M); print(m.group(1))')"
PKG_NAME="tmedia_${VERSION}_all.deb"
STAGE="$(mktemp -d /tmp/tmedia-deb-stage.XXXXXXXX)"
chmod 0755 "$STAGE"
trap 'rm -rf -- "$STAGE"' EXIT

mkdir -p \
    "$STAGE/DEBIAN" \
    "$STAGE/opt/tmedia" \
    "$STAGE/usr/bin" \
    "$STAGE/usr/share/applications" \
    "$STAGE/usr/share/icons/hicolor/scalable/apps" \
    "$STAGE/usr/share/doc/tmedia"

cp -- "$SRC_PY" "$STAGE/opt/tmedia/tmedia.py"
chmod 0644 "$STAGE/opt/tmedia/tmedia.py"

cp -- "$ROOT/packaging/linux/tmedia.svg" "$STAGE/usr/share/icons/hicolor/scalable/apps/tmedia.svg"
chmod 0644 "$STAGE/usr/share/icons/hicolor/scalable/apps/tmedia.svg"

cp -- "$ROOT/README.md" "$ROOT/CHANGELOG.md" "$ROOT/LICENSE" "$STAGE/usr/share/doc/tmedia/"
chmod 0644 "$STAGE/usr/share/doc/tmedia/"*

cat > "$STAGE/usr/bin/tmedia" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
VENV="/opt/tmedia/venv"
APP="/opt/tmedia/tmedia.py"
if [[ ! -x "$VENV/bin/python" || ! -f "$APP" ]]; then
    printf '[!] Error: tmedia environment incomplete. Reinstall the tmedia .deb package.\n' >&2
    exit 1
fi
# shellcheck disable=SC1091
source "$VENV/bin/activate" 2>/dev/null || true
exec "$VENV/bin/python" "$APP" "$@"
EOF
chmod 0755 "$STAGE/usr/bin/tmedia"

cat > "$STAGE/usr/share/applications/tmedia.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Version=1.0
Name=tmedia
GenericName=Telegram & Web Media Downloader
Comment=Download Telegram media, text (.md), and any website video/audio/PDF from the terminal
Exec=tmedia
Icon=tmedia
Terminal=true
Categories=Network;Utility;ConsoleOnly;
Keywords=telegram;telethon;youtube;downloader;cli;
EOF
chmod 0644 "$STAGE/usr/share/applications/tmedia.desktop"

INSTALLED_KB="$(du -sk "$STAGE/opt" "$STAGE/usr" | awk '{s+=$1} END {print s + 512}')"

cat > "$STAGE/DEBIAN/control" <<EOF
Package: tmedia
Version: ${VERSION}
Section: net
Priority: optional
Architecture: all
Installed-Size: ${INSTALLED_KB}
Maintainer: tmedia contributors <noreply@users.noreply.github.com>
Homepage: https://github.com/jjkh1673-tech/tmedia
Depends: python3 (>= 3.8), python3-venv, python3-pip
Recommends: ffmpeg, zenity
Description: Terminal Telegram media, formatted text (.md) & universal web downloader
 tmedia downloads Telegram public/private channel media over MTProto
 (keeping exact original bytes, filenames and metadata), formatted
 text-only Markdown notes, and videos/audio/PDFs/files from any website
 (with MP4 quality selection and MP3 audio extraction).
EOF

cat > "$STAGE/DEBIAN/postinst" <<'EOF'
#!/usr/bin/env bash
set -e
TM_PREFIX="/opt/tmedia"
TM_VENV="$TM_PREFIX/venv"

case "${1:-configure}" in
    configure)
        if [[ ! -x "$TM_VENV/bin/python" ]]; then
            python3 -m venv "$TM_VENV"
        fi
        PIP_DIR="$(mktemp -d /tmp/tmedia-deb-pip.XXXXXXXX)"
        trap 'rm -rf -- "$PIP_DIR"' EXIT
        if ! "$TM_VENV/bin/python" -c 'import telethon, rich, yt_dlp' >/dev/null 2>&1; then
            echo "[tmedia] Installing Python libraries (Telethon, rich, yt-dlp)..."
            env TMPDIR="$PIP_DIR" PIP_CACHE_DIR="$PIP_DIR/cache" \
                PIP_DISABLE_PIP_VERSION_CHECK=1 PYTHONDONTWRITEBYTECODE=1 \
                PIP_ROOT_USER_ACTION=ignore \
                "$TM_VENV/bin/python" -m pip install --quiet --no-input \
                --retries 3 --timeout 45 \
                "Telethon>=1.36,<2" "rich>=13,<15" "yt-dlp"
        fi
        env TMPDIR="$PIP_DIR" PIP_CACHE_DIR="$PIP_DIR/cache" \
            PIP_DISABLE_PIP_VERSION_CHECK=1 PYTHONDONTWRITEBYTECODE=1 \
            PIP_ROOT_USER_ACTION=ignore \
            "$TM_VENV/bin/python" -m pip install --quiet --no-input \
            --retries 2 --timeout 30 "cryptg>=0.4" >/dev/null 2>&1 || true
        env TMPDIR="$PIP_DIR" PIP_CACHE_DIR="$PIP_DIR/cache" \
            PIP_DISABLE_PIP_VERSION_CHECK=1 PYTHONDONTWRITEBYTECODE=1 \
            PIP_ROOT_USER_ACTION=ignore \
            "$TM_VENV/bin/python" -m pip install --quiet --no-input \
            --retries 2 --timeout 30 "pycryptodomex>=3.20" >/dev/null 2>&1 || true
        if command -v update-desktop-database >/dev/null 2>&1; then
            update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
        fi
        echo "[tmedia] Ready! Run 'tmedia' in any terminal (user config in ~/.config/tmedia untouched)."
        ;;
esac
exit 0
EOF
chmod 0755 "$STAGE/DEBIAN/postinst"

cat > "$STAGE/DEBIAN/prerm" <<'EOF'
#!/usr/bin/env bash
set -e
case "${1:-remove}" in
    remove|purge)
        rm -rf -- /opt/tmedia/venv /opt/tmedia/__pycache__
        ;;
esac
exit 0
EOF
chmod 0755 "$STAGE/DEBIAN/prerm"

cat > "$STAGE/DEBIAN/postrm" <<'EOF'
#!/usr/bin/env bash
set -e
case "${1:-remove}" in
    remove|purge)
        rmdir /opt/tmedia 2>/dev/null || true
        if command -v update-desktop-database >/dev/null 2>&1; then
            update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
        fi
        ;;
esac
exit 0
EOF
chmod 0755 "$STAGE/DEBIAN/postrm"

mkdir -p -- "$OUT_DIR"
dpkg-deb --root-owner-group --build "$STAGE" "$OUT_DIR/$PKG_NAME" >/dev/null
printf '[+] Built %s (%s)\n' "$OUT_DIR/$PKG_NAME" "$(du -h "$OUT_DIR/$PKG_NAME" | awk '{print $1}')"
