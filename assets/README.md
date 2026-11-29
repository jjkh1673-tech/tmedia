# tmedia Installers & Platform Assets (`v1.5.0`)

Pre-built platform packages and automated setup scripts for `tmedia`. Every release binary is compiled cleanly in CI with checksums published in [`SHA256SUMS.txt`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/SHA256SUMS.txt).

## Direct Downloads

| Platform | Artifact | Scope | Link |
|---|---|---|---|
| **Android (64-bit)** | `tmedia-1.5.0-android-arm64-v8a.apk` | Native Studio app (2017+ devices) | [Download APK (`arm64-v8a`)](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-arm64-v8a.apk) |
| **Android (32-bit)** | `tmedia-1.5.0-android-armeabi-v7a.apk` | Native Studio app (legacy 32-bit devices) | [Download APK (`armeabi-v7a`)](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-android-armeabi-v7a.apk) |
| **Windows (x64)** | `tmedia-1.5.0-windows-x64.msi` | Standalone `tmedia.exe` CLI + `ffmpeg` + `PATH` | [Download MSI (`x64`)](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia-1.5.0-windows-x64.msi) |
| **Linux (Debian / Ubuntu / BackBox)** | `tmedia_1.5.0_all.deb` | System `tmedia` CLI (`/usr/bin/tmedia`) | [Local `.deb`](./tmedia_1.5.0_all.deb) · [Release `.deb`](https://github.com/jjkh1673-tech/tmedia/releases/latest/download/tmedia_1.5.0_all.deb) |

## Included Setup Scripts

- [`setup_termux.sh`](./setup_termux.sh) — Installs the CLI into `$HOME/.tmedia/venv` on Termux with shared storage mapping.
- [`setup_windows.ps1`](./setup_windows.ps1) — Alternative PowerShell virtual-environment installer under `%LOCALAPPDATA%\tmedia`.
