# Phase 1 — Prove the Hardware Envelope

**Status:** ready to implement · **Date:** 2026-08-20

The only phase specified in detail. Specifying Phase 5 now would guarantee it's wrong by the time anyone reads it.

**Goal:** one stream, end to end, plus the Station Qualification tool. Phase 1 exists to answer hardware questions before any UI or data-model work is built on assumptions.

**Explicitly not in Phase 1:** projects, sub-projects, tapes, barcodes, operator UI, database, multi-stream, VTR control, derivatives.

---

## 1. Deliverables

### 1.1 Capture core (single stream)

DeckLink SDI → ring buffer → FFV1/MKV master + sidecars, via libav in-process (D1).

- DeckLink SDK capture of video + embedded PCM audio, with signal-present, detected format, genlock, per-frame timecode (VITC/LTC/RP188), and authoritative dropped-frame reporting.
- **Vulkan-visible capture buffers via `IDeckLinkMemoryAllocator`** so frames land in memory the encoder can address without an intermediate host copy. This is the load-bearing implementation detail of D1 — if it proves impractical, say so early and loudly, because it changes the HD story.
- Ring buffer with high-water marks. Invariant D6.1: capture frames never dropped silently.
- FFV1 encode per `01-encoding-parameters.md` §1, Vulkan backend with CPU fallback selectable.
- Matroska muxing with full source-format tagging (`01-…` §2) and embedded provenance tags (`03-…` §5).
- `framemd5` and whole-file SHA-256 generated on the write path.
- Analysis filters (`01-…` §4) producing per-frame stats, with `freezedetect` explicitly included — it's the primary dropout signal (design §1.2).
- Package written per `03-…` §4, including `capture.json`.
- MediaConch validation on close (D4).

### 1.2 Station Qualification tool

Per design §1.1. CLI is fine for Phase 1; it gets a UI in Phase 3.

**Gate 1 — Correctness (blocking, no override).** Encode a bundled reference clip on the Vulkan path, decode, compare `framemd5` against a CPU-encoded reference. Mismatch disables Vulkan encoding on the machine. Persist the result fingerprinted to GPU model, driver version, and FFmpeg build.

**Gate 2 — Capacity (measured, advisory).** Everything in design §1.1's table, notably:
- Vulkan FFV1 encode fps at SD and HD, scaled 1 → 8 → 16 concurrent. **The HD curve is the measurement that picks the GPU** — HD is ~5× the SD load at half the stream count.
- Vulkan FFV1 decode fps.
- CPU encode baseline (determines whether a fallback exists per configuration — see design §6.8).
- Staging **simultaneous** write + read, run long enough to exhaust any SLC cache. A short benchmark measures the cache, not the drive.
- Staging write with 16 **interleaved** writers vs. 1 sequential — validates write-buffer sizing.
- Network share write at 1 / 2 / 4 / 8 parallel copy workers.
- Path MTU to the share, SMB signing and multichannel state.
- **Optimal `-slices` per (resolution × backend)** — a tuning parameter, not a constant (`01-…` §1).

Output: a **Station Capability Report** (JSON + human-readable), timestamped and hardware-fingerprinted.

### 1.3 Test infrastructure and enforcement

Per `07-testing-requirements.md` §6 — a phase does not close with its enforcement unbuilt.

- Golden-file encoding harness plus first expectations for `ntsc_sd`, `pal_sd`, `hd_1080i`. The encode path is what generates them, so this phase owns it.
- framemd5 round-trip test, shared with the Vulkan correctness gate.
- Vocabulary append-only snapshot test.
- Coverage baseline once the pure-logic modules exist.
- Fill in `.githooks/pre-push` and `.claude/hooks/verify-tests.ps1` with real commands.
- CI workflow implementing `07-testing-requirements.md` §3.3, including the golden-file and vocabulary guards.

### 1.4 Synthetic load generator

