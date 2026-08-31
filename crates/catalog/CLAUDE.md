# catalog

Data model, migrations, queries. SQLite for v1; PostgreSQL is a scheduled migration, not a hypothetical (D3).

Full DDL and rationale: `docs/spec/02-data-model.md`.

## Rules specific to this crate

**Migrations are append-only and immutable once applied.** Never edit an existing migration — it silently diverges any database that already ran it, which is unrecoverable in the field. Add a new numbered one. A `PreToolUse` hook denies edits to existing migration files.

**Portability discipline is not stylistic** — it's what makes the Postgres migration mechanical rather than a rewrite:

- Every primary key is a globally-unique `TEXT` id. **No integer autoincrement anywhere that will merge.** This is the rule that makes a multi-station merge possible at all.
- Timestamps are ISO 8601 UTC `TEXT` with explicit `Z`. Never `datetime('now')`, never local time.
- Types limited to `TEXT` / `INTEGER` / `REAL` / `BLOB`. Booleans are `INTEGER` 0/1. JSON in `TEXT`.
- No SQLite-specific SQL in application code. DDL may be dialect-specific and lives behind migrations; queries may not.
- `PRAGMA foreign_keys = ON` on **every** connection — SQLite defaults it off, and that default has bitten every project that assumed otherwise.

**Spec immutability is enforced by trigger** (D6.4), not by application discipline. `BEFORE UPDATE` triggers on `capture_spec` and `derivative_spec` raise on any change to `settings_json`, `policy_xml`, or `content_hash`. `enabled` is the only mutable column. Don't route around this — application-layer discipline erodes and the whole point of D5.8 is that a 2026 capture stays describable in 2031.

**`resolved_settings_json` duplicates the spec deliberately.** That redundancy is the feature. Don't normalize it away.

**Job claiming is a single conditional update**, never read-then-write — see `02-data-model.md` §3 for the query. Getting this wrong means two workers transcode the same file, which is wasteful now and incorrect once a remote worker exists.

## Vocabularies

`docs/spec/05-vocabularies.md` is append-only. A snapshot test fails if any value disappears or changes spelling. Renaming an enum variant in Rust without updating the spec — or vice versa — orphans historical rows that still carry the old string.

## Testing

Every migration has an up-test. Trigger-enforced immutability is tested by attempting the forbidden `UPDATE` and asserting it raises. 80% line coverage floor applies to this crate (`docs/spec/07-testing-requirements.md` §2).
