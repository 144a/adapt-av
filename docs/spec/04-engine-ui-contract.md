# Engine ↔ UI Contract

**Status:** binding · **Date:** 2026-08-20

Defines the boundary between the headless capture engine and every client of it. Written so the engine and the UI can be built by separate instances without coordination.

---

## 1. Transport

**WebSocket carrying JSON**, engine listening on localhost.

Chosen over gRPC deliberately: no codegen step, debuggable with any WebSocket client, and — the deciding factor — **the same protocol serves the local UI and a remote monitoring client with no additional work.** Design §4 wants a second machine able to watch the wall; this gets that for free.

Volume is not a concern. Telemetry for 16 streams at 4 Hz plus audio meters at 20 Hz is a few hundred KB/s of JSON.

If static typing becomes painful later, gRPC is the fallback — but the message schema below is the contract either way.

**Connection:**
- Engine listens on `127.0.0.1:<port>`, port in engine config, default `7420`.
- Clients connect and send `hello`; the engine replies `hello_ack` with engine version, protocol version, and station id.
- **Protocol version mismatch is a hard failure with a clear message.** A UI silently talking to a mismatched engine is worse than one that refuses to start.
- The engine accepts multiple concurrent clients. Telemetry is broadcast; commands are per-client with correlated replies.

---

## 2. Message envelope

Every message:

```json
{
  "v": 1,
  "type": "…",
  "id": "…",
  "ts": "2026-08-20T14:03:11.482Z",
  "payload": { }
}
```

- `id` present on commands and echoed on the reply. Absent on broadcasts.
- `ts` is engine time, ISO 8601 UTC.
- **Unknown fields are ignored, unknown `type` is rejected with an error reply.** Forward compatibility one way, loud failure the other.

---

## 3. Commands (client → engine)

Every command replies exactly once with `ack` or `error`.

| Type | Payload | Notes |
|---|---|---|
| `hello` | `{client, version, role}` | First message on every connection |
| `subscribe` | `{topics: []}` | `telemetry`, `events`, `station`, `queue` |
| `scan` | `{raw}` | Raw scanner input. **The engine owns scan routing** (`03-…` §3) — parsing, check-character validation, and dispatch happen here, not in the UI, so every client behaves identically. |
| `preflight` | `{channel_id, tape_id, vtr_id, capture_spec_id}` | Runs checks, returns a report. Does not start anything. |
| `transfer_start` | `{channel_id, tape_id, vtr_id, capture_spec_id}` | Fails unless a matching pre-flight passed recently |
| `transfer_stop` | `{transfer_id, reason}` | Graceful: flush, finalize, QC, seal |
| `transfer_cancel` | `{transfer_id, reason}` | Abandon; package marked `cancelled` |
| `marker_add` | `{transfer_id, label}` | Stamped at the engine's current frame, not the UI's |
| `note_add` | `{transfer_id, text}` | |
| `autostop_inhibit` | `{transfer_id, inhibited}` | Logged when used |
| `vtr_command` | `{vtr_id, command, args}` | `play`/`stop`/`rew`/`ff`/`eject`/`cue`. Rejected if the driver lacks the capability |
| `queue_start` | `{}` | Rejected unless station is `idle` (D2) |
| `queue_stop` | `{}` | Finishes current job, then stops |
| `queue_job_action` | `{job_id, action}` | `retry` / `cancel` / `prioritize` |
| `queue_enqueue_bulk` | `{subproject_id, derivative_spec_id}` | Bulk regeneration |
| `qualification_run` | `{gates: []}` | `correctness` and/or `capacity`. Long-running; progress via events |
| `get_state` | `{}` | Full snapshot for a newly-connected or resynced client |

**Command authorization is enforced in the engine** against the authenticated operator's role (D6.5). The UI hides what an operator can't do; the engine *rejects* it. Both.

---

## 4. Broadcasts (engine → clients)

### 4.1 `telemetry` — 4 Hz per active stream

One message per stream per tick.

