<#
.SYNOPSIS
    Probe whether the FFV1 Vulkan encoder actually works on this machine, per raster.

.DESCRIPTION
    The seed of Station Qualification Gate 1 (docs/spec/10-phase-1.md section 1.2),
    runnable before any Rust exists. It answers a question that cannot be answered by
    reading `ffmpeg -encoders`: whether ffv1_vulkan *produces a correct file* on this
    GPU, this driver, and this build.

    That distinction is not academic. The encoder can be listed and still be unusable:
    its compute shader may fail to compile, it may reject a raster outright, or it may
    crash the process. All three have been observed on this project -- see
    docs/plan/findings/2026-08-21-ffv1-vulkan.md.

    For each Phase 1 raster the script classifies the outcome as:

      ok        encoded, and the framemd5 round-trip matches the CPU encode bit for bit
      mismatch  encoded, but the decoded output differs from the CPU encode  <- the
                dangerous one: a plausible file that is silently wrong
      rejected  the encoder refused to open (a stated constraint, e.g. dimensions)
      crashed   the process died (SIGSEGV / access violation)
      error     something else

    FFV1 is lossless, so a CPU encode and a Vulkan encode of the same source must decode
    to identical frames. A mismatch means a driver or shader bug and, per design section
    1.1, disables Vulkan encoding on the machine with no engineer override.

.PARAMETER FFmpeg
    Path to ffmpeg.exe. Defaults to the vendored build in third_party/ffmpeg/bin.

.PARAMETER OutFile
    Where to write the JSON result. Defaults to a timestamped file under
    docs/plan/findings/.

.PARAMETER Quick
    Shorter clips. Faster, still enough to catch a crash or a mismatch.

.OUTPUTS
    Exit 0  Vulkan FFV1 verified usable for at least one Phase 1 raster.
    Exit 1  The probe could not run (missing ffmpeg, no Vulkan device).
    Exit 2  Vulkan FFV1 is unusable on this machine. A legitimate result, not a bug.
