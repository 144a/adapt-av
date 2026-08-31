# Session Handoff — Continuing Development on Another Device

**Status:** working document, not binding · **Date:** 2026-08-31
**Written for:** a fresh Claude Code session starting from a clean clone on a different machine.

Everything committed to this repo up to now is *specification and reconnaissance*. **No
implementation exists** — there is no `Cargo.toml`, no crate source, no CI. The value in
the repo is the set of decisions that have been made and the small number of assumptions
that have already been falsified. This document exists so none of that has to be
rediscovered.

---

## 1. Read in this order

1. `CLAUDE.md` — invariants, stack, conventions.
2. `docs/spec/00-decisions.md` — locked decisions. Do not relitigate.
3. `docs/spec/10-phase-1.md` — the active phase, and the only one specified.
4. `docs/spec/05-vocabularies.md` — short, referenced by everything.
5. **This document**, then `docs/plan/phase-1-delivery-plan.md` — how Phase 1 is
   sequenced, and what has already been tried.
6. `docs/plan/findings/` — what the FFmpeg probe actually returned. Read these before
   planning any encode work; two of them changed the plan.

`docs/design/01-system-design.md` is the rationale. Read it for *why*. Where it disagrees
with `docs/spec/`, **the specs win** — and say so, because it means one needs updating.

---

## 2. Repo state at handoff

**Remote:** `github.com/144a/adapt-av` (public) · **Branch:** `main` at `2e7250c`

Everything below is pushed. A clone of `main` is the complete state; there is no work
sitting only on a laptop.

| Commit | What it added |
|---|---|
| `b667959` | Initial commit — LICENSE, README, stock Python `.gitignore` |
| `b0e2ddc` | `docs/plan/phase-1-delivery-plan.md` — fourteen PRs, five gates |
| `d210d95` | FFmpeg pinned and vendored; `tools/fetch-ffmpeg.ps1`, `build-ffmpeg.ps1`, `verify-ffv1-vulkan.ps1` |
| `4ab13fb` | Finding F8 — the colorimetry tagging defect |
| `44ba5a4` | `.gitignore`: exclude `.claude/worktrees/` and `settings.local.json` |
| `2e7250c` | The binding specs, the design doc, per-crate `CLAUDE.md` files, `.claude/hooks/`, `.githooks/pre-push` |

`origin/worktree-phase-1-plan` is fully merged into `main` and can be deleted. It exists
only because the FFmpeg work was done in a git worktree.

**What is deliberately *not* in the repo**, and how to get it:

| Not committed | Why | How to obtain |
|---|---|---|
| `third_party/ffmpeg/bin/`, `lib/` | ~178 MB | `tools/fetch-ffmpeg.ps1` — SHA-256 verified against `pin.json` |
| `third_party/decklink-sdk/` | Blackmagic licence — not redistributable | Blackmagic account; see prerequisite H5 |
| `.claude/settings.local.json` | Per-developer | Recreated by Claude Code on first run |
| `.claude/worktrees/` | Nested checkouts | Not needed |

`third_party/ffmpeg/include/` **is** committed (~2 MB) and must stay that way: guardrail
`06-agent-guardrails.md` §2.5 requires every libav call to be checked against the vendored
headers before it is written, and that check has to work with no network.

---

## 3. Honest ledger — done vs. not done

**Done**

- The full specification kit (`docs/spec/`, ten documents) and the design rationale.
- FFmpeg pinned to `n9.0.1-6-g9d4ca21220` (BtbN mingw-w64 shared, SHA-256 verified),
  vendored, with a fetch script and a source-build fallback. **This settles delivery-plan
  decision D1.**
- Three PowerShell tools: fetch, source-build, and the FFV1 Vulkan probe that is the seed
  of Qualification Gate 1.
- Four `.claude/` hooks and `.githooks/pre-push`. The immutable-spec guard and the
  golden-file guard are real; `verify-tests.ps1` and the coverage ratchet are scaffolds
  that no-op until a `Cargo.toml` exists.