```json
{
  "v":1, "type":"telemetry", "ts":"…",
  "payload": {
    "channel_id":"E-…", "transfer_id":"…",
    "state":"recording",
    "elapsed_s": 1432.5,
    "frames_captured": 42931,
    "frames_dropped": 0,
    "timecode": "01:12:04:11",
    "tc_advancing": true,
    "signal": { "present": true, "format": "ntsc_sd", "genlock": true },
    "video": { "y_avg": 108.4, "y_min": 16, "y_max": 235,
               "range_violations": 0, "frozen": false, "black": false },
    "encoder": { "backend":"vulkan", "fps": 29.97, "queue_depth": 2,
                 "bitrate_mbps": 134.2 },
    "ring": { "fill_pct": 3.1, "high_water_hits": 0 },
    "disk": { "written_bytes": 19203847264, "write_mbps": 17.1 },
    "vtr": { "connected": true, "transport":"play",
             "servo_lock": true, "control_track": true, "tape_remaining_s": 1840 }
  }
}
```

Fields the driver cannot supply are `null`, never absent and never zero. `null` means *unknown*; `0` means *measured as zero*. Conflating them produces a UI that confidently displays wrong information.

### 4.2 `meters` — 20 Hz per active stream

Separate from telemetry because the rate differs and meters are the thing an operator watches continuously.

```json
{ "channel_id":"E-…",
  "channels":[ {"ch":1,"peak_dbfs":-12.4,"true_peak_dbfs":-11.9,
                "rms_dbfs":-20.1,"clipped":false} ],
  "phase_correlation": 0.87 }
```

Engine computes peak-hold envelopes over each interval — the UI must never need raw audio.

### 4.3 `event`

Mirrors `transfer_event` (`05-vocabularies.md` §3). Broadcast as it happens; also persisted. Clients render these into the attention strip and drive audible alerts from `severity`.

### 4.4 `station`

On change, plus every 5 s as a heartbeat:

```json
{ "state":"capturing",
  "active_transfers": 6,
  "staging": { "total_bytes":…, "free_bytes":…, "fill_pct":41.2,
               "projected_full_at": null },
  "link": { "measured_mbps": 1010, "configured_mbps": 728, "utilization_pct": 72.1 },
  "delivery_backlog": { "jobs": 3, "bytes": 41203948210 },
  "alerts": [ {"code":"…","severity":"warn","message":"…"} ] }
```

`link` is the live link budget from design §6.2. `projected_full_at` is `null` in normal operation and becomes a timestamp when staging is actually filling — which is the abnormal case worth screaming about.

### 4.5 `queue`

Derivative queue state on change and every 5 s: per-job id, transfer, spec, state, progress, attempts, `preempt_count`, worker, last error.

---

## 5. Video preview

**Not over the WebSocket.** JSON framing for 16 live video tiles is the wrong tool.

**Local UI:** the engine publishes decimated preview frames into named shared memory, one ring per channel, and announces the ring names in `hello_ack`. The UI maps them and uploads to the GPU itself. Preview frames are **best-effort** (D6.1) — the engine overwrites the ring regardless of whether a reader kept up, and a slow UI degrades the preview, never the capture.

Preview format: the capture pixel format decimated to a configured tile size (default 480×270), no colour conversion in the engine — the UI's shader does it.

**Remote monitoring client:** a separate low-bitrate H.264 proxy stream, out of scope until the remote monitor is actually built. Not the same path.

---

## 6. Error model

```json
{ "v":1,"type":"error","id":"<command id>","ts":"…",
  "payload": { "code":"preflight_failed",
               "message":"Detected signal format pal_sd, sub-project declares ntsc_sd",
               "detail": { } } }
```

**Messages are operator-facing.** They surface directly in the UI, so they must name the actual cause and, where possible, the fix. The design's worked example holds: `"staging 87% full: 11 TB of transfer backlog waiting on the share"` — not `"insufficient disk space"`. The operator's next action is entirely different depending on which it is.

Error codes are a controlled vocabulary; add them to `05-vocabularies.md` as they're introduced.

---

## 7. Reconnection

- The UI reconnects with backoff and reissues `get_state`. It never assumes continuity across a gap.
- **Transfers are engine-owned and unaffected by UI disconnection** — a UI crash mid-capture must be a non-event. This is the whole reason for the split, and it belongs in the Phase 3 test plan as an explicit case: kill the UI mid-transfer, confirm the file is intact and complete.
- The engine keeps a bounded ring of recent events (default 1000) so a reconnecting client can backfill the attention strip.
