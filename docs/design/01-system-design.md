# adapt-av — System Design Review

**Status:** design proposal, pre-implementation · **rev 4**
**Date:** 2026-08-20
**Scope:** multi-channel SDI videotape digitization station — up to **16 concurrent SD** or **8 concurrent HD** streams

**Changes in rev 2** — sub-projects under client projects; SD *and* HD in scope with an engineer-facing hardware qualification tool; DV/bitstream transfer descoped; single network share with separate master/access directories; **access copies moved from inline fan-out to a deferred, operator-triggered, preemptible job queue** with a designed seam for a future remote worker; all-SDI input with embedded PCM audio; 1-screen and 2-screen operator layouts.

**Changes in rev 3** — local NVMe staging → 10 GbE network copy confirmed as the storage path. §6 rewritten as a full storage-and-network design: sustained-write requirements (and the consumer-SSD trap), interleaved-writer I/O patterns, verification strategy, queue priority, admission control, and a PCIe lane-budget finding that constrains platform choice.

**Changes in rev 4** — design ceilings fixed at **16 × SD and 8 × HD**. Both fit inside 10 GbE in realtime, which retires backlog, drain windows, and the staging retention conflict entirely; §6 re-derived throughout. Staging sizing becomes an outage-resilience question (~24 TB). Adds GPU sizing (HD is ~5× the SD load and has no CPU fallback), a link-budget-driven choice between inline and deferred read-back verification, and a recommendation to separate the encode GPU from the display GPU.

---

## 0. Vocabulary

Using your terms throughout: a **transfer** is one capture session of one tape (what rev 1 called a "pass"). A tape may have multiple transfer attempts. **Derivative** means an access copy generated after the fact from a master.

---

## 1. Reality checks

### 1.1 GPU FFV1 is real — and qualification becomes a shipped feature

