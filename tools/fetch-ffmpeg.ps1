<#
.SYNOPSIS
    Fetch and verify the pinned FFmpeg build into third_party/ffmpeg/.

.DESCRIPTION
    docs/spec/10-phase-1.md section 4 requires FFmpeg to be pinned and vendored, and
    forbids building against a system FFmpeg. This script is how that happens: it
    downloads exactly the archive named in third_party/ffmpeg/pin.json, refuses to
    proceed on a SHA-256 mismatch, and lays out bin/ lib/ include/ under
    third_party/ffmpeg/.

    Headers are committed to the repo so the rule in docs/spec/06-agent-guardrails.md
    section 2.5 -- never write a libav call without grepping the vendored headers for
    the symbol -- works with no network access. Re-running this script refreshes them,
    so changing the pin shows up as a header diff in review. That is deliberate.

    Binaries (bin/, lib/) are gitignored: 178 MB does not belong in git.

.PARAMETER Force
    Re-download and re-extract even when the expected version is already installed.

.PARAMETER KeepArchive
    Leave the downloaded .zip in place instead of deleting it after extraction.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools/fetch-ffmpeg.ps1
#>
[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$KeepArchive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot   = Split-Path -Parent $PSScriptRoot
$FFmpegDir  = Join-Path $RepoRoot 'third_party\ffmpeg'
$PinPath    = Join-Path $FFmpegDir 'pin.json'

if (-not (Test-Path $PinPath)) {
    throw "Pin file not found at $PinPath. This script cannot guess a version -- see third_party/ffmpeg/PINNED.md."
}

$pin = Get-Content $PinPath -Raw | ConvertFrom-Json

Write-Host ""
Write-Host "adapt-av :: fetch pinned FFmpeg" -ForegroundColor Cyan
Write-Host "  version : $($pin.version)"
Write-Host "  source  : $($pin.source) @ $($pin.tag)"
Write-Host "  target  : $FFmpegDir"
Write-Host ""

# --- already installed? ------------------------------------------------------
$ffmpegExe = Join-Path $FFmpegDir 'bin\ffmpeg.exe'
if ((Test-Path $ffmpegExe) -and (-not $Force)) {
    $installed = (& $ffmpegExe -hide_banner -version 2>&1 | Select-Object -First 1)
    if ($installed -match [regex]::Escape($pin.version)) {
        Write-Host "Already installed: $installed" -ForegroundColor Green
        Write-Host "Use -Force to re-fetch."
        exit 0
    }
    Write-Host "Installed build does not match the pin -- replacing." -ForegroundColor Yellow
    Write-Host "  found: $installed"
}

# --- download ----------------------------------------------------------------
$archive = Join-Path $env:TEMP ("adapt-av-ffmpeg-" + $pin.version + ".zip")

if ((Test-Path $archive) -and (-not $Force)) {
    Write-Host "Reusing cached archive $archive"
} else {
    Write-Host "Downloading $($pin.url)"
    # Invoke-WebRequest's progress bar makes large downloads dramatically slower on 5.1.
    $prevProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $pin.url -OutFile $archive -UseBasicParsing
    } finally {
        $ProgressPreference = $prevProgress
    }
}

# --- verify ------------------------------------------------------------------
$actualSize = (Get-Item $archive).Length
$actualHash = (Get-FileHash -Path $archive -Algorithm SHA256).Hash.ToLowerInvariant()
$expected   = $pin.sha256.ToLowerInvariant()

Write-Host "  size    : $actualSize bytes (expected $($pin.size_bytes))"
Write-Host "  sha256  : $actualHash"

if ($actualHash -ne $expected) {
    Remove-Item $archive -Force -ErrorAction SilentlyContinue
    throw @"
SHA-256 MISMATCH -- refusing to install.

  expected $expected
  actual   $actualHash

The archive was deleted. Either the upstream asset was replaced (BtbN rebuilds
tags), or the download was corrupted, or something is wrong. Do not 'fix' this by
editing pin.json to match what arrived: re-pin deliberately, record why in
third_party/ffmpeg/PINNED.md, and re-run tools/verify-ffv1-vulkan.ps1 afterwards
because the encoder's behaviour is build-specific.
"@
}
Write-Host "  hash OK" -ForegroundColor Green

# --- extract -----------------------------------------------------------------
$staging = Join-Path $env:TEMP ("adapt-av-ffmpeg-extract-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $staging -Force | Out-Null

try {
    Write-Host "Extracting..."
    Expand-Archive -Path $archive -DestinationPath $staging -Force

    # The archive holds a single top-level directory.
    $roots = @(Get-ChildItem -Path $staging -Directory)
    if ($roots.Count -ne 1) {
        throw "Expected exactly one top-level directory in the archive, found $($roots.Count)."
    }
    $src = $roots[0].FullName

    foreach ($sub in @('bin', 'lib', 'include')) {
        $from = Join-Path $src $sub
        if (-not (Test-Path $from)) {
            throw "Archive is missing '$sub/'. This must be a *-shared build: the capture path links libav directly (D1) and needs headers and import libraries, not just executables."
        }
        $to = Join-Path $FFmpegDir $sub
        if (Test-Path $to) { Remove-Item $to -Recurse -Force }
        Move-Item -Path $from -Destination $to
        Write-Host "  installed $sub/"
    }

    $licence = Join-Path $src 'LICENSE.txt'
    if (Test-Path $licence) { Copy-Item $licence (Join-Path $FFmpegDir 'LICENSE.txt') -Force }
} finally {
    Remove-Item $staging -Recurse -Force -ErrorAction SilentlyContinue
    if (-not $KeepArchive) { Remove-Item $archive -Force -ErrorAction SilentlyContinue }
}

# --- post-install assertions -------------------------------------------------
# A build that installs but lacks the encoders we depend on is worse than no build:
# it fails later, further from the cause.
Write-Host ""
Write-Host "Verifying the installed build..."

$versionLine = (& $ffmpegExe -hide_banner -version 2>&1 | Select-Object -First 1)
if ($versionLine -notmatch [regex]::Escape($pin.version)) {
    throw "Installed build reports '$versionLine', which does not contain the pinned version '$($pin.version)'."
}
Write-Host "  $versionLine" -ForegroundColor Green

$encoders = (& $ffmpegExe -hide_banner -encoders 2>&1) -join "`n"
foreach ($enc in $pin.required_encoders) {
    if ($encoders -notmatch ("(?m)^\s*\S+\s+" + [regex]::Escape($enc) + "\s")) {
        throw "Pinned build does not provide the '$enc' encoder. Check the configure flags on this build, or use tools/build-ffmpeg.ps1."
    }
    Write-Host "  encoder $enc present" -ForegroundColor Green
}

$hwaccels = (& $ffmpegExe -hide_banner -hwaccels 2>&1) -join "`n"
foreach ($hw in $pin.required_hwaccels) {
    if ($hwaccels -notmatch ("(?m)^\s*" + [regex]::Escape($hw) + "\s*$")) {
        throw "Pinned build does not provide the '$hw' hwaccel."
    }
    Write-Host "  hwaccel $hw present" -ForegroundColor Green
}

Write-Host ""
Write-Host "FFmpeg installed to $FFmpegDir" -ForegroundColor Cyan
Write-Host ""
Write-Host "The encoder being *present* is not the same as it *working*." -ForegroundColor Yellow
Write-Host "Run tools/verify-ffv1-vulkan.ps1 next -- on this hardware, with this driver."
Write-Host ""
