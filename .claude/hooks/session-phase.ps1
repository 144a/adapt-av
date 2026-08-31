# SessionStart hook
#
# Prints the active phase so a session starts oriented, and repeats the one rule
# agents most reliably break: building ahead into unspecified phases.
#
# Update docs/spec/CURRENT_PHASE when a phase closes.

$ErrorActionPreference = 'Stop'

$phaseFile = Join-Path $env:CLAUDE_PROJECT_DIR 'docs/spec/CURRENT_PHASE'

if (Test-Path -LiteralPath $phaseFile) {
    $phase = (Get-Content -LiteralPath $phaseFile -Raw).Trim()
} else {
    $phase = '1 -- see docs/spec/10-phase-1.md'
}

Write-Output @"
adapt-av -- active phase: $phase

Later phases are deliberately unspecified; their specs get written once the
preceding phase's results are known. Implement the active phase only.

Phase 1 exists to falsify hardware assumptions. A negative result reported early
is the deliverable, not a failure.

Binding specs: docs/spec/ (start with README.md)
Guardrails and why they exist: docs/spec/06-agent-guardrails.md
"@
