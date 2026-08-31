# Data Model

**Status:** binding · **Date:** 2026-08-20
**Dialect:** SQLite for v1, written for a mechanical PostgreSQL migration (D3).

---

## 1. Portability rules (D3) — read before writing any SQL

These exist so the multi-station migration is a deployment change rather than a rewrite. They are not stylistic.

1. **Every primary key is a globally-unique `TEXT` id.** No `INTEGER PRIMARY KEY AUTOINCREMENT` on anything that will ever merge into a central database. This is the rule that makes a merge possible at all.
2. **Timestamps are ISO 8601 UTC `TEXT`** with an explicit `Z` (`2026-08-20T14:03:11.482Z`). Never `datetime('now')`, never local time, never epoch integers. Sortable as strings, unambiguous across stations.
3. **Types limited to `TEXT` / `INTEGER` / `REAL` / `BLOB`.** Booleans are `INTEGER` 0/1. JSON lives in `TEXT` (SQLite JSON1 and Postgres `JSONB` both parse it).
4. **No SQLite-specific SQL in application code.** Schema DDL may be dialect-specific and lives behind migrations; queries may not.
5. **Numbered migrations from commit one**, with a `schema_migrations` table. No ad-hoc `ALTER TABLE` outside a migration, ever.
6. **Foreign keys declared and enforced** (`PRAGMA foreign_keys = ON` at every connection — SQLite defaults it off, which is a trap).

Two id flavours, both `TEXT`:
- **Public UIDs** — `T-…`, `V-…`, etc. per `03-identifiers-and-packaging.md`. Used wherever a human or scanner is involved.
- **Internal ids** — UUIDv7 (or ULID) for everything else. Time-ordered, so index locality stays sane.

---

## 2. Core DDL

```sql
CREATE TABLE schema_migrations (
  version     INTEGER PRIMARY KEY,
  applied_at  TEXT NOT NULL
);

-- ---------- Catalog ----------

CREATE TABLE project (
  id            TEXT PRIMARY KEY,          -- P-…
  name          TEXT NOT NULL,
  customer      TEXT NOT NULL,
  contract_ref  TEXT,
  deadline      TEXT,                      -- ISO date
  notes         TEXT,
  created_at    TEXT NOT NULL,
  archived_at   TEXT
);

CREATE TABLE subproject (
  id             TEXT PRIMARY KEY,         -- S-…
  project_id     TEXT NOT NULL REFERENCES project(id),
  name           TEXT NOT NULL,
  source_format  TEXT NOT NULL,            -- 'Betacam SP', 'U-matic 3/4"', …
  cassette_size  TEXT,
  raster         TEXT NOT NULL,            -- 'ntsc_sd' | 'pal_sd' | 'hd_1080i' …
  aspect         TEXT NOT NULL,            -- '4:3' | '16:9'
  dest_masters   TEXT NOT NULL,            -- resolved path on the share
  dest_access    TEXT,                     -- NULL if no derivatives
  created_at     TEXT NOT NULL,
  archived_at    TEXT
);
CREATE INDEX idx_subproject_project ON subproject(project_id);

-- ---------- Specs: immutable, versioned (D5.8) ----------
-- A row IS a version. lineage_id groups versions of "the same" spec.

CREATE TABLE capture_spec (
  id             TEXT PRIMARY KEY,
  lineage_id     TEXT NOT NULL,
  version        INTEGER NOT NULL,
  subproject_id  TEXT NOT NULL REFERENCES subproject(id),
  name           TEXT NOT NULL,
  settings_json  TEXT NOT NULL,            -- full resolved parameter set
  policy_xml     TEXT,                     -- MediaConch policy (D4)
  policy_hash    TEXT,
  content_hash   TEXT NOT NULL,            -- hash of settings_json + policy_xml
  enabled        INTEGER NOT NULL DEFAULT 1,
  published_at   TEXT NOT NULL,
  published_by   TEXT NOT NULL REFERENCES operator(id),
  UNIQUE (lineage_id, version)
);
CREATE INDEX idx_capture_spec_subproject ON capture_spec(subproject_id);

CREATE TABLE derivative_spec (
  id             TEXT PRIMARY KEY,
  lineage_id     TEXT NOT NULL,
  version        INTEGER NOT NULL,
  subproject_id  TEXT NOT NULL REFERENCES subproject(id),
  name           TEXT NOT NULL,            -- short slug, used in filenames
  settings_json  TEXT NOT NULL,
  content_hash   TEXT NOT NULL,
  enabled        INTEGER NOT NULL DEFAULT 1,
  published_at   TEXT NOT NULL,
  published_by   TEXT NOT NULL REFERENCES operator(id),
  UNIQUE (lineage_id, version)
);
CREATE INDEX idx_derivative_spec_subproject ON derivative_spec(subproject_id);
```

