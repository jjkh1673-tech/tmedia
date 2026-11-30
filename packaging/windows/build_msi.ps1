#Requires -Version 5.1
<#
.SYNOPSIS
    Build the standalone Windows x64 MSI installer (tmedia-<ver>-windows-x64.msi).
    Bundles the exact CLI tmedia tool via PyInstaller (--console) + optional ffmpeg
    so Windows users never need to install Python or run pip manually.
#>
[CmdletBinding()]
param(
    [string]$OutDir = '',
    [switch]$SkipFfmpeg
)

$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot 'dist' }
$SrcPy = Join-Path $RepoRoot 'src\tmedia.py'

$versionMatch = Select-String -Path $SrcPy -Pattern '^__version__\s*=\s*"([^"]+)"'
if (-not $versionMatch) { throw "Could not detect __version__ in $SrcPy" }
$Version = $versionMatch.Matches[0].Groups[1].Value

$BuildWork = Join-Path ([System.IO.Path]::GetTempPath()) ("tmedia-msi-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
$PyDist = Join-Path $BuildWork 'pyinstaller-dist'
$StageDir = Join-Path $BuildWork 'stage'
New-Item -ItemType Directory -Force -Path $BuildWork, $PyDist, $StageDir, $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

try {
    Write-Host "[+] Installing build/runtime Python libraries..." -ForegroundColor Cyan
    python -m pip install --upgrade --quiet pip pyinstaller "Telethon>=1.36,<2" "rich>=13,<15" "yt-dlp" "cryptg>=0.4" "pycryptodomex>=3.20"

    Write-Host "[+] Compiling standalone CLI binary (tmedia.exe)..." -ForegroundColor Cyan
    python -m PyInstaller `
        --noconfirm `
        --clean `
        --onedir `
        --console `
        --name tmedia `
        --icon (Join-Path $PSScriptRoot 'tmedia.ico') `
        --distpath $PyDist `
        --workpath (Join-Path $BuildWork 'work') `
        --specpath $BuildWork `
        --collect-submodules yt_dlp `
        --collect-submodules rich `
        --collect-submodules telethon `
        --collect-submodules Cryptodome `
        --collect-all certifi `
        $SrcPy
    if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed" }

    Copy-Item -Path (Join-Path $PyDist 'tmedia\*') -Destination $StageDir -Recurse -Force

    if (-not $SkipFfmpeg) {
        Write-Host "[+] Bundling portable ffmpeg + ffprobe for MP3 & HD MP4..." -ForegroundColor Cyan
        $ffZip = Join-Path $BuildWork 'ffmpeg.zip'
        $ffExtract = Join-Path $BuildWork 'ffmpeg-extract'
        try {
            Invoke-WebRequest -Uri 'https://github.com/yt-dlp/FFmpeg-Builds/releases/latest/download/ffmpeg-master-latest-win64-gpl.zip' -OutFile $ffZip -UseBasicParsing
            Expand-Archive -Path $ffZip -DestinationPath $ffExtract -Force
            Get-ChildItem -Path $ffExtract -Recurse -Include 'ffmpeg.exe', 'ffprobe.exe' | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $StageDir $_.Name) -Force
            }
            Write-Host "    ffmpeg + ffprobe bundled." -ForegroundColor Green
        } catch {
            Write-Warning "Could not bundle ffmpeg.exe (optional): $_"
        }
    }

    Write-Host "[+] Building MSI installer with WiX Toolset..." -ForegroundColor Cyan
    $MsiOut = Join-Path $OutDir "tmedia-$Version-windows-x64.msi"
    Push-Location $PSScriptRoot
    try {
        wix build tmedia.wxs `
            -arch x64 `
            -ext WixToolset.UI.wixext `
            -d "AppVersion=$Version" `
            -d "StageDir=$StageDir" `
            -o $MsiOut
        if ($LASTEXITCODE -ne 0) { throw "wix build failed" }
    } finally {
        Pop-Location
    }

    Write-Host "[+] Smoke-checking compiled tmedia.exe..." -ForegroundColor Cyan
    & (Join-Path $StageDir 'tmedia.exe') --version
    if ($LASTEXITCODE -ne 0) { throw "tmedia.exe --version failed" }

    Write-Host "[+] Built MSI: $MsiOut" -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $BuildWork -Recurse -Force -ErrorAction SilentlyContinue
}
