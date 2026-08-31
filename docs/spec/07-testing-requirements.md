# Testing Requirements

**Status:** binding · **Date:** 2026-08-20

Per `06-agent-guardrails.md` §1, correctness in this system is largely invisible at runtime. Tests are not a quality nicety here — they are the only mechanism that makes a silent defect loud. This document states what must be tested and how it is enforced.

---

## 1. The requirement

**No code merges without tests covering its behaviour.** Concretely, by layer:

| Layer | Requirement |
|---|---|
| **Pure logic** — UID generation and check characters, slug derivation, link-budget math, spec resolution, state machines, threshold evaluation, path/name templating | **Unit tests mandatory.** Cheap, fast, and this is where silent wrongness hides. Cover the branches, including the error paths. |
| **Invariants** (`00-decisions.md` §D6) | **Mandatory**, per the table in `06-agent-guardrails.md` §2.4. Each invariant has a named test. |
| **Encoding output** | **Golden-file tests mandatory** per raster and capture spec (`06-…` §2.1), plus the framemd5 round-trip (`06-…` §2.2). |
| **Vocabularies** | Append-only snapshot test (`06-…` §2.3). |
| **Persistence** | Every migration has an up-test. Trigger-enforced immutability is tested by attempting the forbidden `UPDATE`. |
| **Engine ↔ UI contract** | Every command has a test for accept, reject-on-bad-role, and reject-on-bad-state. Broadcast payloads validated against the documented schema. |
| **FFI shims** (`native/decklink-shim`) | No line-coverage target — not meaningful. Requires a documented manual hardware test procedure and a compile-time assertion that the real SDK is linked in hardware builds (see §4). |

**Hardware-dependent tests** are marked `#[ignore]` and run explicitly on a station. They are part of phase acceptance, not the PR gate — but they must exist and be listed in the phase spec.

---

## 2. Coverage policy

A blanket percentage is a blunt instrument, so:

- **Ratchet, globally.** Coverage may not decrease. Baseline is checked in and updated only upward.
- **Floor of 80% line coverage** on `crates/catalog` and all pure-logic modules. These are the parts where a defect is both likely and invisible.
- **No floor** on FFI shims, generated code, or the UI. Meaningless numbers invite gaming.

Measured with `cargo llvm-cov`. The baseline file is checked in; CI compares against it.

**Coverage is a floor, not a goal.** A module at 95% with no invariant test is worse than one at 70% with them. Reviewers check that the *right* things are tested, not the number.

---

## 3. Enforcement — four layers

Deliberately layered: the fast checks run early and often, the slow ones gate the merge.

### 3.1 Pre-push git hook (local, fast)

`.githooks/pre-push`, installed by every developer and by setup:

```
git config core.hooksPath .githooks
```

Runs `cargo fmt --check`, `cargo clippy -- -D warnings`, and `cargo test --workspace`. Blocks the push on failure. Bypassable with `--no-verify` for genuine emergencies — CI is the layer that isn't.

### 3.2 Claude Code `Stop` hook (AI-specific)

`.claude/hooks/verify-tests.ps1`. When a session that modified Rust source tries to finish, this runs the test suite and **blocks the turn from ending if it fails.**

This closes the specific failure mode where an agent reports "done" without having run anything. It is the AI-specific counterpart to the pre-push hook — pre-push catches humans, this catches sessions.

### 3.3 CI on pull request (authoritative)

Not bypassable. Gates:

1. `cargo fmt --check`
2. `cargo clippy --workspace --all-targets -- -D warnings`
3. `cargo test --workspace`
4. Coverage ratchet — fails if coverage decreased
5. **Golden-file guard** — if any file under `tests/golden/` changed, the diff must also touch `docs/spec/01-encoding-parameters.md`. This is what stops an expectation being updated to match a "fix" (`06-…` §2.1).
6. **Vocabulary guard** — snapshot test; fails if any value was removed or respelled.

### 3.4 Phase acceptance (human)

Hardware-dependent `#[ignore]` tests are run on a real station and their results recorded in the phase report. A human decides the phase is done; green CI is necessary, not sufficient.

---

## 4. The mocking rule

Per `06-agent-guardrails.md` §1, the most dangerous failure mode in this repo is stubbing hardware away and reporting success.

- **A mock DeckLink implementation may exist for testing, and must be named unmistakably** (`MockDeckLink`, in a `mock` module, behind a `#[cfg(test)]` or an explicit `mock-hardware` feature).
- **Hardware builds assert the real SDK is linked** at compile time. A release build that silently used a mock must be impossible, not merely unlikely.
- **The synthetic load generator (`crates/loadgen`) is the sanctioned way to test the pipeline without hardware.** It exercises the real encode and write path with generated frames. Prefer it over mocking any stage downstream of capture.

---

## 5. Definition of done for a PR

1. New or changed behaviour has tests, per §1.
2. `cargo fmt --check`, `clippy -D warnings`, and `cargo test --workspace` pass.
3. Coverage has not decreased.
4. If encoding parameters changed: `01-encoding-parameters.md` updated **and** golden files regenerated, in the same commit, with the reason stated.
5. If a vocabulary changed: values added only, never removed or respelled.
6. If a spec changed: the spec change is the reason for the code change, not a retrofit to match it.
7. Hardware-dependent tests, if any, are written and marked `#[ignore]` with a note on how to run them.

---

## 6. Not yet written

The hook scripts and CI workflow are scaffolded but not complete — they cannot be until the workspace exists. During Phase 1:

- Fill in `.githooks/pre-push` and `.claude/hooks/verify-tests.ps1` with the real commands.
- Add the CI workflow implementing §3.3.
- Establish the coverage baseline once `crates/catalog` and the pure-logic modules exist.
- Write the golden-file harness and generate the first expectations (a Phase 1 deliverable — the encode path is what produces them).

Track these as Phase 1 tasks; a phase does not close with its enforcement unbuilt.
