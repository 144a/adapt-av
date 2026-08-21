# Phase 1 — Delivery Plan

**Status:** proposal, not binding · **Date:** 2026-08-20
**Covers:** `docs/spec/10-phase-1.md` only. Nothing here builds ahead of Phase 1.

This is an execution plan, not a spec. Where it disagrees with `docs/spec/`, the specs win.

---

## 0. How this is organised

Fourteen pull requests in two tracks, grouped into five milestones. Each milestone ends
at a **human gate** — a named person runs named commands on named hardware and makes a
go/no-go call. Claude executes the PRs; the gates are not delegable, because Phase 1's
whole purpose is to falsify hardware assumptions and a green test suite cannot do that.

- **Track A** needs no capture hardware. It runs on the current dev box.
- **Track B** needs the DeckLink SDK, and later a card and a deck. It is unblocked
  independently and merges in parallel.

Every PR states the tests it must carry, which spec acceptance criteria it discharges,
and what "done" looks like to a reviewer. Per `07-testing-requirements.md` §5, no PR
merges without tests covering its behaviour.

---

## 1. What the machine actually has today

Measured, not assumed:

| Thing | State | Consequence |
|---|---|---|
| `rustc` / `cargo` | **1.74.1** (Dec 2023) | Too old. Pin a current stable in PR 0. |
| `rustup` | present, `stable-msvc` default | Update is a one-liner. |
| FFmpeg | ~~gyan.dev git, 2025-06-17~~ → **pinned to `n9.0.1-6-g9d4ca21220`**, vendored at `third_party/ffmpeg/` | Done ahead of PR 0. `tools/fetch-ffmpeg.ps1`, pin in `pin.json`, record in `PINNED.md`. |
| `ffv1_vulkan` **encoder** | present, shaders link — but **produces no file on this machine** | Finding **F6**. Blocks Gate M1. |
| Vulkan FFV1 **decoder** | present as an **hwaccel** on the CPU `ffv1` decoder | F5 withdrawn — see below. |
| MSYS2 | present at `C:\msys64`, **no toolchain installed** | `tools/build-ffmpeg.ps1 -CheckOnly` passes; the build path is unproven. |
| GPUs | NVIDIA RTX 3070 (driver 32.0.15.6094), Intel UHD 630 | Dev box only. The 3070 is not the station GPU; UHD 630 lets us answer the "separate GPU for the UI" question (`00-decisions.md`, Open #2) cheaply. |
| Vulkan runtime | `vulkan-1.dll` present | OK. |
| DeckLink SDK | **not installed** | Blocks all of Track B. |
| MediaInfo CLI | **not installed** | Blocks golden-file tests (`06-…` §2.1 step 2). |
| MediaConch CLI | **not installed** | Blocks the D4 policy gate. |
| MSVC / cmake | no Visual Studio under `Program Files`, no `cmake` on PATH | Blocks the C++ shim build. Needs confirming — Build Tools may live elsewhere. |
| Git remote | `github.com/144a/adapt-av` | Determines what may be vendored (see D3). |

---

## 2. Human prerequisites — needed before the work they block

None of these are things Claude can do. Ordered by when they bite.

| # | Prerequisite | Blocks | Owner |
|---|---|---|---|
| H0 | **Update the NVIDIA driver** (currently dated 2024-08-13) and re-run `tools/verify-ffv1-vulkan.ps1`. Most likely fix for finding F6's crash — cheap, and nothing else should be tried first | Gate M1 | any dev (needs reboot) |
| H1 | `rustup update stable` | PR 0 | any dev |
| ~~H2~~ | ~~Choose the pinned FFmpeg build~~ — **done 2026-08-21**, pinned to `n9.0.1-6-g9d4ca21220` | — | — |
| H3 | Install MediaInfo CLI + MediaConch CLI, and confirm they can be installed on the CI runner | PR 5, PR 9 | engineer |
| H4 | Confirm MSVC Build Tools + cmake are installed (or install them) | PR 4 | any dev |
| H5 | Download the Blackmagic DeckLink SDK (needs a Blackmagic account) and place it at an agreed path | PR 4 (all of Track B) | engineer |
| H6 | Target-station access: GPU model, staging NVMe, 10 GbE share credentials | Gate M1 | engineer |
| H7 | A DeckLink card in the station, plus a deck and a tape with known content | Gate M3 | engineer |
| H8 | MediaConch policies from the client, **or** written confirmation to generate them from the capture specs | Gate M4 — `docs/spec/README.md` lists this as blocking Phase 1 completion | client-facing |

**H5 and H8 are the two that will slip.** Start them today; everything in Track A
proceeds without them.

---

## 3. Decisions needed before PR 0

Four. Each has a recommendation; none should be settled by Claude alone, because each
one is expensive to reverse.

**D1 — Which FFmpeg, and built how. — SETTLED 2026-08-21.**
Pinned to **`n9.0.1-6-g9d4ca21220`** (BtbN mingw-w64 shared build, dated autobuild tag,
SHA-256 verified), vendored at `third_party/ffmpeg/`. `tools/fetch-ffmpeg.ps1` installs
it; `tools/build-ffmpeg.ps1` is the source-build fallback. Rationale and the full
verification record are in `third_party/ffmpeg/PINNED.md`. The original analysis follows
for the record.


`10-phase-1.md` §4 requires a pinned, vendored build and forbids building against a
system FFmpeg. Two options:

- *(a) Pin a published Windows shared build* (gyan.dev `full_build-shared` or BtbN),
  recorded by exact version string and SHA-256, fetched by a script into
  `third_party/ffmpeg/` at setup. Fast. Risk: these are MinGW/GCC-built; Rust on
  `x86_64-pc-windows-msvc` links them through the supplied import libraries, which
  normally works for a pure C ABI but is not free of edge cases (CRT ownership of
  `FILE*`, `av_log` callbacks, allocator crossing).
- *(b) Build FFmpeg from source* with a pinned commit and recorded configure flags.
  Slow to set up, reproducible forever, and removes the ABI question.

**Recommendation: (a) for Phase 1, with (b) written down as the exit if a linking
problem appears.** Pin **FFmpeg 9.0** rather than the currently installed 2025-06
snapshot — `docs/design/01-system-design.md` §1.1 targets 9.0 for first-class Vulkan.
The ABI question gets an explicit smoke test in PR 0 so it fails on day one rather than
in PR 5.

**D2 — Rust libav bindings.**
`06-agent-guardrails.md` §2.5 requires that every libav call be greppable in
`third_party/ffmpeg/include`. That argues for bindgen over a hand-maintained wrapper.

**Recommendation: `rusty_ffmpeg`** (bindgen against the vendored headers, links a
pre-built FFmpeg, version-pinned by feature) over `ffmpeg-next`, whose safe wrapper
lags releases and hides exactly the API surface the guardrail wants visible.

**D3 — What may be committed.**
Is `github.com/144a/adapt-av` public? The DeckLink SDK and FFmpeg binaries should not
be committed either way (size, licence). **Recommendation:** commit the FFmpeg
**headers** only (~2 MB, and the guardrail grep needs them offline); fetch DLLs, import
libs, and the DeckLink SDK via a checksum-verified script into gitignored paths.

**D4 — Where the Phase 1 vocabulary enums live.**
`10-phase-1.md` §4 says build them now; `crates/catalog` is where
`crates/catalog/CLAUDE.md` already puts vocabulary discipline, but Phase 1 has no
database. **Recommendation:** `crates/catalog` containing *only* a `vocab` module and
its snapshot test in Phase 1 — no migrations, no DDL, no queries. Phase 2 grows the
crate around it.

---

## 4. Findings that need fixing before they bite

Five things in the current repo will obstruct the plan. Each is small; each is worse
discovered mid-PR.

**F1 — The golden-file guard blocks the commit that *creates* the goldens.**
`.githooks/pre-push` blocks any change under `tests/golden/` unless
`docs/spec/01-encoding-parameters.md` also changed. PR 5 adds the first expectations
and would be blocked. *Fix in PR 0:* distinguish `git diff --diff-filter=AM` — allow
**added** golden files, block **modified** and **deleted** ones. Adding an expectation
is not the failure mode the guard exists to catch; silently rewriting one is.

**F2 — The guard's path doesn't match Rust layout.**
The hook matches `^tests/golden/`, but a workspace puts tests under
`crates/<name>/tests/`. *Fix in PR 0:* put goldens at repo-root `tests/golden/` and have
the harness read them from `CARGO_MANIFEST_DIR/../../tests/golden`, so the hook, CI, and
the spec text all keep referring to one path.

**F3 — Phase 1 needs UIDs, and UIDs are nominally Phase 2.**
`10-phase-1.md` §1.1 requires the package layout of `03-…` §4, whose directory name is
`<TAPE_UID>_<title-slug>_t<NN>`. That cannot be written without a UID. *Proposal:*
Phase 1 implements **UID generation and validation only** — Crockford base32 body,
modulo-37 check character, prefix dispatch — as pure logic with the mandatory unit tests
from `07-…` §1. No barcodes, no scan router, no persistence. Those stay Phase 2. This is
a scope call for the engineer; it is written here so it is a decision, not a drift.

**F4 — `capture.json` references a data model that does not exist yet.**
`03-…` §6 wants "full transfer record (see `02-data-model.md`)". Phase 1 has no
database. *Proposal:* Phase 1 emits the schema-versioned sidecar with every field it can
truthfully populate and **`null` for every field it cannot** — never a plausible default.
This is invariant 7 (`null` is unknown, `0` is measured) applied to provenance, and it
makes the Phase 2 gap visible in the data rather than hidden.

**F5 — ~~There is no Vulkan FFV1 decoder in the current build.~~ Withdrawn, 2026-08-21.**
This was wrong. I inferred absence from the `-decoders` listing, but Vulkan decoders are
registered as **hwaccels on the CPU decoder**, never as separate entries — so nothing
would ever appear there. `ffmpeg -h decoder=ffv1` reports
`Supported hardware devices: vulkan`. The decode path exists. Gate 2 can measure it.

**F6 — The FFV1 Vulkan encoder does not produce a file on the dev machine.** *(new,
2026-08-21 — full detail in `findings/2026-08-21-ffv1-vulkan.md`)*
Three problems, found while settling D1. The first is resolved; two are open.

- The previously-installed FFmpeg (gyan.dev git, 2025-06-17) could not compile the
  `ffv1_vulkan` shader at all. **Resolved** by pinning 9.0.1 — FFV1 Vulkan landed in
  8.1, so that snapshot simply predated it. This was a version problem, not a missing
  configure flag.
- `ffv1_vulkan` **refuses any 4:2:2 raster whose luma width is not a multiple of 128**
  (verified across eleven widths; exact correlation). 720 is not, so **`ntsc_sd` and
  `pal_sd` cannot use the Vulkan encoder at level 3.** The `-level 4` the error message
  suggests is experimental *and* unstandardised — using it for preservation masters
  would be an archival defect. SD is CPU-only; design §6.8 already anticipated that SD
  has a CPU fallback and HD does not, so the constraint lands on the tolerable side.
- Every raster that *is* accepted then **crashes with an access violation**, HD
  included. Most likely the GPU driver: it is dated **2024-08-13**, two years older than
  the encoder. **Update the driver and re-run the probe before drawing any conclusion.**

**F7 — Two encoding parameters in `01-…` §1 do not survive contact with the build.**
`10-phase-1.md` §4 and `01-…` §1 both say to verify against the pinned build; this is
what that produced. **The spec changes first, then the code** (`CLAUDE.md`).

- **`-coder 1`** is a deprecated compatibility alias on the CPU encoder and **does not
  exist on `ffv1_vulkan`** (valid: `rice=0`, `range_def=-2`, `range_tab=2`). The
  portable spelling of the spec's stated intent — the range coder — is **`-coder 2`**.
- **`-slices 24`** has no Vulkan equivalent: `ffv1_vulkan` takes a slice *grid* via
  `-slices_h` / `-slices_v`. The spec already calls slice count a per-backend tuning
  parameter; this is the concrete shape that takes.

**F8 — The spec's CLI form silently drops colour primaries and field order.** *(new,
2026-08-21 — full detail in `findings/2026-08-21-colorimetry-tagging.md`)*
**The highest-severity finding so far.** Writing `01-…` §2's tagging literally as output
options on an FFV1/Matroska encode produces a file where `color_primaries` is `unknown`,
`color_trc` is absent, and **`field_order` reads `progressive` for interlaced NTSC** —
while `colorspace` and aspect land correctly, so nothing looks obviously wrong. Through
the `setparams` filter, on the identical source, all of them land.

