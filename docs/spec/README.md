# adapt-av — Specification Index

**Date:** 2026-08-20

The handoff kit. These documents are **binding**; `docs/design/01-system-design.md` is background rationale. Where they disagree, the specs win — and one of them needs updating.

---

## Reading order for an implementing session

No session should need the whole system in context. Read the first three, then only the specs your phase touches.

| Order | Document | Read when |
|---|---|---|
| 1 | `../../CLAUDE.md` | Always — invariants, stack, conventions |
| 2 | `00-decisions.md` | Always — locked decisions, do not relitigate |
| 3 | `10-phase-1.md` (or the current phase spec) | Always — what you're actually building |
| 4 | `05-vocabularies.md` | Always — short, referenced by everything |
| 5 | `01-encoding-parameters.md` | Any work touching capture, encode, QC, or derivatives |
| 6 | `02-data-model.md` | Any work touching persistence |
| 7 | `03-identifiers-and-packaging.md` | Any work touching UIDs, barcodes, filenames, or output packages |
| 8 | `04-engine-ui-contract.md` | Any work on the engine boundary or the UI |
| 9 | `06-agent-guardrails.md` | Always before writing code — why the guardrails exist and what they catch |
| 10 | `07-testing-requirements.md` | Always before opening a PR |
| — | `../design/01-system-design.md` | When you need *why*, or when a spec seems wrong |

---

## The documents

**`00-decisions.md`** — Locked decisions with rationale, the invariants, deliberately deferred items, and the two open non-blocking questions. Start here; it's what prevents a session from re-deriving settled ground.

**`01-encoding-parameters.md`** — FFV1 master settings, per-source-format colorimetry/field-order/aspect tagging, ProRes and H.264/265 access-copy parameters, deinterlacing, analysis filters, MediaConch gating. The highest-stakes document: a wrong value means every file made before it's noticed must be remade.

**`02-data-model.md`** — Full DDL, the D3 portability rules that make the PostgreSQL migration mechanical, and the claim/lease pattern for the derivative queue.

**`03-identifiers-and-packaging.md`** — UID format and check characters, barcode symbology, the scan router, package layout, filename templates, embedded Matroska provenance, and the `capture.json` sidecar.

**`04-engine-ui-contract.md`** — WebSocket + JSON protocol, command set, telemetry and meter broadcast schemas, shared-memory preview path, error model, reconnection semantics.

**`05-vocabularies.md`** — Every controlled vocabulary. Append-only.

**`06-agent-guardrails.md`** — Why correctness in this system is invisible, the three failure patterns that actually happen (fixing an archival parameter, stubbing hardware away, inventing libav APIs), and the machine-enforced measures against them: golden-file encoding tests, framemd5 round-trip, append-only vocabulary snapshots, invariant tests, hooks.

**`07-testing-requirements.md`** — What must be tested by layer, coverage policy, and the four enforcement layers: pre-push git hook, Claude Code `Stop` hook, CI on PR, and human phase acceptance.

**`10-phase-1.md`** — Phase 1 deliverables, acceptance criteria, and the hardware risks it exists to resolve.

---

## Repo-level agent tooling

| Path | Purpose |
|---|---|
| `../../CLAUDE.md` | Root guidance: invariants, stack, conventions, testing |
| `../../crates/capture-core/CLAUDE.md` | Hot-path rules — no panics, no allocation in the frame callback, libav header verification |
| `../../crates/catalog/CLAUDE.md` | Migrations append-only, portability rules, vocabulary discipline |
| `../../native/decklink-shim/CLAUDE.md` | SDK version, COM lifetime, and the no-mocking rule |
| `../../.claude/settings.json` | Hooks and the read-only command allowlist |
| `../../.claude/hooks/` | `guard-immutable`, `check-capture-invariants`, `session-phase`, `verify-tests` |
| `../../.githooks/pre-push` | Local fmt/clippy/test gate plus the golden-file guard |
| `CURRENT_PHASE` | Read by the `SessionStart` hook — update when a phase closes |

## Phases

Only Phase 1 is specified. Later phase specs get written when the preceding phase's results are known — specifying them now would guarantee they're wrong.

| Phase | Scope | Spec |
|---|---|---|
| 1 | Single-stream capture end to end; Station Qualification; load generator | `10-phase-1.md` |
| 2 | Projects, sub-projects, versioned specs, tapes, equipment, UIDs, barcodes, roles, audit | after Phase 1 |
| 3 | Multi-stream supervisor with worker isolation; operator UI (1- and 2-screen); pre-flight; backpressure; alerting; delivery to the share | after Phase 2 |
| 4 | Derivative queue with claim/lease, preemption, bulk regeneration | after Phase 3 |
| 5 | Transport driver layer, Sony 9-pin, VTR control, auto-stop state machine | blocked on the RS-422 protocol document |
| 6 | QCTools output, analytics dashboards, VTR health and head-hours | after Phase 4 |

---

## Before starting Phase 2

Phase 1 must report on the five hardware risks in `10-phase-1.md` §3. Two of them — whether `IDeckLinkMemoryAllocator` can supply Vulkan-visible buffers, and whether Vulkan FFV1 sustains 8 × HD on the chosen GPU — can change the design. **Do not begin Phase 2 until they're answered.**

---

## Still needed from the client

| Item | Blocks |
|---|---|
| Sony 9-pin RS-422 protocol document | Phase 5 |
| MediaConch policies, or confirmation to generate them from capture specs | Phase 1 completion (D4) |
| Whether the share can run a server-side checksum agent | Verification strategy at 8 × HD (non-blocking) |
| Whether the chassis can give the operator UI a separate GPU | Qualification measurement (non-blocking) |