**Immutability is enforced, not just documented** (D6.4). Add `BEFORE UPDATE` triggers on both spec tables that raise on any change to `settings_json`, `policy_xml`, or `content_hash`. `enabled` is the only mutable column. A trigger is the right place for this — application-layer discipline erodes.

```sql
-- ---------- Tapes ----------

CREATE TABLE tape (
  id                   TEXT PRIMARY KEY,   -- T-…
  subproject_id        TEXT NOT NULL REFERENCES subproject(id),
  title                TEXT NOT NULL,
  title_slug           TEXT NOT NULL,      -- derived, stored (filenames must be stable)
  customer_identifier  TEXT,
  metadata_json        TEXT,               -- client-supplied free fields
  created_at           TEXT NOT NULL,
  created_by           TEXT NOT NULL REFERENCES operator(id)
);
CREATE INDEX idx_tape_subproject ON tape(subproject_id);
CREATE INDEX idx_tape_customer_id ON tape(customer_identifier);
```

`title_slug` is **stored, not derived at write time.** Filenames must stay stable even if someone corrects a title's punctuation later.

```sql
-- ---------- Equipment, stations, people ----------

CREATE TABLE equipment (
  id              TEXT PRIMARY KEY,        -- V-… or E-…
  kind            TEXT NOT NULL,           -- 'vtr' | 'tbc' | 'frame_sync' | 'router' | 'other'
  make            TEXT,
  model           TEXT,
  serial          TEXT,
  formats_json    TEXT,                    -- supported tape formats (VTRs)
  transport_driver TEXT,                   -- 'sony9pin' | 'null'
  head_hours      REAL NOT NULL DEFAULT 0,
  maintenance_interval_hours REAL,
  notes           TEXT,
  retired_at      TEXT,
  created_at      TEXT NOT NULL
);

CREATE TABLE station (
  id          TEXT PRIMARY KEY,
  name        TEXT NOT NULL,
  hostname    TEXT,
  created_at  TEXT NOT NULL
);

CREATE TABLE capture_channel (
  id          TEXT PRIMARY KEY,            -- E-…
  station_id  TEXT NOT NULL REFERENCES station(id),
  card_model  TEXT NOT NULL,
  port_index  INTEGER NOT NULL,
  label       TEXT NOT NULL,               -- what's printed above the BNC
  enabled     INTEGER NOT NULL DEFAULT 1,
  UNIQUE (station_id, card_model, port_index)
);

CREATE TABLE station_qualification (
  id                  TEXT PRIMARY KEY,
  station_id          TEXT NOT NULL REFERENCES station(id),
  run_at              TEXT NOT NULL,
  hardware_fingerprint TEXT NOT NULL,      -- GPU, driver, CPU, NIC, staging volume
  ffmpeg_version      TEXT NOT NULL,
  correctness_pass    INTEGER NOT NULL,    -- Gate 1 — blocking
  results_json        TEXT NOT NULL,       -- Gate 2 — measured capacities
  notes               TEXT
);
CREATE INDEX idx_qual_station ON station_qualification(station_id, run_at DESC);

CREATE TABLE operator (
  id          TEXT PRIMARY KEY,            -- O-…
  name        TEXT NOT NULL,
  role        TEXT NOT NULL,               -- 'engineer' | 'operator'
  active      INTEGER NOT NULL DEFAULT 1,
  created_at  TEXT NOT NULL
);
```

