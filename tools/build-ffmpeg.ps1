<#
.SYNOPSIS
    Build FFmpeg from source, with Vulkan compute-shader support, into third_party/ffmpeg/.

.DESCRIPTION
    The fallback to tools/fetch-ffmpeg.ps1. Reach for it when a prebuilt will not do:

      * The prebuilt lacks a configure flag you need. The BtbN 9.0 builds enable
        --enable-vulkan but NOT --enable-libshaderc or --enable-libglslang, so the
        Vulkan codecs there rely on whatever SPIR-V path the build baked in. Building
        with shaderc is the way to test whether that is implicated in a shader
        miscompile or crash.
      * You need to test an upstream fix that has not reached a release.
      * You need a build whose provenance you control end to end, which
        docs/spec/10-phase-1.md section 4 arguably wants regardless.

    Uses MSYS2's mingw64 environment, matching how the reference Windows builds are
    produced. Output is installed to third_party/ffmpeg/ with the same bin/ lib/
    include/ layout as the fetch path, so nothing downstream has to care which was used.

    IMPORTANT -- honesty about verification: the -CheckOnly path of this script has been
    run on the development machine. The full build has NOT been run here, because MSYS2
    was installed but bare (no toolchain) and the crash documented in
    docs/plan/findings/2026-08-21-ffv1-vulkan.md has a likelier cause -- a GPU driver
    dated 2024-08-13 against a 2026 compute encoder. Try the driver first. Treat the
    build path as reviewed but unproven until someone runs it.

.PARAMETER Ref
    FFmpeg git ref to build. Defaults to the release matching third_party/ffmpeg/pin.json.

.PARAMETER Msys2Root
    MSYS2 install root. Defaults to C:\msys64.

.PARAMETER Jobs
    Parallel make jobs. Defaults to the processor count.

.PARAMETER CheckOnly
    Validate the environment and print the plan; build nothing. Safe and fast.