- Findings F1–F8. F5 was investigated and **withdrawn** — do not re-raise it.

**Not done — nothing else has been started**

No workspace, no crates, no C++ shim, no CI workflow, no tests, no golden files, no
Station Capability Report. PR 0 of the delivery plan has not begun.

---

## 4. Bringing the new device up

Run in order. Steps 1–3 are enough to read, plan, and edit specs; 4 onward are needed to
write code.

```powershell
# 1. Clone
git clone https://github.com/144a/adapt-av.git
cd adapt-av

# 2. Install the pre-push gate -- it is NOT installed by cloning
git config core.hooksPath .githooks

# 3. Fetch the pinned FFmpeg binaries (~178 MB, SHA-256 verified)
powershell -ExecutionPolicy Bypass -File tools/fetch-ffmpeg.ps1

# 4. Toolchain -- the previous box was on 1.74.1 (Dec 2023), far too old
rustup update stable
```

Then, per the delivery plan's prerequisites: MSVC Build Tools + cmake (H4), MediaInfo CLI
and MediaConch CLI (H3), and the DeckLink SDK (H5).

**Step 2 is the one that gets skipped.** `core.hooksPath` is local git config, not repo
content, so a fresh clone has no pre-push gate at all. It is harmless today — the hook
exits early without a `Cargo.toml` — and load-bearing the moment PR 0 lands.

---

## 5. What does NOT carry over to a new machine

**This is the most important section in this document.** A fresh session reading the
delivery plan will find a table of measured facts and reasonably treat them as current.
Most of them describe a *specific box* that is no longer the box.

**`docs/plan/phase-1-delivery-plan.md` §1 is a hardware inventory of the old dev
machine** — RTX 3070 on driver 32.0.15.6094, Intel UHD 630, MSYS2 present but with no
toolchain installed, no MSVC, no DeckLink SDK, no MediaInfo, no MediaConch. **Re-measure
all of it on the new device and update that table** before planning around it. It is the
first thing to do after setup.

**Finding F6 is machine-scoped and must be re-run, not inherited.** It records that
`ffv1_vulkan` crashes with an access violation on every raster it accepts. The leading
hypothesis is the GPU driver — dated 2024-08-13, roughly two years older than an encoder
that shipped in FFmpeg 8.1. On a different GPU, or the same GPU with a current driver, the
result may be entirely different:

```powershell
powershell -ExecutionPolicy Bypass -File tools/verify-ffv1-vulkan.ps1
```

Write the result to a **new** finding under `docs/plan/findings/`, named for the machine
that produced it. Do not edit `2026-08-21-ffv1-vulkan.md` — it is a dated record of what
one machine did, and it stays true.

**Watch the `.gitignore` rule when you do.** `.gitignore` ignores
`/docs/plan/findings/*-probe-*.json` with a single negation for the RTX 3070 result. A new
machine's probe JSON **will be silently ignored**. Add a matching negation:

```gitignore
!/docs/plan/findings/ffv1-vulkan-probe-<gpu>.json
```

A probe result worth keeping is worth committing under a name that says which machine
produced it. One that is not worth keeping should stay ignored — that is what the rule is
for.

**One F6 sub-finding is *not* machine-scoped.** `ffv1_vulkan` refusing 4:2:2 rasters whose
luma width is not a multiple of 128 is an encoder constraint, verified across eleven
widths. 720 is not a multiple of 128, so **`ntsc_sd` and `pal_sd` are CPU-only at level
3** regardless of hardware. The `-level 4` the error message suggests is experimental and
unstandardised; using it for preservation masters would be an archival defect. Design §6.8
already anticipated that SD has a CPU fallback and HD does not, so this lands on the
tolerable side — but it is a permanent constraint, not a machine quirk.

**Any Station Capability Report is fingerprinted to GPU, driver, FFmpeg build, and OS
build.** Acceptance criterion #11 requires that a fingerprint change re-triggers Gate 1.
Moving machines *is* a fingerprint change. Nothing measured on the old box qualifies the
new one — and neither one is the target station, which is a third machine again.

