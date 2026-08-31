# PostToolUse hook (Edit|Write)
#
# Advisory scan of the capture hot path for constructs that violate invariant D6.1
# ("capture frames are never dropped silently"). A panic in a stream worker takes
# a transfer down mid-tape; a swallowed error loses frames without a record.
#
# Advisory by design -- exit 2 surfaces the finding to Claude without blocking the
# edit, because there are legitimate uses (tests, startup, static init).
#
# See docs/spec/06-agent-guardrails.md.

$ErrorActionPreference = 'Stop'

try {
    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
    $input = $raw | ConvertFrom-Json
} catch {
    exit 0
}

$path = $input.tool_input.file_path
if ([string]::IsNullOrWhiteSpace($path)) { exit 0 }
if ($path -notmatch '\.rs$') { exit 0 }

$norm = $path -replace '\\', '/'

# Hot path only. Everywhere else, a panic is an ordinary bug.
$hotPath = $norm -match '/crates/(capture-core|stream-worker)/'
if (-not $hotPath) { exit 0 }

# Tests may panic freely.
if ($norm -match '/tests?/' -or $norm -match '_test\.rs$') { exit 0 }

if (-not (Test-Path -LiteralPath $path)) { exit 0 }

$patterns = @(
    @{ Rx = '\.unwrap\(\)';        Msg = '.unwrap() -- panics on a frame boundary take the whole transfer' },
    @{ Rx = '\.expect\(';          Msg = '.expect() -- same' },
    @{ Rx = '\bpanic!\s*\(';       Msg = 'panic!' },
    @{ Rx = '\btodo!\s*\(';        Msg = 'todo!' },
    @{ Rx = '\bunimplemented!\s*\('; Msg = 'unimplemented!' },
    @{ Rx = 'let\s+_\s*=\s*.+\?';  Msg = 'discarded Result -- a swallowed error here is a silent frame loss' }
)

$findings = @()
$lineNo = 0
foreach ($line in (Get-Content -LiteralPath $path)) {
    $lineNo++
    if ($line -match '^\s*//') { continue }
    foreach ($p in $patterns) {
        if ($line -match $p.Rx) {
            $findings += ("  {0}:{1}  {2}" -f (Split-Path -Leaf $path), $lineNo, $p.Msg)
        }
    }
}

if ($findings.Count -gt 0) {
    $body = $findings -join "`n"
    [Console]::Error.WriteLine(@"
Capture hot-path invariant scan (advisory):

$body

Invariant D6.1: capture frames are never dropped silently. In this path, prefer
propagating the error and recording a dropped-frame event with its timecode over
panicking or discarding. If one of these is genuinely correct here, leave a comment
saying why -- the scan skips comment lines.
"@)
    exit 2
}

exit 0