```sql
-- ---------- Transfers ----------

CREATE TABLE transfer (
  id                    TEXT PRIMARY KEY,
  tape_id               TEXT NOT NULL REFERENCES tape(id),
  seq                   INTEGER NOT NULL,  -- t01, t02 … per tape
  transfer_mode         TEXT NOT NULL DEFAULT 'sdi_capture',   -- D5.3
  capture_spec_id       TEXT NOT NULL REFERENCES capture_spec(id),
  resolved_settings_json TEXT NOT NULL,    -- expanded snapshot (D5.8)
  station_id            TEXT NOT NULL REFERENCES station(id),
  capture_channel_id    TEXT NOT NULL REFERENCES capture_channel(id),
  operator_id           TEXT NOT NULL REFERENCES operator(id),
  vtr_id                TEXT REFERENCES equipment(id),
  signal_chain_json     TEXT,              -- ordered equipment ids
  qualification_id      TEXT REFERENCES station_qualification(id),

  started_at            TEXT NOT NULL,
  ended_at              TEXT,
  state                 TEXT NOT NULL,     -- see 05-vocabularies.md
  failure_cause         TEXT,              -- controlled vocabulary

  encoder_backend       TEXT,              -- 'vulkan' | 'cpu'
  encoder_details_json  TEXT,              -- versions, GPU, driver, slice count

  dropped_frames        INTEGER NOT NULL DEFAULT 0,
  freeze_events         INTEGER NOT NULL DEFAULT 0,
  tc_discontinuities    INTEGER NOT NULL DEFAULT 0,
  qc_json               TEXT,              -- summary stats
  qc_verdict            TEXT,              -- 'pass' | 'reject' | NULL

  package_path          TEXT,              -- staging path
  package_layout_version INTEGER,
  master_sha256         TEXT,
  master_bytes          INTEGER,
  duration_seconds      REAL,

  UNIQUE (tape_id, seq)
);
CREATE INDEX idx_transfer_tape    ON transfer(tape_id);
CREATE INDEX idx_transfer_state   ON transfer(state);
CREATE INDEX idx_transfer_started ON transfer(started_at);

CREATE TABLE transfer_event (
  id           TEXT PRIMARY KEY,
  transfer_id  TEXT NOT NULL REFERENCES transfer(id),
  at           TEXT NOT NULL,
  timecode     TEXT,                       -- source TC if known
  kind         TEXT NOT NULL,              -- controlled vocabulary
  severity     TEXT NOT NULL,              -- 'info' | 'warn' | 'error'
  detail_json  TEXT
);
CREATE INDEX idx_event_transfer ON transfer_event(transfer_id, at);

CREATE TABLE segment_marker (
  id           TEXT PRIMARY KEY,
  transfer_id  TEXT NOT NULL REFERENCES transfer(id),
  at           TEXT NOT NULL,
  frame_number INTEGER NOT NULL,
  timecode     TEXT,
  label        TEXT,
  created_by   TEXT NOT NULL REFERENCES operator(id)
);
CREATE INDEX idx_marker_transfer ON segment_marker(transfer_id, frame_number);
```

