# Controlled Vocabularies

**Status:** binding · **Date:** 2026-08-20

Small file, referenced by everything, expensive to change once data exists. Treat every list here as append-only: **never remove or repurpose a value**, because historical rows carry it. Adding a value is a migration-free change; changing one is not.

All values are lowercase `snake_case` strings.

---

## 1. `transfer.state`

```
pending        created, not started (pre-flight not yet passed)
preflight      pre-flight checks running
recording      capture in progress
finalizing     encode flushed, package being assembled, QC running
complete       QC passed, package sealed
failed         terminated before a usable master existed
qc_reject      master exists but failed QC or MediaConch policy (D4)
cancelled      operator abandoned before completion
```

`complete` is the **only** state permitting delivery. `qc_reject` is deliberately distinct from `failed` — a rejected file still exists, is still evidence, and is retained for the engineer to review.

---

## 2. `transfer.failure_cause`

Set whenever state is `failed`, `qc_reject`, or `cancelled`. This vocabulary is the backbone of the re-transfer Pareto report, so resist the urge to add an "other" catch-all — an unclassifiable failure should force a conversation, not a default.

```
signal_loss        SDI signal absent or lost mid-transfer
control_track      VTR reported loss of control track / servo lock
freeze             frame synchroniser freeze detected beyond threshold
dropout            tape dropout severe enough to reject
tape_damage        physical damage — shedding, crease, edge damage
deck_fault         VTR malfunction (not tape)
operator_abort     operator cancelled deliberately
disk_fault         staging write failure or exhaustion
encoder_fault      encoder crash, GPU fault, or bitstream error
qc_reject          failed QC thresholds or MediaConch policy
auto_stopped       auto-stop fired; may be legitimate EOT
wrong_format       detected signal format ≠ declared sub-project format
config_error       spec or channel misconfiguration caught after start
```

---

## 3. `transfer_event.kind`

```
transfer_started            preflight_passed            preflight_failed
signal_acquired             signal_lost                 signal_restored
frame_dropped               ring_high_water             ring_overflow
freeze_begin                freeze_end
black_begin                 black_end
silence_begin               silence_end
audio_clip
timecode_discontinuity
vtr_state_change            vtr_fault                   control_track_lost
marker_added
autostop_armed              autostop_fired              autostop_inhibited
encoder_stall               encoder_error
disk_pressure               disk_threshold_crossed
qc_threshold_exceeded
operator_note
transfer_ended
```

`severity` is separate (`info` | `warn` | `error`) so the same kind can be informational in one spec and an error in another.

---

## 4. `transfer_delivery.state`

```
pending      queued, not started
copying      transfer in progress
copied       bytes at destination, not yet verified
verifying    read-back or agent verification running
verified     confirmed at rest — staging may now purge (D5.7)
failed       exhausted retries; requires attention
```

---

## 5. `derivative_job.state`

```
pending      awaiting a worker
running      claimed, lease active
complete     output written, renamed, verified
failed       exhausted retries
cancelled    operator or engineer cancelled
superseded   a newer derivative spec version replaced this job
```

Preemption (D2) returns a job to `pending` and increments `preempt_count`. It is **not** a state — a preempted job is indistinguishable from a fresh one except for the counter, which is exactly right.

---

## 6. Station state

```
idle         no transfers, no derivative jobs
capturing    one or more transfers active
deriving     derivative queue running, no transfers
```

Transitions per D2: starting a transfer from `deriving` preempts and moves to `capturing`. Starting the derivative queue is blocked unless the station is `idle`.

---

## 7. `equipment.kind`

```
vtr    tbc    frame_sync    router    capture_card    other
```

---

## 8. `transfer.transfer_mode` (D5.3)

```
sdi_capture        the only implemented mode
analog_capture     reserved — direct analog A/D, not in scope
bitstream_transfer reserved — DV-family, not in scope
```

Reserved values exist so the column is stable if scope changes. Do not implement them.

---

## 9. Raster identifiers

Used by `subproject.raster` and keyed to the tagging table in `01-encoding-parameters.md` §2. The mapping from raster to colorimetry, field order, and frame rate is **code, not configuration** — an engineer chooses the raster, never the individual tags.

```
ntsc_sd     720×486  @ 30000/1001  BFF  smpte170m
pal_sd      720×576  @ 25          TFF  bt470bg
hd_1080i    1920×1080 @ 30000/1001 or 25  TFF  bt709
```

---

## 10. Roles

```
engineer     projects, sub-projects, specs, equipment, destinations, qualification
operator     transfers, notes, markers, running the derivative queue
```

No third role. If one becomes necessary, add it here first — role checks live in the engine (D6.5), not the UI.

---

## 11. QC condition codes

Emitted by the analysis path, thresholded per capture spec, and summarised into `transfer.qc_json`.

```
luma_out_of_range      chroma_out_of_range
black_frames           freeze_frames
audio_silence          audio_clipping        audio_phase_anomaly
audio_channel_missing
dropped_frames         timecode_discontinuity
```

Each carries a count, total duration, and first/last timecode. A condition exceeding its spec threshold sets `qc_verdict = 'reject'`.