FFmpeg ships a Vulkan compute-shader FFV1 **encoder and decoder**, vendor-neutral across AMD/NVIDIA/Intel. The decoder covers Level 3/4, Golomb and all Range coding variants, all pixel formats; the encoder has been through at least one major optimization pass (~35% AMD, ~50% NVIDIA from a cached entropy-coder writer). As of FFmpeg 9.0 (August 2026) Vulkan is a first-class encode/decode/filter backend. ([Khronos](https://www.khronos.org/blog/video-encoding-and-decoding-with-vulkan-compute-shaders-in-ffmpeg), [Phoronix](https://www.phoronix.com/news/FFmpeg-Faster-FFV1-Vulkan-Enc), [ffmpeg-devel](https://ffmpeg.org/pipermail/ffmpeg-devel/2025-March/340883.html))

You asked for a general Vulkan test available to the engineer during setup, with the configuration call left to their judgement. That's the right instinct, and it deserves to be a real subsystem rather than a debug button. Proposed: **Station Qualification**.

**Two independent gates, reported separately:**

**Gate 1 — Correctness (pass/fail, blocking).** Encode a bundled reference clip on the Vulkan path, decode it, compare `framemd5` against a CPU-encoded reference. FFV1 is lossless, so a mismatch means a driver or shader bug — which produces a *plausible file that silently doesn't round-trip*. That is the one failure mode you cannot allow. Fail this and Vulkan encoding is disabled on the machine, full stop, no engineer override. Re-run automatically when the GPU, driver version, or FFmpeg build changes.

**Gate 2 — Capacity (measured, advisory).** Measure and report:

| Measurement | Why |
|---|---|
| Vulkan FFV1 encode fps @ SD and @ HD, 1 stream | Baseline |
| Same, scaled to 2/4/8/16 concurrent | Reveals where the GPU saturates — rarely linear |
| Vulkan FFV1 **decode** fps | Drives verify pass and derivative-queue read speed |
| CPU FFV1 encode fps (fallback baseline) | Tells you the cost of the belt-and-braces option |
| Staging **simultaneous** write + read, run long enough to exhaust any SLC cache | The real workload. A short benchmark measures the cache, not the drive (§6.4) |
| Staging write throughput with 16 **interleaved** writers vs. 1 sequential | Reveals whether write buffering is sized correctly (§6.4) |
| Network share sustained write, at 1/2/4/8 parallel copy workers | A single stream never saturates 10 GbE (§6.5) |
| Path MTU to the share, and SMB signing/multichannel state | Catches a half-deployed jumbo-frame config at install, not in month three |
| Capture card ingest headroom | Confirms PCIe lanes aren't shared badly (§6.7) |

Output is a **Station Capability Report**: *"this machine sustains N SD or M HD streams at X% headroom"* — timestamped, fingerprinted to the hardware and driver versions, stored against the station record, and visible in analytics.

**Then the engineer decides.** If they configure beyond qualified capacity, warn clearly at save time and at pre-flight — but allow it. Record that the configuration exceeds qualification, so when a station starts dropping frames six months later the report explains why in one click.

Keep `encoder: vulkan | cpu` as a **per-capture-spec, auditable choice** recorded in every transfer record — not a global performance toggle.

### 1.2 All-SDI input simplifies a lot — and quietly breaks one QC assumption

With everything arriving as SDI and analog decks passing through a frame synchronizer upstream, several things get easier: signal format is reliably auto-detected, audio is embedded PCM (no separate A/D path), and there's no analog capture card variance to manage.

**But the frame synchronizer changes what signal loss looks like.** A frame sync's job is to output a clean, continuously locked signal. When its input drops out, it doesn't pass through the dropout — it typically **freezes the last good frame** or emits clean black, and keeps the SDI output perfectly valid. Your capture card sees a healthy signal the entire time.

Consequences:

- **Video-path dropout detection becomes unreliable.** You cannot infer tape dropout from the SDI stream the way you could from a raw analog capture.
- **RS-422 control-track status becomes the primary dropout signal**, not a supplementary one. This raises the priority of the transport driver layer (§2.D6) — it's now load-bearing for QC, not just convenience.
- **Freeze-frame detection becomes a first-class QC metric.** Consecutive identical (or near-identical) frames almost certainly means the frame sync is holding up a lost input. Detect it, log it with timecode, and surface it as an amber condition. This is now one of your most valuable QC signals.
- **Auto-stop must include freeze as a condition** (§8) — a frozen frame sync output on a black frame is exactly what end-of-tape looks like downstream.

Worth writing into the operator documentation too: "the picture looks fine" is not evidence the tape is playing.

### 1.3 Staging, and the retention rule that pays for itself

Confirmed: capture to a local NVMe/PCIe SSD, then copy to the share over 10 GbE. Never capture directly to the share — one switch renegotiation costs you a transfer. Full throughput, sizing, and hardware analysis of this path is in §6.

The share holds two directories, resolved per sub-project:

```
<share>/<project>/<subproject>/masters/
<share>/<project>/<subproject>/access/      (only if the sub-project specifies derivatives)
```

**Staging retention:** purge a file once the master is verified at the destination. Derivative jobs (§2.B1) **prefer** a still-resident local copy and fall back to reading from the share when the master has aged out — a preference, not a constraint. §6.3 shows why the stricter "hold until derivatives complete" rule isn't worth its capacity cost at these stream counts.

---

## 2. Design elements

### A. Signal & content integrity

**A1. Audio — embedded SDI PCM, but the mapping still needs to be explicit.**
Simpler than rev 1 assumed, but not automatic. The capture spec must declare **which embedded channels are captured and what each one means** — program L/R, ambient, commentary, unused. Betacam SP decks routinely put program on Ch1/2 and something entirely different on Ch3/4, and that knowledge lives in the sub-project setup, not in the operator's head.

- Capture at the source: 24-bit / 48 kHz PCM. Never resample, never dither the master.
- Declare channel *count* per spec and pre-flight against what the SDI stream actually carries — a mismatch (expecting 4, receiving 2) is a hard stop.
- Per-channel telemetry: true-peak, RMS, silence detect, clip counter, and phase/mono-compatibility on declared stereo pairs.

**A2. Colorimetry, field order, and aspect are enforced by the capture spec, not the operator.**
The number-one archival defect is wrong metadata tagging: BT.601/SMPTE 170M vs BT.709, field dominance (SD is essentially always bottom-field-first; HD is top), 4:3 vs 16:9 flagging, and pixel aspect ratio. Hard-code these per source format in the spec and write them into the container. Operators never see these controls. Since sub-projects group tapes of one format captured one way, the sub-project is exactly the right place for this to live.

**A3. Timecode.** VITC/LTC and RP188 off the SDI stream. Record starting TC, log every **discontinuity** with wall-clock, and store the TC↔frame mapping in the sidecar. This is how a QC note maps back to a physical tape position, and how you discover a tape holds more than one recording.

**A4. Dropped-frame accounting as a hard contract.** The capture card knows. Report every drop with its timecode and reason; make zero unexplained drops a pass/fail gate. If you build one thing off this list, build this.

**A5. Fixity at three levels.**
- `slicecrc=1` on FFV1 — per-slice CRC inside the bitstream, detects corruption at frame granularity forever.
- `framemd5` sidecar generated during capture — lets you prove a later copy decodes identically without touching the original.
- Whole-file SHA-256 at close, re-verified after the move to the share.

**A6. Freeze detection.** Promoted from "nice to have" to core QC by §1.2. Consecutive-identical-frame runs, logged with timecode and duration, thresholded per spec.

**A7. Segment markers.** One keypress (or foot pedal) drops a marker mid-transfer; markers become Matroska chapters and sidecar entries. Nearly free, and it preserves "program ends here, the rest is off-air junk" knowledge that's otherwise lost.

### B. Output & delivery

**B1. Derivatives are a deferred, preemptible job queue — this replaces rev 1's inline fan-out.**

Your model is better than mine for this workload: captures get 100% of the machine, and transcoding happens on idle time. But it needs to be designed as a real queue, not a batch script.

**The queue:**
- Completing a transfer enqueues one derivative job per derivative spec on the sub-project (zero jobs if the sub-project specifies none).
- Jobs carry: source master path, derivative spec version, destination, priority, state, attempt count, last error.
- Operator sees a **queue view**: pending / running / failed / done, with per-job progress and the ability to reprioritize, retry, or cancel.

**The interlock — state it as a station-level state machine:**

```
IDLE ──start transfer──▶ CAPTURING ──all transfers end──▶ IDLE
  │                          ▲
  └──operator runs queue──▶ DERIVING ──┘ (preempted)
```

- Starting the derivative queue is **blocked** while any transfer is active. (Your requirement.)
- Starting a transfer while deriving **preempts** — the running job is killed and requeued, capture starts immediately. Derivatives are regenerable, so losing partial work is free, and the operator never has to think about ordering or wait for a transcode to finish before loading a tape. **I'd recommend this over blocking; flagging it as your call.**
- Preemption is logged, so a job that's been preempted eleven times shows up as a scheduling problem rather than silently never finishing.

**B2. The remote worker seam — design it now, it's nearly free.**

You've named the future explicitly: offload derivative generation to a dedicated server. Build the queue with a **claim/lease model** from day one and that future costs you almost nothing:

- Job rows have `claimed_by`, `claimed_at`, `lease_expires`.
- A worker atomically claims a job, renews its lease while working, and marks it done.
- A worker that dies lets its lease expire; the job returns to pending automatically.

The dedicated server is then *literally the same worker binary*, pointed at the same database and the same share, with the capture-interlock check disabled. No architecture change, no migration. The only real addition later is a per-worker capability declaration (does this worker have a GPU? which codecs?) so jobs route sensibly.

**B3. Derivative specs live on the sub-project, and changing one means regeneration.**
A sub-project declares one **capture spec** (the master) and **N derivative specs** (access copies). Because specs are versioned and immutable (§C1), editing a derivative spec creates version N+1 — and you'll want to regenerate the access copies for tapes already captured. So the queue needs **bulk enqueue for a sub-project**: "regenerate all access copies under spec v3." This falls straight out of the model; build it with the queue, not later.

**B4. Deinterlacing belongs to the derivative spec, and the method matters.**
Masters stay interlaced, always. Access copies typically get deinterlaced. Put the flag and method on the derivative spec, and take field order from the master's own tagging rather than re-detecting it. For archival access copies, **`bwdif`** is the sensible default — noticeably better than `yadif` at similar cost. Offer field-doubling vs. frame-rate-preserving as an explicit choice; they produce very different files and clients care.

**B5. The output is a package, not a file.**

```
<UID>_<title-slug>_<transfer-nn>/
  <UID>_....mkv                  preservation master (FFV1)
  <UID>_....framemd5             frame-level fixity
  <UID>_....qctools.xml.gz       QC analysis (see B7)
  <UID>_....capture.json         full machine-readable transfer record
  <UID>_....mediainfo.json       as-built technical metadata
  <UID>_....operator-notes.txt   free text
  checksums.sha256
```

Access copies land in the sibling `access/` tree, named to correlate. Version this layout.

**B6. Embedded technical metadata.** Write the digitization chain into Matroska tags: source format, tape UID, VTR make/model/serial, TBC/frame sync, capture card and channel, software version, spec version hash, operator, timestamp. The file must be self-describing once separated from your database — and it will be.

**B7. QCTools-compatible output.** Emit `.qctools.xml.gz` from `signalstats` + `astats` data you're already computing. Low cost, and it makes your output immediately interoperable with the tooling every AV archivist already uses.

**B8. MediaConch policy gate.** Each capture spec carries a policy; every finished master is validated against it automatically, and **a file that fails policy cannot be marked complete**. This is what turns your admin/operator lockdown from a hope into an enforced invariant.

### C. Configuration & governance

**C1. Specs are immutable and versioned.** Editing publishes version N+1 with a content hash. Every transfer stores the spec version ID **and a fully resolved snapshot of the effective settings** — so editing a spec in 2028 doesn't retroactively falsify what you claim about a capture made today. Enable/disable is a flag on a version; "copy" is a fork. This applies to both capture specs and derivative specs.

**C2. Sub-project is the unit of consistency.** Since a sub-project is by definition "these tapes, this format, captured this way," it's the natural home for: the capture spec, derivative specs, naming convention, destination subdirectories, QC/MediaConch policy, label print batches, and completion rollup. Operator scans a tape → the sub-project determines everything → operator confirms and starts. That's as close to zero decisions as this gets.

**C3. Explicit roles.** `Engineer/Admin` (projects, sub-projects, specs, destinations, equipment, station qualification) vs `Operator` (runs transfers, notes, flags, runs the derivative queue). Operators never alter encoding parameters. Every configuration change is audit-logged with who and when.

**C4. Pre-flight gate before every transfer.** Refuse or loudly warn when: free staging space < estimated size × 1.5; detected SDI format ≠ sub-project's declared format; embedded audio channel count ≠ spec; no signal / no genlock; channel already in use; correctness gate not passed; station configured beyond qualified capacity. Ten seconds of checks saves a two-hour wasted transfer.

### D. Runtime robustness

**D1. Process isolation.** A supervisor owns state, DB, and UI comms; each stream runs in its own worker process. One segfault kills one transfer, is detected in under a second, is logged as failed, and the other fifteen keep running. On a 16-stream box this isn't optional.

**D2. Backpressure, stated as an invariant.**
> **Capture frames are never dropped silently. Preview is best-effort and is dropped first.**

Ring buffer with high-water marks. As pressure rises: drop preview → raise alert → log. If the ring overflows anyway, record an explicit dropped-frame event with timecode and fail QC. Never paper over it.

**D3. Preview is a tap, never a decode of the output file.** Decimate from the same ring buffer, upload once to the GPU, composite all tiles in one pass.

**D4. Power-loss resilience.** FFV1-in-Matroska survives truncation well; **ProRes-in-MOV does not** — lose power mid-write and the `moov` atom never lands, taking the file. With derivatives now deferred and regenerable this is much less dangerous than in rev 1: your masters are MKV and your access copies can always be rebuilt from them. Worth documenting as an explicit reason the master format is what it is.

**D5. Alerting, because nobody watches sixteen tiles.** Distinct audible alerts with escalation for: signal loss, dropped frames, freeze detected, disk pressure, encoder stall, VTR fault, auto-stop fired. Silence is the normal state; a specific sound means a specific thing.

**D6. Pluggable transport driver layer — now load-bearing.** Per §1.2, RS-422 control-track status is your primary dropout signal, not a convenience. Define the seam now, before the protocol arrives: a `TransportDriver` interface with a capability bitmap (`can_transport_control`, `reports_timecode`, `reports_servo_lock`, `reports_control_track`, `reports_tape_remaining`, `reports_error_rate`). Implementations: Sony 9-pin RS-422, and a `NullDriver` for uncontrolled decks. Everything above the seam — auto-stop, QC, the manual control popup — reads capabilities and degrades gracefully; the UI greys out what a deck can't do, and pre-flight can warn when a sub-project's QC policy needs a signal the connected deck can't provide.

### E. Catalog & identity

**E1. Catalog the signal chain even though the software can't see most of it.** VTR → TBC → frame sync → router → capture channel. The software only observes the last hop, but client provenance requirements cover the whole path, and it's how you answer "which frame sync was inline when these fifty tapes went bad." One table, big payoff.

**E2. Namespaced UIDs and a scan router.** Scanners are keyboard wedges — they type into whatever has focus. Make scans self-describing:
- `T-` tape, `V-` VTR, `E-` equipment, `O-` operator badge, `S-` sub-project
- Body in **Crockford base32** (no I/L/O/U — survives being read aloud and OCR'd off a smudged label), plus a check character.
- Always print a human-readable line under the barcode.

A single **scan router** consumes every scan and dispatches on prefix, so the operator never has to click the right field first — scan tape, scan VTR, scan badge, in any order.

**E3. Symbology.** Code 128 for the label-edge linear code as you described. Offer **Data Matrix** as a per-project alternative — 2D reads far more reliably at small sizes and on curved cassette spines.

**E4. Operator identity via badge scan.** Nearly free given the scanner workflow, and it puts a real name on every transfer, note, and override.

### F. Analytics

Beyond completion dates, attempt counts, and format/cassette breakdown:

- **Re-transfer rate by cause**, from a controlled vocabulary (`signal_loss`, `freeze`, `dropout`, `tape_damage`, `deck_fault`, `operator_abort`, `disk_fault`, `encoder_fault`, `qc_reject`), Pareto-charted. The most actionable report you can build.
- **VTR health ranking** — error and re-transfer rate per deck. You'll find the dirty-head machine in a week.
- **Head hours per VTR** against a maintenance interval, accumulated from transfer durations. Falls out free from barcoding decks.
- **Derivative queue backlog** — jobs pending, oldest job age, preemption counts. Tells you whether idle time is actually sufficient.
- **Throughput** — tapes/hour and content-hours/hour, by operator, station, sub-project, and format.
- **Storage burn-down and forecast** — TB consumed vs. remaining vs. deadline.
- **Projected completion date** per project *and* per sub-project, from observed throughput and remaining runtime.
- **Station capability report history**, so a performance regression can be traced to a driver update.

---

## 3. Domain model

```
Organization
 └─ Project  (the client job)
     ├─ customer, contract/PO, deadline, contact
     │
     └─ SubProject  (one tape format, captured one way)
         ├─ source format + cassette size
         ├─ CaptureSpec (versioned, immutable) ─── the master
         │    ├─ codec / container / pixfmt / colorimetry / field order / PAR
         │    ├─ embedded audio channel map + track semantics
         │    ├─ encoder backend (vulkan | cpu)
         │    ├─ auto-stop rule set
         │    ├─ QC thresholds + MediaConch policy
         │    └─ naming convention
         ├─ DerivativeSpec[] (versioned, immutable) ─ optional access copies
         │    ├─ codec (ProRes flavor | H.264 | H.265) / container
         │    ├─ deinterlace: on/off, method, field-doubling?
         │    └─ scaling, bitrate/quality target
         ├─ destinations: masters/ and access/ under the share
         │
         └─ Tape  (UID, barcode)
             ├─ title, customer identifier, custom metadata
             └─ Transfer
                  ├─ spec version id + resolved settings snapshot
                  ├─ operator, station, capture channel
                  ├─ signal chain: VTR + TBC/frame sync + card
                  ├─ start/end, duration, outcome, failure cause
                  ├─ telemetry timeseries + event log
                  ├─ QC results, dropped frames, freeze events, TC discontinuities
                  └─ output package (paths, checksums, destination status)

DerivativeJob  (queue — claim/lease model, local or remote worker)
 └─ source transfer, derivative spec version, state, attempts, claimed_by, lease

Equipment  (central, cross-project — UID, barcode)
 ├─ VTR (make/model/serial, supported formats, transport driver, head hours)
 ├─ TBC / frame synchronizer / router
 └─ CaptureChannel (card, port, station)

Station  (+ capability report history)
Operator  (UID, badge barcode, role)
```

Three notes:

- **`Transfer` is the center of gravity**, not `Tape`. Every analytics question you listed is a query over transfers.
- **Equipment and stations are global; specs and tapes are per-sub-project.** Matches your brief and it's the right cut.
- **A tape belongs to exactly one sub-project.** If a client sends mixed formats in one box, that's two sub-projects — which is precisely the grouping you described.

---

## 4. Process architecture

```
┌───────────────────────────────────────────────────────────────┐
│  Capture Engine (headless service, autostarts)                │
│                                                               │
│  Supervisor ── DB ── transfer queue ── telemetry bus          │
│      │                        station state: IDLE/CAPTURING/  │
│      │                                       DERIVING         │
│      ├─ Stream Worker 1 ─┐                                    │
│      ├─ Stream Worker 2  │  each: DeckLink SDK thread         │
│      ├─ ...              │        → ring buffer               │
│      └─ Stream Worker 16 ┘        → master encode             │
│                                   → analysis (signalstats)    │
│                                   → preview tap               │
│                                                               │
│      └─ Derivative Worker (local) ── claims jobs from queue   │
└──────────────┬───────────────────────────────┬────────────────┘
               │ local IPC                     │
     ┌─────────┴─────────┐          ┌──────────┴──────────┐
     │  Operator UI      │          │  Admin / Analytics  │
     │  (native, GPU)    │          │  (web, central DB)  │
     └───────────────────┘          └─────────────────────┘

           ┌─────────────────────────────────────┐
  future ▶ │ Derivative Worker (dedicated server)│ ── same binary,
           │  claims from the same queue         │    same share,
           └─────────────────────────────────────┘    interlock off
```

**Why split engine from UI:** the UI can crash, restart, or be closed entirely without touching a running transfer. It also gets you remote monitoring free — a second machine can attach to the telemetry bus and watch the wall.

**Database:** PostgreSQL as the central catalog — equipment spans projects, and the derivative queue must be reachable by a remote worker, so a shared database is required by your own roadmap. Keep a local SQLite spool per station so a network outage never blocks a capture; reconcile on reconnect.

---

## 5. Operator UI — one screen and two screens

The same components, two placements. **All operator actions live on the primary screen in both modes** — an operator should never reach across monitors mid-task, and muscle memory shouldn't change when a station has one display.

### Two-screen (primary + monitor wall)

**Screen 1 — Operator surface.** Task-focused and deliberately sparse: the scan target ("scan tape…"), the active transfer card (tape ID, title, sub-project, elapsed/remaining, big stop control), the attention strip, notes and marker controls, and the VTR control button. Nothing here competes for attention with the video.

**Screen 2 — Multiview.** Read from across the room, no controls: N tiles auto-laid-out for 1/2/4/6/8/12/16, each with live video, stream label, tape UID, a status stripe (green/amber/red), VU meters, and compact scopes.

### One-screen

Same operator surface, with the multiview available two ways, toggled:

- **Highlight mode** — one stream large (video + full scopes + meters), with a thin filmstrip of the other streams along one edge. This is the focus view.
- **Overview mode** — the full multiview scaled down into the working area, showing all streams small.

The operator surface stays put in both. Toggling is one key.

### Notes that matter at 16 streams

- **Scopes are expensive; compute them on the GPU from the already-uploaded preview texture, at a reduced rate** (5–10 Hz is plenty for a waveform/vectorscope you're watching for gross faults). Full-precision, full-rate scopes only in highlight/focus mode on the one selected stream.
- **VU meters run at full rate** — audio analysis is cheap and meters are the thing an operator actually watches continuously. True-peak with proper PPM ballistics, not a naive sample-peak bar.
- A tile going amber must be legible in peripheral vision — that's a size and contrast requirement, not a color one.
- Large touch targets, no destructive action without confirmation, keyboard shortcuts and foot-pedal support for marker-drop and start/stop.
- A persistent "needs attention" strip that is **empty** when everything is fine.
- Layouts, monitor assignment, and mode are saved per station.

Plus the **VTR control popup** invoked from a stream tile, with available controls driven by the transport driver's capability bitmap.

---

## 6. Storage and network path

Confirmed design: **capture → local NVMe/PCIe SSD staging → verified copy over 10 GbE → network share.** This section works out what that permits.

### 6.1 The base numbers

Design ceilings are **16 concurrent SD** or **8 concurrent HD**. Order-of-magnitude for FFV1 10-bit 4:2:2 — analog-sourced material is noisy and compresses poorly, so assume the pessimistic end. Derivatives no longer run during capture, so these are clean capture-only figures.

| | Uncompressed | FFV1 (~55–65%) | Per stream/hour | **At the ceiling** |
|---|---|---|---|---|
| **SD** 720×486 @29.97 | ~28 MB/s | ~17 MB/s | ~61 GB | 16 streams: **~270 MB/s · ~0.98 TB/hr** |
| **HD** 1920×1080 @29.97 | ~166 MB/s | ~91 MB/s | ~328 GB | 8 streams: **~728 MB/s · ~2.62 TB/hr** |

**10 GbE practical throughput:** ~1.0–1.15 GB/s with tuning (§6.5). Plan against **1.0 GB/s** and treat anything above as headroom.

### 6.2 The two real configurations — both fit, with headroom

Design ceilings are **16 × SD** and **8 × HD**. Against a 1.0 GB/s link:

| Configuration | Capture rate | Per hour | **% of 10 GbE** | Drains in realtime? |
|---|---|---|---|---|
| 16 × SD | ~270 MB/s | ~0.98 TB | **27%** | Yes, 3.6× headroom |
| 8 × HD | ~728 MB/s | ~2.62 TB | **73%** | Yes, 1.4× headroom |

**This is the single most consequential fact in the document: neither configuration accumulates backlog.** For reference, realtime drain on this link tops out around 58 SD or 11 HD streams — both comfortably above your ceilings.

Three requirements from rev 3 disappear as a result:

- **No overnight drain window is needed.** Files reach the share within minutes of a transfer ending.
- **Staging no longer needs backlog capacity.** Its sizing is now driven entirely by outage resilience (§6.3).
- **The retention-vs-backlog conflict is gone** — §6.3 retires it outright.

Keep the link budget as a **live health readout** rather than a planning constraint: sum every configured stream's estimated rate against measured link throughput and display it at spec-save, pre-flight, and on the attention strip. Its job is now to catch the abnormal case — a degraded link, a misconfigured mixed SD/HD batch, a duplex mismatch — not to warn about a design you already know fits. 8 HD at 73% is the tightest normal state, so the alarm threshold should sit above that with room, around 85%.

### 6.3 Staging sizing — now an outage-resilience question

With no backlog, a file occupies staging only from capture start until it's verified at the destination — minutes after the transfer ends. That leaves exactly two reasons to size staging larger:

1. **Ride out a share or network outage without stopping work.** This is the binding requirement.
2. **Keep masters local for the derivative queue.** Much weaker than rev 3 assumed — see below.

**Sizing rule: one full shift of capture at the worst configured rate.**

| Scenario | 8-hour shift | **Recommended staging** |
|---|---|---|
| 16 × SD | ~7.8 TB | ~10 TB |
| 8 × HD | ~21 TB | **~24 TB** (sizes the machine) |

**Retire the hard retention rule from §1.3.** Rev 3 said "hold staging until every derivative job completes," which at HD created a capacity conflict. That's now unnecessary: a derivative transcode consumes its source at roughly transcode speed — an HD master at 2–5× realtime is ~180–450 MB/s per concurrent job — so a few concurrent jobs reading masters *back from the share* on an otherwise idle overnight link fits easily inside 1.0 GB/s.

Replace it with a preference, not a constraint:

> Derivative jobs read from staging when the master is still resident, and from the share when it isn't. Purge from staging once the master is verified at the destination.

Local reads stay the common case (jobs enqueued today usually run tonight, before the file ages out of a 24 TB volume), the network path is a transparent fallback, and no capacity conflict can occur. Simpler, cheaper, and it removes a whole class of "why did capture stop" incident.

### 6.3b Sizing the GPU: HD is 5× the SD load

Easy to get backwards. Per stream, HD FFV1 is roughly an order of magnitude heavier than SD, so in SD-equivalent encode units:

- 16 × SD ≈ **16 units**
- 8 × HD ≈ **80 units**

**Size the GPU for 8 × HD, not 16 × SD** — it's the dominant case by ~5×, even though it's half the stream count. The HD scaling curve in Station Qualification (§1.1) is therefore the measurement that decides your GPU, and the one to run first on candidate hardware.

**The Vulkan FFV1 encoder is what makes 8 × HD tractable at all** (§1.1, §6.8) — on CPU this configuration is impractical, while 16 × SD is not. That's the right outcome, with one consequence worth designing around: it means HD work has no fallback path, so the correctness gate and driver-change re-qualification matter more on an HD station than on an SD one.

**Give the encode GPU a clear run — don't make it also drive the display.** At 8 × HD the same GPU is being asked to run FFV1 compute shaders *and* composite up to 16 preview tiles with waveform/vectorscope rendering (§5). Those compete. Where the platform allows, put the operator UI on an integrated GPU or an inexpensive second card and leave the compute GPU to encoding alone. Cheap insurance, and it also means a display-driver hiccup can't disturb an encode. Measure both arrangements during qualification.

### 6.4 The SSD requirement — and the consumer-drive trap

**This is the most likely place to buy the wrong hardware.**

Consumer NVMe drives advertise 5–7 GB/s writes that they sustain only into a pSLC cache of typically 50–200 GB. Once that fills, sustained write collapses to the native TLC/QLC rate — often **100–400 MB/s**, which is below even the 16 × SD requirement. At ~1 TB/hour (16 SD) that cache exhausts in **3–12 minutes**; at ~2.6 TB/hour (8 HD), in **1–5 minutes**. Every published headline number for consumer drives is irrelevant to this workload.

**Specify by sustained sequential write with the cache exhausted** — a datacenter/enterprise spec, not a consumer one.

Combined load on staging (capture writes + transfer-queue reads, concurrent):

| Load | Write | Read (drains in realtime) | **Combined sustained** |
|---|---|---|---|
| 16 × SD | ~270 MB/s | ~270 MB/s | **~540 MB/s** |
| 8 × HD | ~728 MB/s | ~728 MB/s | **~1.46 GB/s** |

**Both are within a single enterprise Gen4 NVMe drive's sustained capability** — typically 2–4 GB/s write with the cache exhausted. Throughput is not your reason to stripe.

**Capacity is.** §6.3 wants ~24 TB. Single drives that large exist but carry a steep price premium, so a stripe of 2 × 12.8 TB or 4 × 6.4 TB is usually cheaper *and* hands you throughput headroom as a side effect. Stripe for cost and capacity; treat the extra bandwidth as insurance, not a requirement.

Staging is a scratch volume — everything on it is either still being written or already verified at the destination. RAID0 is the right choice; parity buys you nothing here and costs write performance.

**Two implementation details that matter as much as the drive choice:**

**Interleaved writers destroy sequential performance.** Sixteen streams writing concurrently is not sixteen sequential workloads — at the drive it looks close to random I/O unless you buffer. Give each stream a large write buffer (**16–64 MB**) and flush in big aligned chunks so each stream's data lands contiguously. This is a significant multiplier, not a micro-optimization.

**Bypass the Windows page cache.** Pushing 1–5 TB/hour through buffered writes causes the system file cache to balloon, evict everything useful, and start competing with your own ring buffers for RAM. Use unbuffered writes (`FILE_FLAG_NO_BUFFERING`, sector-aligned buffers) with app-managed buffering, and let the buffers above be the only cache in the path. Same reasoning applies to the transfer queue's reads.

### 6.5 The copy itself

**A single copy stream will not saturate 10 GbE.** SMB needs **4–8 parallel copy workers** to reach line rate. Make the concurrency configurable and measure it during Station Qualification.

**Tuning worth doing before you blame the network** — these routinely move a 10 GbE share from ~400 MB/s to ~1.1 GB/s:
- Jumbo frames (MTU 9000) end to end — NIC, switch, and server. Partial deployment is worse than none.
- SMB Multichannel (needs RSS-capable NICs or multiple NICs).
- Large `MaxTransactSize`; check receive-side scaling and interrupt moderation.
- SMB signing off, *if and only if* the network is trusted — signing costs real throughput.

Make these part of the Station Qualification report (§1.1) so a misconfigured jumbo-frame MTU shows up as a number at install rather than as mysterious backlog in month three.

**Copy semantics — atomic and verified:**
- Copy to a temp/hidden name on the share, then **atomic rename** on success. A half-copied file must never appear under its final name.
- Hash on the send path (free — you're reading the bytes anyway) and compare against the SHA-256 computed at capture close. This proves what *left* the machine.

**Verification doubles your network cost, and the two configurations land on opposite sides of the link.** Reading files back over 10 GbE to verify at rest costs a second full pass:

| Configuration | Copy + read-back | vs. 1.0 GB/s link | Inline read-back verification? |
|---|---|---|---|
| 16 × SD | ~540 MB/s | 54% | **Yes — fits comfortably** |
| 8 × HD | ~1.46 GB/s | 146% | **No — must be deferred** |

So make it **link-budget-driven rather than a fixed policy**: the software knows the configured rate and the measured link throughput, so it can enable inline read-back verification when the headroom exists and fall back to a deferred queue when it doesn't. Show which mode is active in the transfer queue view, because the guarantee differs and an engineer should be able to see which one they're getting.

The full strategy:

1. **Hash-on-send inline** — always, free. Proves what left the machine.
2. **Read-back verification inline when the link budget allows** (16 × SD), otherwise as a separate low-priority queue in idle windows.
3. **Best option if the share is a machine you control: a checksum agent on the server side.** It hashes what actually landed, locally, at local disk speed, and reports back. Zero network cost, works in both configurations, and it's the only method that genuinely verifies at rest. Worth asking for.

### 6.6 Queue priority and admission control

Three consumers compete for staging and network. Priority is not negotiable:

> **capture writes > transfer-queue drain > read-back verification > derivative generation**

Specifically:
- The transfer queue gets a configurable bandwidth cap and should **throttle adaptively** if staging read latency rises — capture must never be starved by the copy.
- **Transfer drain outranks derivative generation during idle windows.** Draining frees staging; deriving consumes it. Don't start the derivative queue while backlog exceeds a threshold.

**Admission control — degrade loudly, never fill the disk.** In normal operation staging never fills (§6.2), so everything below is an *abnormal-condition* mechanism: a share outage, a degraded link, a failed drive in the stripe, or a configuration that exceeds qualification. That makes it more important, not less — it's the path the system takes on its worst day, and the one least likely to be exercised in testing. Staging filling mid-capture loses everything in flight across every active stream. Tier it, and test it deliberately by pulling the share offline mid-shift:

| Staging fill | Behavior |
|---|---|
| 70% | Warn on the attention strip; surface projected time-to-full |
| 85% | **Pre-flight blocks new transfers.** Running transfers continue |
| 95% | Escalated alert; derivative queue hard-stopped; retention rule degrades (§6.3) |

When pre-flight blocks a transfer, the message must name the actual cause — *"staging 87% full: 11 TB of transfer backlog waiting on the share"* — not "insufficient disk space." The operator's next action is completely different depending on which it is.

### 6.7 PCIe lane budget — a platform constraint, not a tuning one

Worth checking before a chassis is purchased. At 8 × HD — the heavier case — PCIe traffic is roughly:

| Path | Bandwidth |
|---|---|
| Capture cards → RAM (uncompressed) | ~1.33 GB/s |
| RAM → GPU for Vulkan encode | ~1.33 GB/s |
| RAM → staging SSD | ~728 MB/s |
| Staging SSD → RAM → NIC | ~728 MB/s |

**Bandwidth is a non-issue — roughly 4 GB/s aggregate against tens of GB/s available. This is a slot-and-lane-count problem, not a throughput one.**

The channel count drives it, and that's set by your 16-input requirement regardless of whether those inputs run SD or HD. Two DeckLink Quad 2 cards (x8 each) + GPU + striped staging NVMe + a 10 GbE NIC lands around **40–48 lanes at full width**. A consumer desktop platform provides ~20–24 usable CPU lanes; the remainder hang off a chipset uplink that is itself a bottleneck.

**So a workstation platform — Threadripper, Xeon-W, or EPYC — is indicated for lane count alone,** independent of core count or GPU choice. It doesn't need to be an extreme one: with only 8 HD encodes the GPU runs fine at x8 (its ~1.33 GB/s upload is trivial against x8 Gen4's 16 GB/s), which trims the requirement to roughly 32 lanes if a board's topology makes that convenient.

Confirm **electrical** slot widths, not physical connector sizes — an x16-shaped slot wired x4 is common on consumer boards and would quietly halve a capture card's headroom.

### 6.8 CPU as the fallback path

One modern core does SD FFV1 in the low hundreds of fps; HD is roughly an order of magnitude heavier. **16 × SD on CPU is plausible** on a workstation core count — which makes the CPU encoder a genuine fallback for SD work if a GPU fails qualification or a driver regresses, not just a theoretical option. **8 × HD on CPU is not** — that's a very large core count, and it's the case that makes the Vulkan path load-bearing rather than merely faster.

Practical consequence: a station configured for SD can keep working through a GPU problem; a station configured for HD cannot. Make the qualification report say so explicitly per configuration, so an engineer knows before a bad Tuesday whether they have a fallback.

---

## 7. Technology recommendation

Windows, DeckLink-class hardware, small team:

| Layer | Recommendation | Why |
|---|---|---|
| Capture SDK | Blackmagic DeckLink SDK natively, **not** FFmpeg's decklink demuxer | You need per-frame timecode, signal-present, genlock status, embedded audio channel count, and authoritative drop reporting. The demuxer doesn't surface enough. |
| Engine core | **Rust**, thin C++ FFI shim for the DeckLink COM interfaces | Supervisor, state machine, serial, DB, queues — where memory safety and clean error handling pay off daily. |
| Encode | libav in-process, inside the per-stream worker | Zero-copy from ring buffer; needed for Vulkan interop. Crash isolation comes from the worker *process*, not from shelling out. |
| Derivative worker | Separate binary, same core libs | Must run standalone on a server later. Building it separate from day one is what makes that free. |
| Operator UI | **Qt 6 / QML** with a custom GPU-composited video surface | Sixteen live tiles plus scopes is a real-time compositing problem. Electron is the wrong tool. |
| Admin / analytics | Web app against the central DB | Different audience, machine, and cadence. |
| Database | PostgreSQL central + SQLite station spool | Required by the remote-worker roadmap. |

**The one call I'd flag as genuinely yours:** libav in-process vs. spawning `ffmpeg` with `-progress` parsing. Subprocess is much faster to build and version-swap; libav is required for Vulkan zero-copy and precise control. A defensible v1 is subprocess everywhere with the encode stage behind an interface, moved in-process once the Vulkan path is proven. The **derivative worker can stay on subprocess ffmpeg permanently** — it's not latency-sensitive and version-swapping is a feature there.

---

## 8. Auto-stop, specified properly

Multi-signal state machine, configurable per capture spec.

**Conditions evaluated continuously** (each individually enable-able):
- RS-422 reports loss of servo lock / control track — **primary signal, per §1.2**
- **Frame freeze detected** (consecutive identical frames — the frame sync holding up a lost input)
- Video luma below threshold (`signalstats` YAVG < N)
- All declared audio channels below threshold (e.g. −60 dBFS)
- Timecode not advancing
- Deck reports end-of-tape or has stopped itself

**Firing rule:** *K of M* conditions true continuously for T seconds (defaults: 3 of 6, 30 s). Requiring agreement is what stops a legitimate fade-to-black from triggering it.

**On fire:** send STOP over RS-422 if available → keep recording for a configurable tail → close the file cleanly → mark the transfer `auto_stopped: suspected EOT` → alert the operator.

**Never** auto-delete, **never** silently trim. Head/tail retention (bars and tone, leader, trailing black) is a spec-level policy — many archives want it kept.

Give the operator an **inhibit** control for known-difficult tapes, and log when it's used.

---

## 9. Suggested phasing

**Phase 1 — prove the hardware envelope.** One stream end to end: DeckLink SDI capture (video + embedded audio) → ring buffer → FFV1/MKV + framemd5 → package on disk. **Ship the Station Qualification tool in this phase** — it's how you and your customers size machines, and it's the input to every other decision. Includes the Vulkan correctness gate.

**Phase 2 — the model.** Projects, sub-projects, versioned capture and derivative specs, tapes, equipment, transfers. UID/barcode generation, label printing, scan router. Roles and audit log.

**Phase 3 — the station.** Multi-stream supervisor with worker isolation. Operator surface + multiview in 1- and 2-screen layouts. Pre-flight gate. Backpressure and alerting. Transfer queue to the share with verification.

**Phase 4 — derivatives.** Job queue with claim/lease, local worker, capture interlock and preemption, queue UI, bulk regeneration. The remote worker is then a deployment exercise, not a development one.

**Phase 5 — the deck.** Transport driver layer, Sony 9-pin implementation, VTR control popup, auto-stop state machine, control-track QC.

**Phase 6 — the reports.** QCTools output, MediaConch gate, analytics dashboards, VTR health and head-hours.

One ordering note: §1.2 makes RS-422 more important to QC than rev 1 assumed. If your first customer's material is dropout-prone, consider pulling **freeze detection** (cheap, video-path only) forward into Phase 3, so you have *some* dropout signal before Phase 5 lands.

---

## 10. Descoped and deferred

- **DV / bitstream transfer** — out of scope per your direction. The seam that keeps it cheap later is a single `transfer_mode` discriminator on `Transfer`, defaulted to `sdi_capture`. Adding the field now costs nothing; the alternative is a migration across every historical record.
- **Audio-only tape** — out of scope.
- **Remote derivative worker** — deferred, but §B2's claim/lease queue is the design that makes it a deployment change rather than a rewrite. Build the queue that way in Phase 4.

---

## 11. Remaining open questions

1. **Preempt or block?** (§B1) Starting a transfer while the derivative queue is running: kill and requeue the job, or refuse to start until it finishes? I recommend preempt — derivatives are regenerable and the operator shouldn't wait on a transcode — but it's a workflow call.
2. **Is 16 streams one machine, or an aggregate across stations?** Now less architecturally decisive than in rev 1 (the shared database is already required), but it still drives chassis, network, and staging sizing — and §6.7's lane budget applies per machine.
3. **Is the network share a machine you control?** If yes, a server-side checksum agent (§6.5) is the only verification method that both proves the bytes at rest and costs no network bandwidth — and it's the one that makes 8 × HD verification free rather than deferred. Worth asking for early.
4. **Can the operator UI run on a separate GPU from the encoder?** (§6.3b) Depends on the chosen platform's display outputs and slot layout. Worth confirming while the chassis is still a decision rather than a constraint.
5. **Institutional clients with written specs, or internal work?** If institutional, MediaConch policies (§B8) and FADGI-style provenance (§B6) move from good idea to contractual requirement.

*Resolved in rev 4: HD concurrency (8 max) and its consequences — backlog, drain windows, and the derivative retention conflict are all retired. See §6.2.*