Replays or synthesises N concurrent streams without capture hardware attached. Needed to exercise storage and encode paths before 16 channels of hardware exist, and it becomes the regression harness for every later phase.

---

## 2. Acceptance criteria

Phase 1 is done when all of these hold on real target hardware.

**Capture correctness**
1. A 30-minute SD capture produces a package whose master decodes with zero errors and whose `framemd5` verifies.
2. Colorimetry, field order, aspect, and frame rate in the output match `01-…` §2 exactly for `ntsc_sd`, `pal_sd`, and `hd_1080i`, confirmed via MediaInfo.
3. Embedded provenance tags are present and correct; `capture.json` round-trips.
4. Audio: declared channel count captured at 24-bit/48 kHz, channel mapping honoured, no resampling.
5. A capture killed by hard power loss leaves a **playable, salvageable** MKV. Test by actually cutting power, not by SIGKILL.

**The dropped-frame contract (D6.1)**
6. Under induced disk stall, the system drops preview and logs pressure — and captures zero frames dropped.
7. Under stall severe enough to overflow the ring, every dropped frame is logged with a timecode and the transfer is marked QC-failed. **No silent drops under any induced condition.**

**Freeze detection**
8. Feeding a frozen frame (input pulled upstream of a frame synchroniser, or simulated) produces `freeze_begin` / `freeze_end` events with correct timecodes.

**Qualification**
9. Gate 1 passes on target hardware, and *fails correctly* when pointed at a deliberately corrupted bitstream.
10. Gate 2 produces a capability report whose predicted stream count is within ~15% of what the load generator actually sustains.
11. Re-running after a GPU driver change produces a new report and re-triggers Gate 1.

**Throughput**
12. Load generator sustains 16 × SD to staging with zero drops for one hour.
13. Load generator sustains 8 × HD to staging with zero drops for one hour.
14. Staging sustains capture writes plus concurrent reads at the rates in design §6.4 with the SLC cache exhausted.

---

## 3. Open risks this phase must resolve

Report on each explicitly. These are the reasons Phase 1 exists.

| Risk | If it doesn't hold |
|---|---|
| `IDeckLinkMemoryAllocator` can supply Vulkan-visible buffers | Extra host copy per frame; re-check the 8 × HD budget |
| Vulkan FFV1 encode sustains 8 × HD realtime on candidate GPU | The 8-HD ceiling moves; GPU sizing and possibly the encoder choice change |
| Vulkan FFV1 output round-trips bit-exact on target driver | Vulkan encoding disabled; HD becomes impractical (no CPU fallback at HD) |
| Staging sustains rates with cache exhausted | Different drive class, or stripe wider |
| Slice count that suits CPU also suits Vulkan | Per-backend slice tuning in every spec — cheap, but must be in the model |

**Any of these failing changes the design.** Report before building on top.

---

## 4. Implementation notes

**Repo layout** — see `CLAUDE.md`. Phase 1 lives in `crates/capture-core`, `crates/qualify`, `crates/loadgen`, plus a C++ shim in `native/decklink-shim`.

**FFmpeg is pinned and vendored.** Record the exact version and build flags; the qualification report references it. Do not build against a system FFmpeg.

**Write-path specifics from design §6.4:**
- Per-stream write buffers of 16–64 MB, flushed in large aligned chunks. Sixteen interleaved writers look like random I/O to the drive without this — it's a significant multiplier, not a micro-optimisation.
- Unbuffered writes (`FILE_FLAG_NO_BUFFERING`, sector-aligned) so 1–5 TB/hour doesn't balloon the Windows system file cache and starve the ring buffers.

**No database in Phase 1.** Write packages and reports to disk. The data model arrives in Phase 2; forcing it early will produce a schema shaped by hardware experiments rather than by the domain.

**Do build the vocabulary enums now** (`05-vocabularies.md`) — events and failure causes emitted in Phase 1 should already use the final strings, so Phase 2 inherits real data rather than a translation layer.