---

## 6. Settled — do not reopen

`docs/spec/00-decisions.md` is binding in full; D1–D6 and the invariants are not open
questions. In addition, the delivery plan settled four of its own:

- **D1 (plan) — SETTLED.** FFmpeg pinned per §3 above. Rationale and the full verification
  record are in `third_party/ffmpeg/PINNED.md`.
- **D2 (plan) — open.** Rust bindings: `rusty_ffmpeg` recommended over `ffmpeg-next`,
  because guardrail `06-…` §2.5 wants the raw libav surface greppable rather than hidden
  behind a safe wrapper that lags releases. **Needs an engineer's yes.**
- **D3 (plan) — answered.** The remote is **public**. FFmpeg headers are committed;
  binaries and the DeckLink SDK are not.
- **D4 (plan) — open.** Phase 1 vocabulary enums live in `crates/catalog` as a `vocab`
  module only — no migrations, no DDL, no queries. **Needs an engineer's yes.**

F5 was raised and then **withdrawn**: Vulkan decoders register as hwaccels on the CPU
decoder and never appear in `-decoders`, so nothing would ever have been listed there.
`ffmpeg -h decoder=ffv1` reports `Supported hardware devices: vulkan`. The decode path
exists and Gate 2 can measure it.

---

## 7. Next actions, in order

**A. Re-measure the machine** (§5). Update delivery plan §1. Re-run the Vulkan probe and
commit a new finding.

**B. Amend the specs before writing any code.** `CLAUDE.md` is explicit that a code change
silently contradicting a spec is the worst outcome, and the probe has already falsified
three things. Each of these edits will trigger the `guard-immutable` hook asking for
confirmation — **that escalation is the hook working, not an error.**

| Finding | Spec edit owed |
|---|---|
| **F8** *(highest severity)* | `01-encoding-parameters.md` §2 — the CLI tagging form shows intent, not a working incantation. Written literally it yields `color_primaries: unknown`, no `color_trc`, and `field_order: progressive` on interlaced NTSC, while exiting 0 and looking fine. Add the note, and the requirement that colour properties be set on each `AVFrame`, not only on the `AVCodecContext` |
| **F7** | `01-…` §1 — `-coder 1` does not exist on `ffv1_vulkan`; the portable spelling of the spec's stated intent is `-coder 2`. `-slices 24` has no Vulkan equivalent: the encoder takes a `-slices_h` / `-slices_v` grid |
| **F6** | `01-…` §1 — record the 128-pixel width constraint and that SD masters are therefore CPU-encoded |
| **F3** | Record the scope call: Phase 1 implements UID **generation and validation only**. No barcodes, no scan router, no persistence |
| **F4** | Record that `capture.json` emits `null` for every field it cannot truthfully populate — invariant 7 applied to provenance |
| **F1 / F2** | `.githooks/pre-push` — allow **added** golden files, block **modified** and **deleted** ones; fix the `tests/golden/` path for a Cargo workspace |

F1 is not cosmetic: as written, the golden-file guard blocks the very commit that creates
the first golden expectations in PR 5.

**C. PR 0** — Cargo workspace with exactly `capture-core`, `qualify`, `loadgen`, and
`catalog` (vocab module only), plus `native/decklink-shim` as an empty but buildable
target. **Do not create `engine`, `stream-worker`, or `derivative-worker`.** Pinned
`rust-toolchain.toml`; the FFI smoke test that fails fast if MinGW-built FFmpeg will not
link from MSVC Rust; vocabulary enums with their append-only snapshot test; the F1/F2 hook
fixes; and CI on `windows-latest`.

Then the plan's PR sequence: 1 → 2 → 3 (Track A, no hardware), 4 → 10 → 11 (Track B, needs
the SDK), 5 → 9, then 12 and 13. Gate **M1** after PRs 1–4 is the one that can stop the
current design; that is what it is for.