```sql
-- ---------- Delivery ----------

CREATE TABLE destination (
  id                   TEXT PRIMARY KEY,
  name                 TEXT NOT NULL,
  uri                  TEXT NOT NULL,
  verification_policy  TEXT NOT NULL,      -- 'inline' | 'deferred' | 'server_agent'
  enabled              INTEGER NOT NULL DEFAULT 1
);

CREATE TABLE transfer_delivery (
  id              TEXT PRIMARY KEY,
  transfer_id     TEXT NOT NULL REFERENCES transfer(id),
  destination_id  TEXT NOT NULL REFERENCES destination(id),
  state           TEXT NOT NULL,           -- controlled vocabulary
  bytes_copied    INTEGER NOT NULL DEFAULT 0,
  attempts        INTEGER NOT NULL DEFAULT 0,
  last_error      TEXT,
  verified_at     TEXT,
  verify_method   TEXT,                    -- how it was actually verified
  UNIQUE (transfer_id, destination_id)
);
CREATE INDEX idx_delivery_state ON transfer_delivery(state);

-- ---------- Derivative queue (claim/lease — remote-worker ready) ----------

CREATE TABLE derivative_job (
  id                  TEXT PRIMARY KEY,
  transfer_id         TEXT NOT NULL REFERENCES transfer(id),
  derivative_spec_id  TEXT NOT NULL REFERENCES derivative_spec(id),
  state               TEXT NOT NULL,       -- controlled vocabulary
  priority            INTEGER NOT NULL DEFAULT 100,
  source_location     TEXT,                -- 'staging' | 'share' (D5.7)
  output_path         TEXT,
  attempts            INTEGER NOT NULL DEFAULT 0,
  preempt_count       INTEGER NOT NULL DEFAULT 0,   -- D2
  last_error          TEXT,
  claimed_by          TEXT,                -- worker id
  claimed_at          TEXT,
  lease_expires_at    TEXT,
  created_at          TEXT NOT NULL,
  completed_at        TEXT,
  UNIQUE (transfer_id, derivative_spec_id)
);
CREATE INDEX idx_derivjob_claimable ON derivative_job(state, priority, created_at);
CREATE INDEX idx_derivjob_lease     ON derivative_job(lease_expires_at);

-- ---------- Audit (D6.5) ----------

CREATE TABLE audit_log (
  id           TEXT PRIMARY KEY,
  at           TEXT NOT NULL,
  operator_id  TEXT REFERENCES operator(id),
  action       TEXT NOT NULL,
  entity_type  TEXT NOT NULL,
  entity_id    TEXT,
  detail_json  TEXT
);
CREATE INDEX idx_audit_at ON audit_log(at);
```

---

## 3. Notes on specific choices

**Telemetry is not in the database.** Per-stream statistics at several Hz across 16 streams would be millions of rows per shift for data that is only interesting in aggregate. Stream it live over the UI contract (`04-engine-ui-contract.md`), write the *summary* to `transfer.qc_json`, and write the full timeseries into the package's `capture.json`. The database holds records, not samples.

**`UNIQUE (transfer_id, derivative_spec_id)`** prevents duplicate enqueue. Bulk regeneration under a new spec version creates jobs against the new `derivative_spec_id`, so it doesn't collide with completed work under the old one — which is exactly the behaviour you want.

**Job claiming** is a single conditional update, never read-then-write:

```sql
UPDATE derivative_job
   SET state = 'running', claimed_by = ?, claimed_at = ?, lease_expires_at = ?
 WHERE id = (SELECT id FROM derivative_job
              WHERE state = 'pending'
                 OR (state = 'running' AND lease_expires_at < ?)
              ORDER BY priority, created_at LIMIT 1)
   AND (state = 'pending'
        OR (state = 'running' AND lease_expires_at < ?))
RETURNING *;
```

This is correct on SQLite today and on Postgres later (add `FOR UPDATE SKIP LOCKED` in the subquery when you migrate). Workers renew the lease periodically while working; a dead worker's job returns to the pool automatically.

**`transfer.seq` is per tape and never reused.** A failed transfer keeps its number. Nothing is overwritten (D6.3).

**`resolved_settings_json` duplicates the spec deliberately.** That redundancy is the entire point of D5.8 — it's what makes a 2026 capture still describable in 2031 after the spec has moved on.