The two tags that vanish are the two the specs name as most dangerous: field dominance
("invisible until someone deinterlaces") and the BT.601/BT.709 confusion. The command
exits 0 and the picture is fine — this is `06-agent-guardrails.md` §1's opening example
happening for real.

Consequences: `01-…` §2 needs a note that the CLI form shows intent, not a working
incantation. PR 5 must set colour properties **on each `AVFrame`, not only on the
`AVCodecContext`**, or it reproduces the bug in Rust. And the golden-file test must
assert tags **read back out of the file**, never that the right flags were passed — a
test written against the inputs would be green today on a wrongly-tagged master.

---

## 5. The pull requests

| PR | Track | Title | Depends on |
|---|---|---|---|
| 0 | A | Workspace, pinned toolchain, vocabularies, enforcement | H1, H2, D1–D4 |
| 1 | A | `qualify`: Gate 1 Vulkan correctness + capability report v1 | 0 |
| 2 | A | `qualify`: Gate 2 storage and network measurements | 0 |
| 3 | A | `qualify`: Gate 2 encode capacity curves and slice tuning | 1 |
| 4 | B | `decklink-shim` skeleton, SDK link assertion, allocator feasibility | 0, H4, H5 |
| 5 | A | `capture-core`: in-process libav FFV1/MKV encode + `loadgen` source + golden harness | 0, H3 |
| 6 | A | `capture-core`: ring buffer, backpressure, dropped-frame contract | 0 |
| 7 | A | `loadgen`: N concurrent synthetic streams to staging | 5, 6, 2 |
| 8 | A | `capture-core`: analysis filter graph, QC events, freeze detection | 5 |
| 9 | A | `capture-core`: package writer, `capture.json`, MediaConch gate, atomic seal | 5, 8, H3 |
| 10 | B | `decklink-shim`: capture, signal, timecode, audio, authoritative drop reporting | 4, 6 |
| 11 | B | `decklink-shim`: Vulkan-visible allocator, or the documented fallback | 10, 5 |
| 12 | A | `qualify`: in-process capacity re-measurement, report v2, coverage ratchet closed | 3, 7 |
| 13 | — | Phase 1 report: acceptance run on real hardware | everything |

