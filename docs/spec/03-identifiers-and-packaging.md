# Identifiers, Naming & Packaging

**Status:** binding · **Date:** 2026-08-20

---

## 1. Identifier format

Every entity that a human or a scanner ever refers to gets a UID of the form:

```
<prefix>-<10 chars Crockford base32><1 check char>
```

Example: `T-4B7K2QM9XZ8`

### 1.1 Prefixes

| Prefix | Entity |
|---|---|
| `T-` | Tape |
| `V-` | VTR |
| `E-` | Other equipment (TBC, frame sync, router, capture channel) |
| `O-` | Operator badge |
| `S-` | Sub-project |
| `P-` | Project |

The prefix makes every scan self-describing, which is what allows the scan router (§3) to work without the operator focusing a field first.

### 1.2 Alphabet and check character

**Crockford base32** — digits `0-9` and letters `A-Z` excluding `I`, `L`, `O`, `U`. Chosen because it survives being read aloud over a phone, hand-copied onto a work order, and OCR'd off a smudged label. Decoding is case-insensitive and treats `I`/`l` as `1` and `O` as `0`.

The check character uses Crockford's modulo-37 check symbol, which extends the alphabet with `*`, `~`, `$`, `=`, `U` for check positions only. Validate on every scan and every manual entry, before any database lookup.

**Body is random, not sequential.** 10 characters of base32 is 50 bits — collision risk is negligible at any realistic scale, and random IDs avoid leaking client volume on a label. Generate, check for collision, insert; retry on the (vanishingly rare) conflict.

### 1.3 Human-readable line

Every printed barcode carries the full UID in plain text beneath it, in a font where `0`/`O` and `1`/`I` are unambiguous. Non-negotiable: scanners fail, labels get damaged, and someone will eventually type one in.

---

## 2. Barcodes

**Default symbology: Code 128** — linear, prints well on a label edge, encodes the full alphabet compactly.

**Alternative: Data Matrix**, selectable per project. 2D codes read far more reliably at small sizes and on curved cassette spines. Offer it wherever label real estate is tight; some small-format tapes have nowhere to put a readable linear code.

Label layout is a print template per project, holding at minimum: barcode, human-readable UID, title (truncated), and format. Print in batches at the sub-project level.

---

## 3. The scan router

Barcode scanners are keyboard wedges — they type into whatever has focus, which is a reliable source of data-entry bugs.

**Design:** a single scan router owns all scanner input at the application level, regardless of UI focus.

- Configure scanners to emit a **prefix and suffix sentinel** (commonly `STX`/`CR`) so the router can distinguish a scan from typing.
- On a complete scan: validate the check character, dispatch on prefix, and route to whatever the current workflow expects.
- Unknown prefix, bad check character, or an entity that doesn't exist → an explicit, audible rejection. Never silently ignore, and never let a malformed scan land in a text field.
- The operator can scan tape, VTR, and badge **in any order**; the workflow collects what it needs and tells them what's still missing.

---

## 4. Package layout

One directory per transfer. Version this layout — it's in `package_layout_version` on the transfer record.

```
<TAPE_UID>_<title-slug>_t<NN>/
  <TAPE_UID>_<title-slug>_t<NN>.mkv              preservation master (FFV1)
  <TAPE_UID>_<title-slug>_t<NN>.framemd5         frame-level fixity
  <TAPE_UID>_<title-slug>_t<NN>.qctools.xml.gz   QC analysis
  <TAPE_UID>_<title-slug>_t<NN>.capture.json     machine-readable transfer record
  <TAPE_UID>_<title-slug>_t<NN>.mediainfo.json   as-built technical metadata
  <TAPE_UID>_<title-slug>_t<NN>.mediaconch.xml   policy validation report
  <TAPE_UID>_<title-slug>_t<NN>.notes.txt        operator notes (omitted if empty)
  checksums.sha256
```

Access copies live in the sibling `access/` tree under the sub-project, named to correlate:

```
<share>/<project>/<subproject>/masters/<package dirs...>
<share>/<project>/<subproject>/access/<TAPE_UID>_<title-slug>_t<NN>_<derivspec>.mov
```

**Naming rules:**
- `<title-slug>`: lowercase, ASCII, `[a-z0-9-]` only, collapse runs of `-`, truncate to 64 chars. Transliterate accents; never emit non-ASCII into a filename that crosses SMB.
- `t<NN>`: transfer sequence for that tape, zero-padded from `01`. A re-transfer increments it; nothing is ever overwritten.
- `<derivspec>`: the derivative spec's short name, so multiple access copies of one master don't collide.
- Total path length: keep under 255 characters. Windows path limits will bite on nested project/sub-project names — validate at sub-project creation, not at write time.

---

## 5. Embedded technical metadata (D4)

Written into Matroska tags at capture. The file must be self-describing once separated from the database — and it will be.

| Tag | Content |
|---|---|
| `TAPE_UID` | Tape identifier |
| `SOURCE_FORMAT` | e.g. `Betacam SP`, `U-matic 3/4"` |
| `CASSETTE_SIZE` | Small / Large / etc. |
| `TITLE` | Tape title |
| `CUSTOMER_IDENTIFIER` | Client's own reference |
| `PROJECT` / `SUBPROJECT` | Names and UIDs |
| `DIGITIZATION_DATE` | ISO 8601 UTC |
| `OPERATOR` | Operator UID (not a personal name — see privacy note) |
| `VTR` | Make, model, serial, UID |
| `SIGNAL_CHAIN` | Ordered list of equipment UIDs and descriptions |
| `CAPTURE_DEVICE` | Card model, channel |
| `ENCODER` | FFmpeg version, encoder name, backend (`vulkan`/`cpu`), GPU + driver if applicable |
| `CAPTURE_SPEC` | Spec name, version, content hash |
| `SOFTWARE` | adapt-av version and build |

Record the **operator UID** rather than a personal name — the name is resolvable from the catalog, and files often outlive employment. Same reasoning for equipment: UID plus descriptive text, so the record is both stable and readable.

---

## 6. `capture.json` — the machine-readable record

The sidecar that makes a package independently interpretable. At minimum:

- Full transfer record (see `02-data-model.md`): ids, timestamps, operator, station, channel, outcome, failure cause.
- **Resolved capture spec snapshot** — expanded values, not a reference.
- Full signal chain with equipment UIDs.
- Encoder details: FFmpeg version, encoder name, backend, GPU/driver, slice count, Station Qualification report id.
- QC results: dropped frames (with timecodes), freeze events, black runs, silence runs, timecode discontinuities, signalstats summary, per-channel audio statistics.
- Segment markers.
- Event log for the transfer.
- Checksums: master SHA-256, framemd5 file SHA-256.
- `package_layout_version`.

Write it as the **last** step before the package is sealed, so it can record the final checksum and outcome. Schema-version it.
