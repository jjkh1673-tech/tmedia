# tmedia Direct Installers & Downloads (`v1.5.0`)

Prefer zero terminal commands? Download and install directly for your platform:

| Platform | Package / Architecture | Download | Notes |
|---|---|---|---|
| **Android (64-bit)** *(Modern phones 2017+)* | Native Studio App (`.apk`, `arm64-v8a`) | [Download `tmedia-1.5.0-android-arm64-v8a.apk`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-arm64-v8a.apk) | Full native UI, 5 visual themes, Telegram MTProto + Web MP4/MP3/PDF + FFmpegKit, zero Termux needed |
| **Android (32-bit)** *(Older/budget devices)* | Native Studio App (`.apk`, `armeabi-v7a`) | [Download `tmedia-1.5.0-android-armeabi-v7a.apk`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-armeabi-v7a.apk) | Identical features & UI compiled for 32-bit ARM (`armeabi-v7a`) |
| **Windows (64-bit)** | MSI CLI Installer (`.msi`) | [Download `tmedia-1.5.0-windows-x64.msi`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-windows-x64.msi) | Standalone `tmedia.exe` CLI + `ffmpeg` + Start Menu shortcut + system `PATH` |
| **Linux (Debian/Ubuntu/BackBox)** | `.deb` CLI Package (`all`) | [Download `tmedia_1.5.0_all.deb`](./tmedia_1.5.0_all.deb) · [Release Mirror](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia_1.5.0_all.deb) | Installs `tmedia` CLI (`/usr/bin/tmedia`), PEP-668 isolated venv, desktop launcher |

All checksums (`SHA256SUMS.txt`) and builds are published automatically via GitHub Actions on the [Releases page](https://github.com/jjkh1673-tech/tmedia/releases/latest).

## Optional CLI Helper Scripts (in this folder)

- `setup_termux.sh` — CLI install script for Termux on Android.
- `setup_windows.ps1` — PowerShell virtual-environment installer for Windows.
