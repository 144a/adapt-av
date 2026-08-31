# PreToolUse hook (Edit|Write)
#
# Two protections:
#   docs/spec/**            -> escalate. Specs are binding; editing one should be a
#                              deliberate act, not a side effect of a refactor.
#   applied migrations      -> deny. Editing a migration that has already run diverges
#                              databases silently, which is unrecoverable in the field.
#
# See docs/spec/06-agent-guardrails.md.

$ErrorActionPreference = 'Stop'

try {
    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
    $input = $raw | ConvertFrom-Json
} catch {
    # Never block on a malformed payload -- a broken hook must not stop work.
    exit 0
}

$path = $input.tool_input.file_path
if ([string]::IsNullOrWhiteSpace($path)) { exit 0 }

$norm = $path -replace '\\', '/'

function Send-Decision {
    param([string]$Decision, [string]$Reason)
    $out = @{
        hookSpecificOutput = @{
            hookEventName            = 'PreToolUse'
            permissionDecision       = $Decision
            permissionDecisionReason = $Reason
        }
    }
    $out | ConvertTo-Json -Depth 5 -Compress
    exit 0
}

# --- Applied migrations are immutable -------------------------------------
if ($norm -match '/migrations/.+\.sql$') {
    if (Test-Path -LiteralPath $path) {
        Send-Decision 'deny' @'
This migration already exists and may have been applied. Editing it silently diverges
any database that already ran it. Add a new numbered migration instead.
See docs/spec/02-data-model.md (portability rule 5).
'@
    }
    exit 0
}

# --- Specs are binding ----------------------------------------------------
if ($norm -match '/docs/spec/.+\.md$') {
    $name = Split-Path -Leaf $path
    Send-Decision 'escalate' @"
'$name' is a binding spec, not documentation. Editing it changes the contract every
implementing session works from.

Confirm this is intentional -- and if a golden encoding test is also changing in this
commit, 01-encoding-parameters.md must be the reason, not the consequence.
See docs/spec/06-agent-guardrails.md section 2.1.
"@
}

exit 0