#>
[CmdletBinding()]
param(
    [string]$FFmpeg,
    [string]$OutFile,
    [switch]$Quick
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot

if (-not $FFmpeg) { $FFmpeg = Join-Path $RepoRoot 'third_party\ffmpeg\bin\ffmpeg.exe' }
if (-not (Test-Path $FFmpeg)) {
    Write-Host "ffmpeg not found at $FFmpeg" -ForegroundColor Red
    Write-Host "Run tools/fetch-ffmpeg.ps1 first, or pass -FFmpeg <path>."
    exit 1
}

$duration = '2'
if ($Quick) { $duration = '0.5' }

# Phase 1 rasters, from docs/spec/05-vocabularies.md section 9.
$rasters = @(
    [pscustomobject]@{ name = 'ntsc_sd';  width = 720;  height = 486;  rate = '30000/1001' },
    [pscustomobject]@{ name = 'pal_sd';   width = 720;  height = 576;  rate = '25' },
    [pscustomobject]@{ name = 'hd_1080i'; width = 1920; height = 1080; rate = '30000/1001' }
)

$work = Join-Path ([IO.Path]::GetTempPath()) ("adapt-av-gate1-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null

function Invoke-FFmpeg {
    <#
      Runs ffmpeg and returns the exit code plus stderr. Start-Process is used rather
      than a plain call because Windows PowerShell 5.1 wraps a native command's stderr
      in ErrorRecords when redirected inline, which corrupts both the text and $?.
    #>
    param([string[]]$FFArgs, [string]$Tag)

    $errPath = Join-Path $work "$Tag.stderr.txt"
    $proc = Start-Process -FilePath $FFmpeg -ArgumentList $FFArgs `
                          -NoNewWindow -Wait -PassThru `
                          -RedirectStandardError $errPath
    $stderr = ''
    if (Test-Path $errPath) { $stderr = (Get-Content $errPath -Raw) }
    if ($null -eq $stderr) { $stderr = '' }

    return [pscustomobject]@{ ExitCode = $proc.ExitCode; StdErr = $stderr }
}

function Get-Classification {
    param([int]$ExitCode, [string]$StdErr)

    if ($ExitCode -eq 0) { return 'encoded' }

    # Order matters. ffmpeg returns negative AVERROR values as exit codes -- e.g.
    # -1163346256 is "Not yet implemented" -- and those look like crash codes but are
    # an orderly refusal with a diagnostic. Only 0xC0000005 (access violation,
    # -1073741819) and 128+SIGSEGV are real crashes, and they arrive with no message.
    if ($StdErr -match 'only supported in version 4' -or
        $StdErr -match 'Error while opening encoder' -or
        $StdErr -match 'is experimental and not enabled') {
        return 'rejected'
    }
    if ($ExitCode -eq -1073741819 -or $ExitCode -eq 139) {
        return 'crashed'
    }
    return 'error'
}

# --- environment fingerprint -------------------------------------------------
$versionLine = ''
$cfgLine = ''
try {
    $vout = & $FFmpeg -hide_banner -version
    $versionLine = ($vout | Select-Object -First 1)
    $cfgLine = ($vout | Where-Object { $_ -like 'configuration:*' } | Select-Object -First 1)
} catch {
    Write-Host "Could not run $FFmpeg" -ForegroundColor Red
    exit 1
}

$gpus = @()
try {
    $gpus = @(Get-CimInstance Win32_VideoController | ForEach-Object {
        [pscustomobject]@{
            name           = $_.Name
            driver_version = $_.DriverVersion
            driver_date    = if ($_.DriverDate) { $_.DriverDate.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { $null }
        }
    })
} catch {
    $gpus = @()
}

Write-Host ""
Write-Host "adapt-av :: FFV1 Vulkan probe (Gate 1 seed)" -ForegroundColor Cyan
Write-Host "  $versionLine"
foreach ($g in $gpus) { Write-Host "  GPU: $($g.name)  driver $($g.driver_version)  ($($g.driver_date))" }
Write-Host ""

$results = @()
$anyUsable = $false

foreach ($r in $rasters) {
    $size = "$($r.width)x$($r.height)"
    $tag  = $r.name
    Write-Host ("  {0,-10} {1,-11} " -f $r.name, $size) -NoNewline

    $src     = Join-Path $work "$tag.src.mkv"
    $cpuOut  = Join-Path $work "$tag.cpu.mkv"
    $vkOut   = Join-Path $work "$tag.vk.mkv"
    $cpuMd5  = Join-Path $work "$tag.cpu.framemd5"
    $vkMd5   = Join-Path $work "$tag.vk.framemd5"

    $entry = [ordered]@{
        raster        = $r.name
        size          = $size
        classification= $null
        detail        = $null
        roundtrip     = $null
        cpu_encode_ok = $false
    }

    # 1. Deterministic synthetic source: bars, the reference the archival world uses.
    $mk = Invoke-FFmpeg -Tag "$tag.src" -FFArgs @(
        '-hide_banner','-loglevel','error','-y',
        '-f','lavfi','-i',"smptebars=size=$size`:rate=$($r.rate):duration=$duration",
        '-pix_fmt','yuv422p10le','-c:v','ffv1','-level','3','-g','1',$src
    )
    if ($mk.ExitCode -ne 0) {
        $entry.classification = 'error'
        $entry.detail = "could not build the synthetic source: $($mk.StdErr.Trim())"
        Write-Host "ERROR (source)" -ForegroundColor Red
        $results += [pscustomobject]$entry
        continue
    }

    # 2. CPU reference encode + framemd5. This is the ground truth for the comparison.
    $cpu = Invoke-FFmpeg -Tag "$tag.cpu" -FFArgs @(
        '-hide_banner','-loglevel','error','-y','-i',$src,
        '-c:v','ffv1','-level','3','-coder','2','-context','1','-g','1','-slices','24','-slicecrc','1',
        '-pix_fmt','yuv422p10le',$cpuOut
    )
    $entry.cpu_encode_ok = ($cpu.ExitCode -eq 0)
    if (-not $entry.cpu_encode_ok) {
        $entry.classification = 'error'
        $entry.detail = "CPU reference encode failed: $($cpu.StdErr.Trim())"
        Write-Host "ERROR (cpu ref)" -ForegroundColor Red
        $results += [pscustomobject]$entry
        continue
    }

    # 3. Vulkan encode.
    $vk = Invoke-FFmpeg -Tag "$tag.vk" -FFArgs @(
        '-hide_banner','-loglevel','error','-y',
        '-init_hw_device','vulkan=vk:0','-filter_hw_device','vk',
        '-i',$src,'-vf','format=yuv422p10le,hwupload',
        '-c:v','ffv1_vulkan','-level','3','-g','1','-slicecrc','1',$vkOut
    )
    $class = Get-Classification -ExitCode $vk.ExitCode -StdErr $vk.StdErr

    if ($class -ne 'encoded' -or -not (Test-Path $vkOut) -or (Get-Item $vkOut).Length -eq 0) {
        if ($class -eq 'encoded') { $class = 'error' }
        $entry.classification = $class
        $firstLine = ($vk.StdErr -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
        $entry.detail = $firstLine
        switch ($class) {
            'crashed'  { Write-Host "CRASHED  (exit $($vk.ExitCode))" -ForegroundColor Red }
            'rejected' { Write-Host "REJECTED" -ForegroundColor Yellow }
            default    { Write-Host "ERROR" -ForegroundColor Red }
        }
        if ($firstLine) { Write-Host "               $firstLine" -ForegroundColor DarkGray }
        $results += [pscustomobject]$entry
        continue
    }

    # 4. Round-trip: decode both and compare frame hashes. FFV1 is lossless, so these
    #    must be identical. Anything else is a silently-wrong file.
    $null = Invoke-FFmpeg -Tag "$tag.cpumd5" -FFArgs @('-hide_banner','-loglevel','error','-y','-i',$cpuOut,'-f','framemd5',$cpuMd5)
    $null = Invoke-FFmpeg -Tag "$tag.vkmd5"  -FFArgs @('-hide_banner','-loglevel','error','-y','-i',$vkOut, '-f','framemd5',$vkMd5)

    $stripComments = {
        param($p)
        if (-not (Test-Path $p)) { return $null }
        return ((Get-Content $p) | Where-Object { $_ -notmatch '^#' }) -join "`n"
    }
    $a = & $stripComments $cpuMd5
    $b = & $stripComments $vkMd5

    if ($a -and $b -and ($a -eq $b)) {
        $entry.classification = 'ok'
        $entry.roundtrip = 'match'
        $anyUsable = $true
        Write-Host "OK       (framemd5 matches CPU encode)" -ForegroundColor Green
    } else {
        $entry.classification = 'mismatch'
        $entry.roundtrip = 'differs'
        $entry.detail = 'Vulkan output decoded differently from the CPU encode -- Vulkan encoding must be disabled on this machine'
        Write-Host "MISMATCH (framemd5 differs -- disable Vulkan)" -ForegroundColor Red
    }

    $results += [pscustomobject]$entry
}

# --- report ------------------------------------------------------------------
$verdict = 'unusable'
if ($anyUsable) {
    if (@($results | Where-Object { $_.classification -ne 'ok' }).Count -eq 0) {
        $verdict = 'usable_all_rasters'
    } else {
        $verdict = 'usable_some_rasters'
    }
}

$report = [ordered]@{
    schema_version = 1
    tool           = 'verify-ffv1-vulkan'
    generated_at   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    ffmpeg         = [ordered]@{ version = $versionLine; configuration = $cfgLine }
    gpus           = $gpus
    os             = [ordered]@{ caption = (Get-CimInstance Win32_OperatingSystem).Caption; build = [string][Environment]::OSVersion.Version }
    verdict        = $verdict
    rasters        = $results
}

if (-not $OutFile) {
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
    $dir = Join-Path $RepoRoot 'docs\plan\findings'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $OutFile = Join-Path $dir "ffv1-vulkan-probe-$stamp.json"
}

$report | ConvertTo-Json -Depth 6 | Set-Content -Path $OutFile -Encoding utf8

Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host "  verdict: $verdict" -ForegroundColor $(if ($verdict -eq 'unusable') { 'Red' } else { 'Green' })
Write-Host "  report : $OutFile"
Write-Host ""

if ($verdict -eq 'unusable') {
    Write-Host "Vulkan FFV1 encoding is not usable on this machine." -ForegroundColor Yellow
    Write-Host "Per docs/spec/10-phase-1.md section 3 this is a reportable Phase 1 result, not a"
    Write-Host "defect to work around. It changes the HD story: design section 6.8 says there is"
    Write-Host "no CPU fallback at HD."
    exit 2
}
exit 0
