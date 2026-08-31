# Agent Guardrails

**Status:** binding · **Date:** 2026-08-20

Why this repo needs more machine-enforced guardrails than most, and what they are.

---

## 1. The core problem: correctness here is invisible

Most software fails loudly. This software fails silently, and that inverts how AI assistance should be governed.

- A wrong `-color_trc` produces a file that plays perfectly and is wrong forever.
- A dropped frame that isn't logged produces a file that looks complete.
- A renamed enum variant orphans historical rows that still carry the old string.
- An edited migration diverges two stations that both report success.

None of these break a build, fail a smoke test, or look wrong in review. An agent — or a person — can make any of them with complete confidence and no feedback.

**The governing principle: anything an agent must not change should be a failing test, not a comment.** Comments and CLAUDE.md rules are advisory and erode under pressure. Tests do not. Everything below follows from that.

Three specific patterns are worth naming because they're the ones that actually happen:

**"Fixing" an archival parameter.** `-color_trc bt709` on SD material looks like a mistake. It isn't — BT.601 defines no distinct transfer characteristic and `bt709` is the interoperable tagging. `01-encoding-parameters.md` says so, but an agent that hasn't read it will fix the "bug" with a confident commit message. Same for 720×486 (looks like a typo for 720×480), bottom-field-first on NTSC, and 24 slices.

**Stubbing the hardware away.** An agent that can't get the DeckLink SDK linking will mock it, get green tests, and report success. This is the most dangerous failure mode in the repo because the report is confident and the gap is invisible until hardware day.

**Inventing libav APIs.** libav's surface is large, versioned, and full of removed functions that still appear in training data (`avcodec_encode_video2`, `av_free_packet`, …). An agent will write plausible calls that don't exist in the pinned build.

---

## 2. Machine-enforced measures

### 2.1 Golden-file encoding tests — the primary defense

The highest-value item in this document.

For each raster (`ntsc_sd`, `pal_sd`, `hd_1080i`) and each capture spec preset:

1. Encode a bundled synthetic source (colour bars + tone) through the real encode path.
2. Run `mediainfo --Output=JSON` on the result.
3. Normalize volatile fields (encoding date, file size, UID, muxing app version).
4. Compare against a checked-in expectation.

Any parameter change now breaks a test and shows a diff naming exactly which tag moved. "Don't change these magic numbers" becomes mechanical.

**Rule: a golden file may only change in a commit that also changes `01-encoding-parameters.md`.** Enforce in CI. This is what stops an agent from updating the expectation to match its "fix" — the standard way golden tests get defeated.

### 2.2 framemd5 round-trip test

Encode → decode → compare against the source's `framemd5`. Catches encoder regressions including GPU driver faults, and it's the same mechanism as the Vulkan correctness gate (`10-phase-1.md` §1.2), so build it once and use it in both places.

### 2.3 Vocabulary append-only test

Parse `05-vocabularies.md`, compare against a checked-in snapshot, **fail if any value disappeared or changed spelling.** Additions pass and update the snapshot.

This converts "append-only" from a documented convention into something an enum refactor cannot silently violate.

### 2.4 Invariant tests, not invariant comments

Each invariant in `00-decisions.md` §D6 gets a test:

| Invariant | Test |
|---|---|
| Frames never dropped silently | Induce ring overflow; assert an event exists per dropped frame with a timecode, and QC fails |
| Stream isolation | Kill one worker mid-capture; assert others complete intact |
| No partial files at final paths | Kill mid-copy; assert no file at the destination path |
| Spec immutability | Attempt `UPDATE` on `settings_json`; assert the trigger raises |
| Operators can't change encoding | Issue an engineer-only command as an operator over the real contract; assert rejection |
| UI crash is a non-event | Kill the UI mid-transfer; assert the file completes |

### 2.5 libav calls are verified against vendored headers

FFmpeg is pinned and vendored (`10-phase-1.md` §4), so the headers are in the repo. **Rule: never write a libav call without grepping `third_party/ffmpeg/include` for the symbol first.** Verification is one search away, so there's no excuse for a hallucinated call reaching a commit.

### 2.6 The load generator is agent-enablement, not just benchmarking

`crates/loadgen` matters more than its Phase 1 framing suggests. An agent cannot plug in a VTR, so the synthetic path is the **only** way it can self-verify anything in the capture pipeline. Build it early, make it the default test fixture, and keep it working — an agent with no way to run the real path will substitute a mock, per §1.

---

## 3. Hooks

Configured in `.claude/settings.json`, scripts in `.claude/hooks/`. Written in PowerShell because this is a Windows project and `jq` is not reliably present.

| Hook | Event | Purpose |
|---|---|---|
| `guard-immutable.ps1` | `PreToolUse` on `Edit\|Write` | **Escalates** edits to `docs/spec/**` (binding — should be deliberate, not incidental). **Denies** edits to already-applied migrations. |
| `check-capture-invariants.ps1` | `PostToolUse` on `Edit\|Write` | Scans capture-path Rust for `.unwrap()`, `.expect(`, `panic!`, `todo!`, `unimplemented!` and reports them back. Advisory, not blocking. |
| `session-phase.ps1` | `SessionStart` | Prints the current phase from `docs/spec/CURRENT_PHASE` and the don't-build-ahead reminder. |
| `verify-tests.ps1` | `Stop` | If Rust source changed, runs fmt/clippy/tests and **blocks the turn from ending** on failure. Closes the "reports done without running anything" gap. See `07-testing-requirements.md` §3.2. |

The spec-edit hook escalates rather than denies deliberately: specs *should* change when they're wrong (`CLAUDE.md`: fix the spec first, then the code). The hook makes it a conscious act rather than a side effect of a refactor.

---

## 4. Directory-scoped CLAUDE.md

Claude Code loads `CLAUDE.md` by directory relevance, so guidance lands where the risk is rather than bloating the root file.

| File | Carries |
|---|---|
| `CLAUDE.md` | Invariants, stack, conventions, reading order |
| `crates/capture-core/CLAUDE.md` | Hot-path rules: no allocation in the frame callback, no panics, no silent drops |
| `crates/catalog/CLAUDE.md` | Migrations append-only, portability rules, vocabulary discipline |
| `native/decklink-shim/CLAUDE.md` | SDK version, COM lifetime rules, the no-mocking rule |

---

## 5. What is deliberately *not* automated

- **Reviewing archival correctness.** Whether a capture spec suits a given tape format is an engineer's judgement. The tests assert the file matches the spec; nothing asserts the spec is right.
- **MediaConch policy authorship.** Client-supplied or engineer-authored. Generating one from a capture spec is a fallback, and it only proves internal consistency.
- **Phase progression.** A human decides a phase is done. The Phase 1 hardware risks in particular need judgement, not a green check.