.PARAMETER SkipDeps
    Do not run pacman. Use when the toolchain is already installed.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools/build-ffmpeg.ps1 -CheckOnly

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools/build-ffmpeg.ps1 -Ref n9.0.1
#>
[CmdletBinding()]
param(
    [string]$Ref,
    [string]$Msys2Root = 'C:\msys64',
    [int]$Jobs = 0,
    [switch]$CheckOnly,
    [switch]$SkipDeps
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot  = Split-Path -Parent $PSScriptRoot
$FFmpegDir = Join-Path $RepoRoot 'third_party\ffmpeg'
$PinPath   = Join-Path $FFmpegDir 'pin.json'

if (-not $Ref) {
    if (Test-Path $PinPath) {
        $pin = Get-Content $PinPath -Raw | ConvertFrom-Json
        $Ref = 'n' + $pin.release
    } else {
        $Ref = 'n9.0.1'
    }
}
if ($Jobs -le 0) { $Jobs = [Environment]::ProcessorCount }

# Packages needed in the mingw64 environment. shaderc and the Vulkan headers/loader
# are the ones that matter for this project; the rest is an ordinary FFmpeg build.
$MingwPackages = @(
    'mingw-w64-x86_64-toolchain',
    'mingw-w64-x86_64-nasm',
    'mingw-w64-x86_64-pkgconf',
    'mingw-w64-x86_64-shaderc',
    'mingw-w64-x86_64-vulkan-headers',
    'mingw-w64-x86_64-vulkan-loader',
    'mingw-w64-x86_64-spirv-tools',
    'mingw-w64-x86_64-x264',
    'mingw-w64-x86_64-x265'
)
$MsysPackages = @('git', 'make', 'diffutils', 'yasm', 'pkgconf')

# Configure flags. The Vulkan trio is the point of this script; the codec set is the
# minimum Phase 1 and the derivative worker need. Recorded verbatim into PINNED.md so
# the Station Qualification report can cite them (docs/spec/01-encoding-parameters.md
# section 6).
$ConfigureFlags = @(
    '--prefix=/local/ffmpeg-install',
    '--enable-shared',
    '--disable-static',
    '--enable-gpl',
    '--enable-version3',
    '--disable-debug',
    '--disable-doc',
    '--enable-vulkan',
    '--enable-libshaderc',
    '--enable-libx264',
    '--enable-libx265',
    '--enable-zlib'
)

$bashExe = Join-Path $Msys2Root 'usr\bin\bash.exe'

Write-Host ""
Write-Host "adapt-av :: build FFmpeg from source" -ForegroundColor Cyan
Write-Host "  ref     : $Ref"
Write-Host "  msys2   : $Msys2Root"
Write-Host "  jobs    : $Jobs"
Write-Host "  target  : $FFmpegDir"
Write-Host ""

# --- environment checks ------------------------------------------------------
$problems = @()

if (-not (Test-Path $bashExe)) {
    $problems += "MSYS2 not found at $Msys2Root (looked for usr\bin\bash.exe). Install from https://www.msys2.org/ or pass -Msys2Root."
} else {
    Write-Host "  MSYS2 bash found" -ForegroundColor Green
}

$drive = (Get-Item $RepoRoot).PSDrive
if ($drive.Free -lt 15GB) {
    $problems += "Only $([math]::Round($drive.Free/1GB,1)) GB free on $($drive.Name): -- a toolchain install plus an FFmpeg build wants ~15 GB."
} else {
    Write-Host "  disk space OK ($([math]::Round($drive.Free/1GB,1)) GB free)" -ForegroundColor Green
}

if (Test-Path $bashExe) {
    $missing = @()
    foreach ($p in ($MingwPackages + $MsysPackages)) {
        $probe = & $bashExe -lc "pacman -Q $p >/dev/null 2>&1 && echo yes || echo no"
        if ($probe -notmatch 'yes') { $missing += $p }
    }
    if ($missing.Count -eq 0) {
        Write-Host "  all $($MingwPackages.Count + $MsysPackages.Count) toolchain packages present" -ForegroundColor Green
    } elseif ($SkipDeps) {
        $problems += "-SkipDeps was passed but $($missing.Count) packages are missing: $($missing -join ', ')"
    } else {
        Write-Host "  $($missing.Count) packages will be installed by pacman:" -ForegroundColor Yellow
        foreach ($m in $missing) { Write-Host "      $m" -ForegroundColor DarkGray }
    }
}

if ($problems.Count -gt 0) {
    Write-Host ""
    Write-Host "Cannot build:" -ForegroundColor Red
    foreach ($p in $problems) { Write-Host "  - $p" -ForegroundColor Red }
    exit 1
}

Write-Host ""
Write-Host "  configure flags:"
foreach ($f in $ConfigureFlags) { Write-Host "      $f" -ForegroundColor DarkGray }
Write-Host ""

if ($CheckOnly) {
    Write-Host "-CheckOnly: environment validated, nothing built." -ForegroundColor Cyan
    Write-Host ""
    exit 0
}

# --- build -------------------------------------------------------------------
# One bash script rather than many round trips: the mingw64 environment has to be
# consistent across configure and make, and MSYS2 paths are easier to keep straight
# on the unix side of the fence.
$flags = ($ConfigureFlags -join ' ')
$mingwPkgs = ($MingwPackages -join ' ')
$msysPkgs  = ($MsysPackages -join ' ')
$depsLine = "pacman -S --needed --noconfirm $msysPkgs $mingwPkgs"
if ($SkipDeps) { $depsLine = "echo 'skipping dependency install (-SkipDeps)'" }

$script = @"
set -euo pipefail

export MSYSTEM=MINGW64
source /etc/profile

echo '=== installing dependencies ==='
$depsLine

echo '=== fetching ffmpeg $Ref ==='
mkdir -p /local
cd /local
if [ ! -d ffmpeg-src ]; then
    git clone --depth 1 --branch '$Ref' https://git.ffmpeg.org/ffmpeg.git ffmpeg-src
else
    cd ffmpeg-src
    git fetch --depth 1 origin '$Ref'
    git checkout -f FETCH_HEAD
    cd /local
fi
cd /local/ffmpeg-src

echo '=== configure ==='
rm -rf /local/ffmpeg-install
./configure $flags

echo '=== make -j$Jobs ==='
make -j$Jobs
make install

echo '=== built ==='
/local/ffmpeg-install/bin/ffmpeg.exe -hide_banner -version | head -1
"@

$scriptPath = Join-Path ([IO.Path]::GetTempPath()) ("adapt-av-build-ffmpeg-" + [Guid]::NewGuid().ToString('N') + ".sh")
# LF line endings: bash will not tolerate CRLF in a script.
[IO.File]::WriteAllText($scriptPath, ($script -replace "`r`n", "`n"))

try {
    $unixScript = & $bashExe -lc "cygpath -u '$($scriptPath -replace '\\','/')'"
    Write-Host "Building. This takes a while -- toolchain install plus compile." -ForegroundColor Yellow
    & $bashExe -lc "bash '$unixScript'"
    if ($LASTEXITCODE -ne 0) { throw "Build failed with exit code $LASTEXITCODE." }
} finally {
    Remove-Item $scriptPath -Force -ErrorAction SilentlyContinue
}

# --- install into third_party ------------------------------------------------
$installRoot = & $bashExe -lc "cygpath -w /local/ffmpeg-install"
$installRoot = $installRoot.Trim()
if (-not (Test-Path $installRoot)) { throw "Build reported success but $installRoot does not exist." }

foreach ($sub in @('bin', 'lib', 'include')) {
    $from = Join-Path $installRoot $sub
    if (-not (Test-Path $from)) { throw "Build output is missing '$sub/'." }
    $to = Join-Path $FFmpegDir $sub
    if (Test-Path $to) { Remove-Item $to -Recurse -Force }
    Copy-Item -Path $from -Destination $to -Recurse -Force
    Write-Host "  installed $sub/"
}

Write-Host ""
Write-Host "Built FFmpeg installed to $FFmpegDir" -ForegroundColor Cyan
Write-Host ""
Write-Host "Record what you built in third_party/ffmpeg/PINNED.md -- the ref, these" -ForegroundColor Yellow
Write-Host "configure flags, and why a source build was needed. The Station Qualification"
Write-Host "report cites it (docs/spec/01-encoding-parameters.md section 6)."
Write-Host ""
Write-Host "Then re-run tools/verify-ffv1-vulkan.ps1. A build that compiles proves nothing"
Write-Host "about whether the encoder works on this GPU."
Write-Host ""