PR 6 is pure logic and depends on nothing but the workspace — it can be worked in
parallel with 5 by a second session. PRs 2 and 4 likewise.

---

### PR 0 — Workspace, pinned toolchain, vocabularies, enforcement

**Scope.** Cargo workspace with exactly the Phase 1 crates: `capture-core`, `qualify`,
`loadgen`, `catalog` (vocab module only), plus `native/decklink-shim` as an empty but
buildable target. **Do not create `engine`, `stream-worker`, or `derivative-worker`** —
they are later phases and `CLAUDE.md` says not to build ahead.

- `rust-toolchain.toml` pinning a current stable.
- ~~`tools/fetch-ffmpeg.ps1`, `third_party/ffmpeg/PINNED.md`~~ — **already landed
  2026-08-21**, along with `tools/build-ffmpeg.ps1` (source-build fallback) and
  `tools/verify-ffv1-vulkan.ps1` (the Gate 1 probe). PR 0 inherits them; it only needs
  to wire the fetch script into CI and developer setup.
- **FFI smoke test** (D1's risk): a `#[test]` that calls `avutil_version()` and
  `avcodec_find_encoder_by_name("ffv1_vulkan")` through the bindings and asserts both
  succeed. If MinGW/MSVC linking is going to be a problem, it becomes a problem here.
- Vocabulary enums from `05-vocabularies.md` in `crates/catalog`, with `serde` as the
  exact snake_case strings.
- Fixes F1 and F2 in `.githooks/pre-push`.
- `.claude/hooks/verify-tests.ps1` filled in with real commands.
- CI workflow (`windows-latest`) implementing `07-…` §3.3 gates 1, 2, 3, 5, 6. The
  coverage ratchet (gate 4) is wired but non-blocking until PR 1 sets the baseline.

**Tests.** Vocabulary append-only snapshot test — parses `docs/spec/05-vocabularies.md`,
compares to a checked-in snapshot, fails on any removal or respelling (`06-…` §2.3). FFI
smoke test. A CI job that deliberately modifies a golden fixture and asserts the guard
rejects it, and one that adds a fixture and asserts the guard permits it.

**Discharges.** `10-phase-1.md` §1.3 bullets 3, 5, 6 (partially).

**Reviewer check.** CI is green. `git config core.hooksPath .githooks` then a deliberate
golden edit is refused by the pre-push hook.

---

### PR 1 — `qualify`: Gate 1 Vulkan correctness + capability report v1

Gate 1 first, before any capture code, because per `10-phase-1.md` §3 a Gate 1 failure
changes the design and there is no CPU fallback at HD.

**Scope.**
- Deterministic synthetic reference clip per raster (`ntsc_sd`, `pal_sd`, `hd_1080i`) —
  colour bars plus tone, generated from a seed, not committed as media.
- Encode CPU → `framemd5`; encode Vulkan → decode → `framemd5`; compare. This module is
  the shared one `06-…` §2.2 asks for; PR 5's round-trip test imports it.
- Hardware fingerprint: GPU model, driver version, FFmpeg build string, OS build.
- **Station Capability Report v1** — schema-versioned JSON plus a human-readable render,
  timestamped ISO 8601 UTC with `Z`.
- Persist the Gate 1 verdict keyed to the fingerprint; a fingerprint change invalidates
  it and forces a re-run (acceptance #11).
- Vulkan encoding disabled on a mismatch, **with no engineer override** (design §1.1).

Gate 1 drives the pinned `ffmpeg` binary as a subprocess. This is within D1 — D1's
in-process rule is scoped to the capture path, and correctness is a property of the
bitstream, not of how it was produced.

**Tests.** Round-trip passes on a known-good clip. **Fails** on a deliberately corrupted
bitstream fixture (acceptance #9) — the negative case is the one that matters.
Fingerprint-change invalidation. Report JSON validates against its own schema. Report
renders unknown measurements as `null`, never `0`.

**Discharges.** Acceptance #9, #11. Risk 3.

**Reviewer check.** Run `qualify gate1` on the dev box and on the target station. Read
the report. A mismatch on the station is a Phase 1 *result*, reported loudly — not a bug
to work around.

---

### PR 2 — `qualify`: Gate 2 storage and network measurements

Independent of FFmpeg entirely, so it can proceed in parallel with PR 1.

**Scope.** The write-path primitives live in `capture-core` and are *used* by `qualify`,
so the measurement measures the code capture will actually run — a benchmark of a
different write path is worth nothing.

- Unbuffered aligned writer (`FILE_FLAG_NO_BUFFERING`, sector-aligned, 16–64 MB
  app-managed buffer, large aligned flushes) per design §6.4.
- Sustained write long enough to exhaust an SLC cache, reporting the *post-cliff* rate
  separately from the headline rate.
- 16 interleaved writers vs. 1 sequential.
- Simultaneous write + read.
- Network share write at 1 / 2 / 4 / 8 parallel copy workers.
- Path MTU to the share; SMB signing and multichannel state.

**Tests.** Unit tests for alignment, chunking, and buffer sizing — including the
off-by-a-sector cases. Small-scale integration test in a temp dir that runs in CI.
Long-duration runs marked `#[ignore]` with a documented invocation. A test asserting that
an unmeasurable value serialises as `null`.

**Discharges.** Part of acceptance #14. Risk 4.

**Reviewer check.** Run on the target station against the real staging volume and the
real share. The post-SLC-cliff sustained write number is the one to read: design §6.4
requires ~540 MB/s combined for 16 × SD and ~1.46 GB/s for 8 × HD. A consumer drive will
fail here and that is exactly what this PR exists to reveal.

---

### PR 3 — `qualify`: Gate 2 encode capacity curves and slice tuning

**The design-deciding PR.** Design §6.3b: the HD curve is what picks the GPU.

**Scope.**
- Vulkan FFV1 encode fps at SD and HD, scaled 1 → 2 → 4 → 8 → 16 concurrent.
- CPU FFV1 encode baseline, so the report can state per configuration whether a fallback
  exists (design §6.8 — SD yes, HD no).
- Vulkan FFV1 decode fps, or `null` per finding F5.
- `-slices` sweep per (resolution × backend), validating acceptance against the build
  rather than assuming an integer works (`01-…` §1).
- Predicted sustainable stream count with a stated headroom percentage.
- The report states plainly that these are **subprocess-measured** and will be
  re-measured in-process in PR 12.

**Tests.** Sweep logic and the prediction arithmetic are pure logic — unit tested,
including the degenerate cases (zero successful runs, a backend absent). Measurement runs
themselves are `#[ignore]`. Snapshot test on the report renderer.

**Discharges.** Acceptance #10 (predicted-vs-actual is closed in PR 12). Risks 2, 5.

**Reviewer check — GO/NO-GO on the GPU.** Does the candidate GPU sustain 8 × HD
realtime with headroom? If not, `10-phase-1.md` §3 says the ceiling moves and the encoder
choice may change. **Stop and re-plan rather than continuing to PR 5.**

---

### PR 4 — `decklink-shim` skeleton, SDK link assertion, allocator feasibility

Starts as soon as H4 and H5 land. If the SDK will not link, `native/decklink-shim/CLAUDE.md`
is explicit: say so and stop. That is a reportable Phase 1 result.

**Scope.**
- Build integration (cmake or `cc`) for the C++ shim, with a **compile-time assertion
  that the real SDK is linked** in non-`mock-hardware` builds (`07-…` §4). A release
  build that silently used a mock must be impossible.
- C ABI surface declared for what `native/decklink-shim/CLAUDE.md` requires: signal
  present, detected format, genlock, VITC/LTC/RP188, embedded audio channel count,
  authoritative drop count, frame arrival timestamps. Every one of them able to report
  **unknown** distinctly from zero.
- RAII wrappers for COM interface pointers; no raw `IDeckLink*` crosses the FFI boundary.
- `MockDeckLink` behind the `mock-hardware` feature, named unmistakably.
- **A written feasibility finding on `IDeckLinkMemoryAllocator` supplying Vulkan-visible
  buffers**, from the SDK headers plus a standalone Vulkan external-memory experiment
  (`VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT` or the Win32 equivalent). Committed
  to `docs/plan/findings/` — this is risk 1 and it changes the HD budget.

**Tests.** Compile-time SDK assertion has a CI job proving it fails without the SDK.
Unknown-vs-zero is unit tested on the Rust side against the mock. A documented manual
hardware procedure, per `07-…` §1. No coverage target on this crate.

**Discharges.** Risk 1 (feasibility; proof lands in PR 11).

**Reviewer check.** Read the allocator finding. If it is negative, re-check the 8 × HD
budget before PR 11 is planned.

---

### PR 5 — `capture-core`: in-process libav encode + `loadgen` source + golden harness

The largest PR in the plan, and deliberately so: an encode path without golden files is
the exact thing `06-agent-guardrails.md` §2.1 exists to prevent, so they ship together.

**Scope.**
- Vulkan device and frames contexts (`AV_HWDEVICE_TYPE_VULKAN`, `AVHWFramesContext`,
  `AV_PIX_FMT_VULKAN`, `sw_format = yuv422p10le`), with a selectable CPU path.
- FFV1 encode with exactly the parameters in `01-…` §1. `-slices` from the qualification
  report, not a constant.
- Matroska muxing with the per-raster tagging of `01-…` §2 and the embedded provenance
  tags of `03-…` §5.
- `framemd5` and whole-file SHA-256 computed on the write path, not in a second pass.
- The synthetic frame source lands in `crates/loadgen` now, not in PR 7, so that it is
  the default test fixture from the first encode — `06-…` §2.6.
- Golden-file harness: encode → `mediainfo --Output=JSON` → normalise volatile fields →
  compare to `tests/golden/`.
- UID generation and validation per finding F3.

**Tests.**
- **Golden expectations for `ntsc_sd`, `pal_sd`, `hd_1080i`.** These are the guard on
  720×486, bottom-field-first on NTSC, `bt709` transfer on SD, and the DAR tagging.
- framemd5 round-trip, importing PR 1's module.
- UID check-character unit tests including every rejection path.
- Provenance tags read back and compared field by field.
- Golden files are **added**, which F1's amended guard permits.

**Discharges.** Acceptance #2, #3 (tags half), #12/#13 prerequisites.

**Reviewer check.** Open a produced `.mkv` in MediaInfo by hand and read the colorimetry,
field order, aspect, and frame rate against `01-…` §2. Confirm the golden files encode
those values rather than whatever the encoder happened to emit.

---

### PR 6 — `capture-core`: ring buffer, backpressure, dropped-frame contract

Pure logic, no FFI. Parallelisable with PR 5.

**Scope.** Pooled pre-allocated buffers, no allocation in the frame callback. High-water
marks with the escalation of design §D2: drop preview → alert → log. Per-frame drop
accounting with timecode. QC failure on any ring overflow. No `.unwrap()`, `.expect()`,
`panic!`, `todo!`, or `unimplemented!` anywhere reachable from the callback.

**Tests.** The named invariant tests from `06-…` §2.4:
- Induce overflow; assert **an event per dropped frame, each with a timecode**, and that
  the transfer's QC fails.
- Induce pressure short of overflow; assert preview drops, capture does not, and zero
  frames are lost.
- Assert no allocation on the callback path (a counting allocator in the test harness).

**Discharges.** Invariant D6.1. Acceptance #6, #7 at unit level; the induced-disk-stall
form of both lands in PR 7.

**Reviewer check.** Read the overflow test and satisfy yourself it asserts *per-frame*
records, not an aggregate counter. An aggregate count is exactly the silent-drop failure
the invariant forbids.

---

### PR 7 — `loadgen`: N concurrent synthetic streams to staging

**Scope.** 1 → 16 synthetic SD streams and 1 → 8 HD, each through the real ring buffer,
real encode, and real write path. Configurable duration. Reports per-stream drops, ring
high-water marks, sustained throughput, and the staging fill curve. Induced-disk-stall
mode for acceptance #6 and #7.

**Tests.** Short multi-stream runs in CI (2 streams, seconds). One-hour 16 × SD and
8 × HD runs marked `#[ignore]` with documented invocation. Induced-stall tests asserting
the D6.1 contract end to end, not just in the ring buffer's unit tests.

**Discharges.** Acceptance #6, #7, #12, #13, #14.

**Reviewer check — the throughput gate.** Run both one-hour soaks on the target station.
Zero drops is the bar, and "zero" means the event log is empty, not that a counter reads
zero. Compare sustained throughput against PR 3's prediction: acceptance #10 requires
within ~15%.

---

### PR 8 — `capture-core`: analysis filter graph, QC events, freeze detection

**Scope.** In-process `libavfilter` graph fed from the same ring buffer as the encoder —
`signalstats`, `freezedetect`, `blackdetect`, `astats`, `silencedetect`, `ebur128`,
`cropdetect`. Per-spec thresholds, not globals. Events emitted using the exact
`transfer_event.kind` strings from `05-…` §3, and QC conditions using `05-…` §11 —
Phase 1 emits final vocabulary so Phase 2 inherits real data rather than a translation
layer (`10-phase-1.md` §4).

`freezedetect` gets the attention: it is the primary video-path dropout signal because a
frame synchroniser hides real dropout behind a valid SDI stream (design §1.2). Starting
threshold `n=0.001:d=2`, calibrated per format.

**Tests.** Synthetic frozen input produces `freeze_begin` / `freeze_end` with correct
timecodes (acceptance #8). Synthetic black, silence, and clipping produce their events.
Threshold evaluation is pure logic — branch-covered, including the boundary. A test
asserting every emitted string is a member of the vocabulary snapshot.

**Discharges.** Acceptance #8.

**Reviewer check.** Feed a clip that freezes at a known timecode and confirm the reported
timecode is right, not merely present.

---

### PR 9 — `capture-core`: package writer, `capture.json`, MediaConch gate, atomic seal

**Scope.** The package layout of `03-…` §4 written to a temp name and **atomically
renamed only after it is complete and verified** (invariant D6.3). `capture.json` per
`03-…` §6 and finding F4, written last so it can record the final checksum and outcome.
`mediainfo.json`, `checksums.sha256`, MediaConch run on close with the transfer marked
`qc_reject` and the report attached on failure — enforced here, in the engine, not in a
UI that does not exist yet (D4).

**Tests.**
- Invariant D6.3: kill mid-write; assert **nothing** exists at the final path.
- MediaConch failure marks `qc_reject` and blocks completion; a passing policy permits it.
- `capture.json` round-trips; unknown fields serialise as `null`, and a test asserts no
  field is silently defaulted.
- Path-length validation against the 255-character limit (`03-…` §4).
- Slug derivation: ASCII, `[a-z0-9-]`, collapsed runs, 64-char truncation, transliterated
  accents — pure logic, branch-covered.

**Discharges.** Acceptance #1, #3, #5 (software half). Invariant D6.3.

**Reviewer check.** **Cut power to the machine mid-capture** — acceptance #5 says by
actually cutting power, not `SIGKILL`. Confirm the resulting MKV plays and is salvageable,
and that no partial package appears at a final path.

---

### PR 10 — `decklink-shim`: capture, signal, timecode, audio, drop reporting

**Scope.** Real SDI capture of video plus embedded PCM into the PR 6 ring buffer.
Signal-present, detected format, genlock, per-frame VITC/LTC/RP188, embedded channel
count, and the card's authoritative drop count surfaced honestly — unknown as unknown.

**Tests.** Hardware tests marked `#[ignore]` with a documented procedure. Everything
above the FFI boundary tested against `MockDeckLink` behind `mock-hardware`. A test
asserting the card's drop count reconciles with the ring buffer's accounting, and that a
discrepancy is itself an error rather than a silently preferred number.

**Discharges.** Acceptance #4. Feeds #1.

**Reviewer check.** 30-minute SD capture from a real deck (acceptance #1). Decode with
zero errors, `framemd5` verifies, audio at 24-bit/48 kHz with the declared channel
mapping and no resampling.

---

### PR 11 — `decklink-shim`: Vulkan-visible allocator, or the documented fallback

**Scope.** Implement `IDeckLinkMemoryAllocator` handing the card Vulkan-visible buffers,
per D1. **If PR 4's finding was negative, this PR instead documents the extra host copy,
measures its cost at 8 × HD, and re-derives the budget** — that is a legitimate and
expected outcome, not a failure.

**Tests.** Zero-copy asserted by measurement, not by assumption: a test that counts host
copies per frame, or measures memory bandwidth against a baseline. Hardware tests
`#[ignore]`.

**Discharges.** Risk 1, conclusively.

**Reviewer check.** Compare 8 × HD headroom with and without the allocator. This number
decides whether the HD ceiling in D5.1 survives.

---

### PR 12 — `qualify`: in-process capacity re-measurement, report v2

**Scope.** Re-measure the Gate 2 encode curves through the real in-process libav path
from PR 5 rather than the subprocess used in PR 3, and note both in the report. Close
acceptance #10 by comparing prediction against PR 7's observed sustained rates. Establish
the coverage baseline and make the ratchet blocking (`07-…` §2, §6).

**Tests.** Prediction-vs-actual comparison is itself a test with the ~15% bound
(acceptance #10). Coverage baseline checked in; CI fails on a decrease.

**Discharges.** Acceptance #10. `10-phase-1.md` §1.3 coverage bullet.

---

### PR 13 — Phase 1 report

Not code. The report `10-phase-1.md` §3 demands: each of the five risks answered
explicitly, all fourteen acceptance criteria with evidence, the Station Capability Report
from the target station, and the hardware test log. Updates `docs/spec/CURRENT_PHASE`
only after a human accepts.

---

## 6. The human gates

| Gate | After | Who runs what | Pass condition |
|---|---|---|---|
| **M0 — Foundation** | PR 0 | CI on the PR; install the hook and try a golden edit | CI green; guard refuses a modified golden, permits an added one; FFI smoke test links |
| **M1 — Hardware go/no-go** | PRs 1, 2, 3, 4 | `qualify gate1` and `qualify gate2` on the **target station** | Gate 1 passes. 8 × HD encode sustains realtime with headroom. Post-SLC-cliff staging write ≥ the design §6.4 numbers. Allocator finding read and accepted. **This gate can stop the project's current design — that is what it is for.** |
| **M2 — Synthetic pipeline** | PRs 5, 6, 7, 8, 9 | One-hour 16 × SD and 8 × HD soaks; MediaInfo on a produced master; a real power-cut test | Zero drop events. Tags match `01-…` §2 by inspection. Power-cut MKV plays. No partial package at a final path. |
| **M3 — Real capture** | PRs 10, 11, 12 | 30-minute SD capture from a deck; frozen-input test; induced stall | Acceptance #1, #4, #6, #7, #8 on hardware. Prediction within ~15% of observed. |
| **M4 — Phase close** | PR 13 | Engineer reads the report | All five risks answered. MediaConch policies resolved (H8). A human — not CI — declares Phase 1 done. |

M1 is the one that matters most. Everything from PR 5 onward assumes the answers it
produces, and `docs/spec/README.md` forbids starting Phase 2 until two of its risks are
resolved.

---

## 7. What this plan deliberately does not build

`engine`, `stream-worker`, `derivative-worker`, the Qt/QML UI, the WebSocket contract,
the shared-memory preview path, any database or migration, projects, sub-projects, tapes,
barcodes, the scan router, roles, audit, transport drivers, auto-stop, derivatives, and
the delivery queue to the share.

Some of those are tempting because the specs for them already exist
(`02-data-model.md`, `04-engine-ui-contract.md`). They are still later phases.
`10-phase-1.md` §4 is explicit about why the data model in particular must wait: forcing
it now produces a schema shaped by hardware experiments rather than by the domain.

---

## 8. Risk register

| Risk (`10-phase-1.md` §3) | Answered by | Gate | If it fails |
|---|---|---|---|
| `IDeckLinkMemoryAllocator` supplies Vulkan-visible buffers | PR 4 finding, PR 11 proof | M1, M3 | Extra host copy; re-derive the 8 × HD budget before PR 11 |
| Vulkan FFV1 sustains 8 × HD realtime | PR 3, confirmed PR 12 | **M1** | The HD ceiling moves; GPU sizing and possibly the encoder choice change. Stop before PR 5. **Currently blocked by F6: the encoder crashes before any rate can be measured.** |
| Vulkan FFV1 round-trips bit-exact | PR 1 | **M1** | Vulkan disabled; HD becomes impractical — there is no CPU fallback at HD (design §6.8). **Unmeasurable until F6 clears** — a crash is a stronger negative than a mismatch |
| Vulkan encoder accepts the Phase 1 rasters | **answered 2026-08-21** | — | **Partly no.** 720-wide SD is refused at level 3 (F6). SD is CPU-only; HD is unaffected by this particular constraint |
| Staging sustains rates with cache exhausted | PR 2, confirmed PR 7 | M1, M2 | Different drive class, or stripe wider |
| One slice count suits both backends | PR 3 | M1 | Per-backend slice tuning in the spec model — cheap, but it must be modelled |

Two further risks this plan carries, outside that table:

- **MinGW-built FFmpeg linked from MSVC Rust** (D1). Mitigated by the PR 0 smoke test:
  it fails on day one or not at all.
- **H5 and H8 slipping.** Track A absorbs an SDK delay entirely. H8 — the MediaConch
  policies — blocks only Phase 1 *closure*, but it blocks it absolutely, so it needs
  starting now rather than at M4.
</content>
