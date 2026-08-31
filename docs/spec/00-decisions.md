# Locked Decisions

**Status:** binding · **Date:** 2026-08-20

These are settled. An implementing instance should **not** relitigate them. If one turns out to be wrong, change it here first, note the date, and let the change propagate to the specs that depend on it.

Rationale lives in `docs/design/01-system-design.md`; this file is the decision record.

---

## D1 — Encode via libav in-process, not subprocess ffmpeg

**Decision:** the per-stream worker links libavcodec/libavformat/libavutil directly. No `ffmpeg` subprocess in the capture path.

**Why:** the Vulkan FFV1 encoder lives in libavcodec — the CLI is a wrapper over the same code, so nothing is lost. In-process gains the upload path that matters at 8 × HD: allocate Vulkan-visible buffers and register them with DeckLink via `IDeckLinkMemoryAllocator` so the card DMAs frames into memory Vulkan can address, rather than DeckLink → host buffer → pipe → ffmpeg host buffer → GPU. Subprocess would push ~1.33 GB/s of uncompressed video through stdin at 8 × HD.

**Scope:** capture path only. The **derivative worker may use subprocess ffmpeg** — it isn't latency-sensitive, and easy version-swapping is a feature there.

**Consequences:** FFmpeg version is pinned and vendored/built as part of the toolchain. Vulkan device and frames contexts are engine-managed (`AV_HWDEVICE_TYPE_VULKAN`, `AVHWFramesContext` with `AV_PIX_FMT_VULKAN`, `sw_format` = the capture pixel format). Encoder crashes take a worker process, not the engine — see D6.

---

## D2 — Starting a transfer preempts the derivative queue

**Decision:** if a derivative job is running and an operator starts a transfer, the job is killed, requeued at its original priority, and capture starts immediately. Preemption is logged as an event on the job.

**Why:** derivatives are regenerable, so partial work costs nothing. Making a human wait on a machine-paced transcode is the wrong trade.

**Consequences:** derivative jobs must be safely killable at any point — write to a temp path, atomic-rename on success only. A job's `preempt_count` is surfaced in the queue view so a job repeatedly preempted and never finishing is visible rather than silent.

---

## D3 — Single station now; multi-station is scheduled, not hypothetical

**Decision:** SQLite for v1. PostgreSQL is a planned migration, not a maybe. The schema is written for portability from day one.

**Why:** the remote derivative worker (roadmap) forces a shared database eventually. Paying a small discipline cost now beats a migration that touches every table.

**Binding portability rules** — these are the point of the decision:
- **All primary keys are globally-unique TEXT identifiers** (see `03-identifiers-and-packaging.md`). No integer autoincrement PKs anywhere that will merge. This is the rule that makes a later merge possible at all.
- Timestamps are **ISO 8601 UTC strings** with explicit `Z`. No SQLite `datetime()` defaults, no local time, anywhere.
- Types restricted to `TEXT` / `INTEGER` / `REAL` / `BLOB`, plus JSON-in-TEXT for snapshots.
- No SQLite-specific SQL in application code. Schema DDL may be dialect-specific; queries may not.
- Numbered migration files plus a `schema_migrations` table from the first commit.

---

## D4 — Institutional/archival clients: policy and provenance are requirements

**Decision:** MediaConch policy gating and FADGI-style provenance are **contractual constraints, not Phase 6 quality features.**

**Consequences:**
- Every capture spec carries a MediaConch policy reference. A master that fails policy **cannot be marked complete** — this is enforced in the engine, not the UI.
- Embedded technical metadata (`03-identifiers-and-packaging.md` §4) ships in Phase 1, not later. Retrofitting provenance into files already delivered is not possible.
- The encoding parameters in `01-encoding-parameters.md` are **hard constraints** rather than defaults. Colorimetry, field order, and aspect tagging are not operator-visible and not spec-editable without an engineer role.
- The output package layout is versioned and stable from Phase 1.

---

## D5 — Derived from the design review, restated here as binding

These were settled during the review and are load-bearing for implementation:

| # | Decision |
|---|---|
| D5.1 | **Design ceilings: 16 concurrent SD, 8 concurrent HD.** Both drain over 10 GbE in realtime; no backlog design is required. |
| D5.2 | **All input is SDI**, audio is embedded PCM. Analog sources pass a frame synchronizer upstream, outside the software's view. |
| D5.3 | **DV / bitstream transfer is out of scope**, but `Transfer.transfer_mode` exists and defaults to `sdi_capture`. |
| D5.4 | **Masters are FFV1 in Matroska.** Always. Access copies are ProRes / H.264 / H.265 and are always regenerable. |
| D5.5 | **Derivatives are deferred and operator-triggered**, never generated during capture. |
| D5.6 | **Capture → local NVMe staging → verified copy to the share.** Never capture directly to the share. |
| D5.7 | **Staging retention is a preference, not a constraint:** purge once verified at destination. Derivative jobs prefer a resident local copy and fall back to reading from the share. |
| D5.8 | **Specs (capture and derivative) are immutable once published.** Editing creates version N+1. Every transfer stores the version id *and* a resolved settings snapshot. |
| D5.9 | **Transport driver layer is pluggable** with a capability bitmap. Sony 9-pin RS-422 and a `NullDriver` are the Phase 5 implementations; the protocol itself is pending. |

---

## D6 — Invariants that must never be violated

Stated as invariants because they constrain every layer, and because the failure modes are silent.

1. **Capture frames are never dropped silently.** Preview is best-effort and is dropped first. If the ring buffer overflows anyway, an explicit dropped-frame event with timecode is recorded and the transfer fails QC.
2. **One crashed stream must not affect the other fifteen.** Each stream runs in its own worker process.
3. **A file never appears at its final path until it is complete and verified.** Write to a temp name, atomic-rename on success.
4. **A published spec version is never mutated.** Ever. Including "just fixing a typo."
5. **Operators cannot alter encoding parameters.** Role-enforced in the engine, not just hidden in the UI.
6. **Nothing is auto-deleted.** Auto-stop marks and alerts; it does not trim or discard.

---

## Deliberately deferred

Do not design these in yet — they'll be wrong.

| Item | Blocked on |
|---|---|
| RS-422 protocol details | Protocol document pending from the client |
| Remote derivative worker | Phase 4 ships the claim/lease queue that makes it a deployment change |
| Analytics query layer | Phase 6; needs real transfer data to be worth designing |
| PostgreSQL migration | D3's portability rules are the whole preparation needed now |

---

## Open, non-blocking

Answer when convenient; none of these block Phases 1–3.

1. **Can the network share run a server-side checksum agent?** If yes it becomes the primary at-rest verification method and makes 8 × HD verification free rather than deferred.
2. **Can the operator UI run on a separate GPU from the encoder?** Platform-dependent; measure both arrangements during Station Qualification.
