# adapt-av

Analog/digital videotape digitization station. Captures SDI video to FFV1 preservation masters with archival provenance, QC, and delivery — up to 16 concurrent SD or 8 concurrent HD streams.

---

## Read this first

Before implementing anything, read in this order:

1. **`docs/spec/00-decisions.md`** — locked decisions. Do not relitigate these.
2. **`docs/spec/`** — the binding specs (see `docs/spec/README.md` for the map).
3. **`docs/design/01-system-design.md`** — background and rationale. Read for *why*; the specs are *what*.

The design doc argues; the specs bind. Where they disagree, the specs win — and say so, because it means one of them needs updating.

---

## Invariants — never violate these

These constrain every layer. The failure modes are silent, which is why they're stated as rules rather than left to judgement.

1. **Capture frames are never dropped silently.** Preview is best-effort and dropped first. A ring overflow is logged with a timecode and fails the transfer's QC.
2. **One crashed stream must not affect the others.** Each stream runs in its own worker process.
3. **A file never appears at its final path until complete and verified.** Temp name, atomic rename.
4. **A published spec version is never mutated.** Including typo fixes. Publish a new version.
5. **Operators cannot alter encoding parameters.** Enforced in the engine, not just hidden in the UI.
6. **Nothing is auto-deleted.** Auto-stop marks and alerts; it never trims or discards.
7. **`null` means unknown; `0` means measured as zero.** Never conflate them in telemetry or storage.

---

## Architecture

```
capture engine (headless service, Rust)
  ├─ supervisor: state, DB, WebSocket server
  ├─ stream worker × N (separate processes) — DeckLink → ring → libav encode
  └─ derivative worker — claims jobs from the queue

operator UI (Qt 6 / QML) ──WebSocket + shared-memory preview──┘
admin / analytics (web) ──▶ database
```

- **Encode is libav in-process** in the capture path (D1). The derivative worker may use subprocess ffmpeg.
- **Engine and UI are separate processes.** A UI crash must not disturb a capture — this is tested, not assumed.
- **Preview frames go over shared memory**, never the WebSocket.

---

## Stack

| Layer | Choice |
|---|---|
| Engine core | Rust |
| DeckLink | C++ FFI shim (`native/decklink-shim`) over the DeckLink SDK |
| Encode | libavcodec / libavformat / libavutil, pinned + vendored |
| GPU | Vulkan compute (FFV1 encode/decode) |
| UI | Qt 6 / QML with a GPU-composited video surface |
| Database | SQLite v1; PostgreSQL is a scheduled migration (D3) |
| Platform | Windows |

---

## Repo layout

```
crates/
  capture-core/     ring buffer, encode, muxing, analysis
  engine/           supervisor, WebSocket server, state machines
  stream-worker/    per-stream process
  derivative-worker/
  catalog/          data model, migrations, queries
  qualify/          Station Qualification
  loadgen/          synthetic multi-stream load generator
native/
  decklink-shim/    C++ over the DeckLink SDK
ui/                 Qt 6 / QML operator UI
docs/
  design/           rationale
  spec/             binding specs
```

---

## Conventions

**Identifiers.** Public UIDs are Crockford base32 with a prefix and check character (`T-`, `V-`, `E-`, `O-`, `S-`, `P-`). Internal ids are UUIDv7. Never integer autoincrement — it breaks the multi-station merge (D3).

**Timestamps.** ISO 8601 UTC with explicit `Z`, everywhere: database, JSON, logs, filenames. No local time anywhere in the system.

**Errors are operator-facing.** They surface in the UI. Name the actual cause and the fix: `"staging 87% full: 11 TB of transfer backlog waiting on the share"`, not `"insufficient disk space"`. The operator's next action differs entirely.

**Controlled vocabularies are append-only.** `docs/spec/05-vocabularies.md`. Never remove or repurpose a value — historical rows carry it.

**Encoding parameters are not defaults.** They're constraints from archival practice and client policy (D4). Don't "improve" them without updating `01-encoding-parameters.md` and understanding why the value was chosen.

---

## Testing

**No code merges without tests covering its behaviour** — `docs/spec/07-testing-requirements.md` is binding, read it before opening a PR.

Correctness here is largely invisible at runtime: a wrong colorimetry tag plays fine, an unlogged dropped frame looks complete. Tests are the only thing that makes a silent defect loud, which is why several of them are guards rather than checks:

- **Golden-file encoding tests** may only change alongside `01-encoding-parameters.md`. If an expectation looks wrong, the spec is wrong — fix the spec first and say why.
- **Vocabularies are snapshot-tested.** Values may be added, never removed or respelled.
- **Every invariant above has a named test** (`06-agent-guardrails.md` §2.4).
- **Never mock away the capture hardware to get a green run.** Use `crates/loadgen` — it exercises the real encode and write path with synthetic frames, and it's the only way to self-verify the pipeline without a deck attached.

Enforcement: pre-push hook (`git config core.hooksPath .githooks`), a `Stop` hook that runs fmt/clippy/tests when Rust source changed, and CI on PR.

## Working on this repo

- **Phase-scoped work.** Each phase has its own spec; implement one phase per session. `docs/spec/10-phase-1.md` is the current one.
- **Don't build ahead.** Later phases are deliberately unspecified — the specs for them will be written when the preceding phase's results are known.
- **If a spec is wrong, fix the spec first**, then the code. A code change that contradicts a spec silently is the worst outcome.
- **Report blocked risks loudly.** Phase 1 in particular exists to falsify hardware assumptions; a negative result reported early is the deliverable, not a failure.
- **Starting on a new machine, or picking up cold?** Read `docs/plan/session-handoff.md` first. It records what is actually built versus specified, and which measured facts in the delivery plan describe a *specific box* rather than the current one.

## Commands

<!-- Fill in as the toolchain lands. -->

```
# build
# test
# run qualification
# run load generator
```
