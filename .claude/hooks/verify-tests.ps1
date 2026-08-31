# Stop hook
#
# Closes the failure mode where a session reports "done" without having run anything.
# If Rust source was modified in the working tree, the test suite must pass before
# the turn is allowed to end.
#
# Exit 2 blocks the stop and feeds the output back, so a failing suite becomes work
# to finish rather than a caveat in a summary.
#
# See docs/spec/07-testing-requirements.md section 3.2.
#
# SCAFFOLD: fill in the real commands once the workspace exists (Phase 1).

$ErrorActionPreference = 'Stop'

$root = $env:CLAUDE_PROJECT_DIR
if ([string]::IsNullOrWhiteSpace($root)) { exit 0 }

# No workspace yet -- nothing to verify.
if (-not (Test-Path -LiteralPath (Join-Path $root 'Cargo.toml'))) { exit 0 }

# Only gate when Rust source actually changed.
Push-Location $root
try {
    $changed = & git status --porcelain -- '*.rs' 2>$null
} catch {
    Pop-Location
    exit 0
}

if ([string]::IsNullOrWhiteSpace($changed)) {
    Pop-Location
    exit 0
}

$failures = @()

# --- fmt ------------------------------------------------------------------
$fmt = & cargo fmt --all --check 2>&1
if ($LASTEXITCODE -ne 0) {
    $failures += "cargo fmt --check failed:`n$fmt"
}

# --- clippy ---------------------------------------------------------------
$clippy = & cargo clippy --workspace --all-targets -- -D warnings 2>&1
if ($LASTEXITCODE -ne 0) {
    $tail = ($clippy | Select-Object -Last 40) -join "`n"
    $failures += "cargo clippy failed:`n$tail"
}

# --- tests ----------------------------------------------------------------
$test = & cargo test --workspace --no-fail-fast 2>&1
if ($LASTEXITCODE -ne 0) {
    $tail = ($test | Select-Object -Last 60) -join "`n"
    $failures += "cargo test failed:`n$tail"
}

Pop-Location

if ($failures.Count -gt 0) {
    $body = $failures -join "`n`n"
    [Console]::Error.WriteLine(@"
Rust source changed but verification did not pass. Per docs/spec/07-testing-requirements.md
section 5, this work is not done.

$body

Fix these before finishing. If new behaviour was added, it also needs tests -- see
section 1 for what is mandatory by layer.
"@)
    exit 2
}

exit 0