---

## 8. Human prerequisites — none of these are Claude's to do

| # | Task | Blocks | Owner |
|---|---|---|---|
| **H0** | Current GPU driver on the new machine, then re-run `tools/verify-ffv1-vulkan.ps1` | Gate M1 | any dev |
| **H8** | MediaConch policies from the client, **or** written confirmation to generate them from capture specs | Phase 1 *closure*, absolutely | client-facing |
| **H5** | DeckLink SDK (needs a Blackmagic account) at an agreed path | all of Track B | engineer |
| H1 | `rustup update stable` | PR 0 | any dev |
| H3 | MediaInfo CLI + MediaConch CLI, and confirm both install on the CI runner | PR 5, PR 9 | engineer |
| H4 | MSVC Build Tools + cmake | PR 4 | any dev |
| H6 | Target-station access: GPU, staging NVMe, 10 GbE share credentials | Gate M1 | engineer |
| H7 | DeckLink card, a deck, and a tape with known content | Gate M3 | engineer |

**H5 and H8 are the two that will slip.** Track A absorbs an SDK delay completely; H8
blocks nothing until phase close but blocks it absolutely, so it needs starting now rather
than at M4.

Still outstanding from the client, per `docs/spec/README.md`: the **Sony 9-pin RS-422
protocol document** (blocks Phase 5), whether the share can run a **server-side checksum
agent** (non-blocking; would make 8 × HD verification free rather than deferred), and
whether the chassis can give the operator UI a **separate GPU** (non-blocking; measured
during Qualification).

---

## 9. Traps a fresh session will otherwise walk into

- **Correctness here is invisible at runtime.** A wrong colorimetry tag plays fine; an
  unlogged dropped frame looks complete. F8 is that failure mode caught in the act —
  `ffmpeg` exited 0 and the picture was correct. Tests are the only thing that makes a
  silent defect loud.
- **Assert what came back out of the file.** A golden test that checks the right flags
  were *passed* would be green today on a wrongly-tagged master. Read the tags back with
  MediaInfo.
- **`null` means unknown; `0` means measured as zero.** Never a plausible default in a
  report, a sidecar, or telemetry.
- **Never mock the capture hardware to get a green run.** `crates/loadgen` exists for
  exactly this, and `native/decklink-shim/CLAUDE.md` requires a compile-time assertion so
  that a release build cannot silently use the mock.
- **Don't build ahead.** Later phases are unspecified on purpose. Specs already exist for
  the data model and the engine/UI contract, which makes them tempting; they are still
  Phase 2 and Phase 3 work.
- **The `guard-immutable` hook escalates on `docs/spec/**` edits.** Expected behaviour.
  Applied migrations under `**/migrations/*.sql` are denied outright.
- **Every libav call must be greppable in `third_party/ffmpeg/include/`** before it is
  written (`06-…` §2.5). That is why the headers are committed — so the check works
  offline.
- **Phase 1 exists to falsify hardware assumptions.** A negative result reported early is
  the deliverable, not a failure. F6 and F8 are the model for how to report one.

---

## 10. Ready check

The new device is ready for PR 0 when all of these hold:

```powershell
git config core.hooksPath                        # -> .githooks
Test-Path third_party/ffmpeg/bin/ffmpeg.exe      # -> True
(third_party/ffmpeg/bin/ffmpeg.exe -version)[0]  # -> n9.0.1-6-g9d4ca21220
rustc --version                                  # -> current stable, not 1.74.1
(Get-Command cmake).Source                       # -> resolves
(Get-Command mediainfo).Source                   # -> resolves
(Get-Command mediaconch).Source                  # -> resolves
```

Plus: `tools/verify-ffv1-vulkan.ps1` has been run on this machine, its result committed as
a finding, and `docs/plan/phase-1-delivery-plan.md` §1 updated to describe *this* box.

Until that last item is done, the plan describes a machine that is not the one you are
sitting at.
