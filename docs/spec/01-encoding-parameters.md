# Encoding Parameter Reference

**Status:** binding · **Date:** 2026-08-20

The highest-stakes document in the set. Every parameter here is either dictated by archival practice or by a client policy — get one wrong and every file produced before it's noticed must be remade. Per D4 these are **hard constraints**, not defaults: not operator-visible, not editable without the engineer role.

Parameters are given in `ffmpeg` CLI form because that's the readable notation and it's what the derivative worker actually uses. The capture path sets the equivalent fields on `AVCodecContext` / `AVDictionary` directly (D1).

> **Verify against your build before Phase 1 closes.** Encoder names, option spellings, and Vulkan availability vary across FFmpeg versions. Run `ffmpeg -encoders`, `ffmpeg -h encoder=ffv1`, and `ffmpeg -hwaccels` against the pinned build and record the results in the Station Qualification report.

---

## 1. Preservation master — FFV1 in Matroska

Non-negotiable for all captures (D5.4).

```
-c:v ffv1
-level 3
-coder 1
-context 1
-g 1
-slices 24
-slicecrc 1
-pix_fmt yuv422p10le
```

| Option | Value | Why it must be this |
|---|---|---|
| `-level 3` | FFV1 version 3 | The IETF-standardized version (RFC 9043). Levels below 3 lack slices, slice CRCs, and the standardized bitstream. |
| `-coder 1` | Range coder | Better compression than Golomb/Rice on noisy analog-sourced material. |
| `-context 1` | Large context model | Better compression; the cost is small and the machine has GPU headroom. |
| `-g 1` | GOP size 1 | All-intra. Required: enables frame-accurate seek and contains any corruption to one frame. |
| `-slicecrc 1` | On | Per-slice CRC inside the bitstream. This is permanent, in-file corruption detection — the single cheapest preservation feature available. |
| `-pix_fmt yuv422p10le` | 10-bit 4:2:2 | Matches SDI. Never truncate to 8-bit, including for analog sources — the frame synchronizer outputs 10-bit and that's what arrives. |

**`-slices` is a tuning parameter, not a constant.** 24 is the archival community's SD default. Slice count trades compression ratio against parallelism and CRC granularity, and the Vulkan encoder's optimum will differ from the CPU encoder's — likely higher, especially at HD. **Determine it during Station Qualification per (resolution × encoder backend) and record the chosen value in the capture spec.** Valid values are constrained by FFV1's slice geometry; verify acceptance against the build rather than assuming an arbitrary integer works.

**Container:** Matroska (`.mkv`). Chosen because it survives truncation — a power loss mid-capture yields a playable, salvageable file, where MOV would lose everything to a missing `moov` atom.

**Audio in the master:**
```
-c:a pcm_s24le -ar 48000
```
Never resample. Never dither. Channel count and mapping come from the capture spec (`02-data-model.md`, `capture_spec.audio_map`), validated against the actual SDI stream at pre-flight.

---

## 2. Source format tagging — the most common archival defect

These are per-source-format and are **written by the software from the sub-project's declared format**. They are never inferred from the signal and never operator-editable.

| | NTSC SD | PAL SD | HD 1080i |
|---|---|---|---|
| Raster | 720 × 486 | 720 × 576 | 1920 × 1080 |
| Frame rate | 30000/1001 | 25 | 30000/1001 or 25 |
| `-color_primaries` | `smpte170m` | `bt470bg` | `bt709` |
| `-color_trc` | `bt709` | `bt709` | `bt709` |
| `-colorspace` | `smpte170m` | `bt470bg` | `bt709` |
| `-field_order` | `bt` (bottom first) | `tt` (top first) | `tt` (top first) |

**Notes that matter:**

- **NTSC is 720×486, not 720×480.** Capture the full raster; the extra lines carry real picture information on many tapes and cropping is irreversible.
- **Field order genuinely differs between 525 and 625 line systems.** 525/60 is bottom-field-first; 625/50 SDI is top-field-first. This is the single most common tagging error in tape digitization and it is invisible until someone deinterlaces.
- **`-color_trc bt709` on SD is correct and looks wrong.** BT.601 does not define a distinct transfer characteristic; `bt709` is the conventional and interoperable tagging. Don't let a well-meaning reviewer "fix" it.
- **Set DAR, let PAR derive.** Use `-aspect 4:3` or `-aspect 16:9` from the sub-project's declared aspect rather than computing a sample aspect ratio by hand. Fewer places to make an arithmetic error.

---

## 3. Access copies — derivative worker only

Generated only by the deferred queue (D5.5), never during capture. Source is always the FFV1 master.

### 3.1 Deinterlacing

Masters stay interlaced. Access copies normally do not.

```
-vf bwdif=mode=0
```

`bwdif` over `yadif` — noticeably better quality at similar cost. Field order comes from the **master's tagging**, never from re-detection.

| Mode | Result | Use |
|---|---|---|
| `mode=0` | One output frame per input frame; frame rate preserved | **Default.** Duration and timecode correlation match the master. |
| `mode=1` | Field-rate output (2× frame rate) | Smoother motion; produces a file that no longer aligns frame-for-frame with the master. Offer, don't default. |

Expose as an explicit per-derivative-spec choice — the two produce very different files and clients care which they got.

### 3.2 ProRes

```
-c:v prores_ks -profile:v <n> -pix_fmt yuv422p10le -vendor apl0
-c:a pcm_s24le -ar 48000
```
Container `.mov`.

| `-profile:v` | Flavor | Typical use |
|---|---|---|
| `0` | Proxy | Rough review |
| `1` | LT | Lightweight viewing copy |
| `2` | 422 | General access |
| `3` | HQ | **Default** for editorial delivery |
| `4` | 4444 | Only if alpha is ever needed — it isn't here |

`prores_ks` rather than `prores` or `prores_aw`: more controllable and honours the profile setting properly.

### 3.3 H.264 / H.265

CPU encoders (`libx264` / `libx265`), not NVENC/QSV/AMF. The derivative worker is not realtime-constrained, and CPU encoders give better quality per bit and bit-identical output across machines — which matters when a client re-requests a file.

```
# H.264
-c:v libx264 -profile:v high -pix_fmt yuv420p -crf 18 -preset medium
-c:a aac -b:a 192k

# H.265
-c:v libx265 -pix_fmt yuv420p -crf 20 -preset medium
-c:a aac -b:a 192k
```
Container `.mp4`, plus `-movflags +faststart` for anything delivered for web playback.

CRF range 18–23 (H.264) / 20–24 (H.265) depending on the sub-project's quality target. Record the exact value in the derivative spec — never leave it to an encoder default.

### 3.4 Scaling for access copies

Access copies from SD are usually wanted square-pixel:

```
-vf bwdif=mode=0,scale=<w>:<h>,setsar=1
```

| Source | 4:3 target | 16:9 target |
|---|---|---|
| NTSC 720×486 | 640×480 | 854×480 |
| PAL 720×576 | 768×576 | 1024×576 |

Scaling is optional per derivative spec. HD access copies normally keep 1920×1080.

---

## 4. Analysis and QC — computed during capture

Run alongside the master encode, from the same ring buffer. These feed the telemetry stream, the QC gate, and the QCTools sidecar.

| Filter | Purpose | Notes |
|---|---|---|
| `signalstats` | Luma/chroma statistics, broadcast-range violations | The core of QCTools output. YAVG feeds auto-stop. |
| `freezedetect` | **Frame-sync freeze detection** | Critical — see design §1.2. A frame synchroniser holds the last good frame when its input drops, so the SDI stream looks healthy during dropout. This filter is your primary video-path dropout signal. |
| `blackdetect` | Black runs | Feeds auto-stop and head/tail identification. |
| `astats` | Per-channel audio statistics | Peak, RMS, clip count. |
| `silencedetect` | Silent runs per channel | Feeds auto-stop. |
| `ebur128` | Loudness | Useful for access-copy QC; not a master concern. |
| `cropdetect` | Pillarbox/letterbox detection | Advisory only — never auto-crop a master. |

**Thresholds are per capture spec**, not global. `freezedetect` in particular needs tuning: a noise-free digital source freezes exactly, an analog source through a frame sync may vary slightly frame to frame. Start around `freezedetect=n=0.001:d=2` and calibrate per format during Phase 1.

**Fixity outputs, generated during capture:**
```
-f framemd5    →  <package>/<name>.framemd5
```
Plus a whole-file SHA-256 computed on the write path and recorded at close.

---

## 5. MediaConch policy gate (D4)

Every capture spec references a MediaConch policy file. On transfer close:

1. Run `mediaconch --policy=<policy.xml> <master.mkv>`.
2. **Pass → transfer may be marked complete.** Fail → transfer is marked `qc_reject` with the policy report attached to the package; the file is never delivered.
3. The policy XML is stored alongside the spec version and its hash recorded in the transfer record, so the exact policy applied is reconstructible years later.

Policies are supplied by, or agreed with, the client. Where a client has no policy, generate one from the capture spec's own parameters — a policy that merely asserts "this file is what we said we'd make" still catches encoder misconfiguration and silent parameter drift.

---

## 6. What must be recorded per transfer

For every capture, persist alongside the file:

- The full resolved parameter set actually used (not the spec reference — the expanded values).
- FFmpeg version string, libavcodec version, and the encoder name actually selected.
- Encoder backend (`vulkan` | `cpu`) and, if Vulkan, the GPU model and driver version.
- Slice count used.
- Station Qualification report id in force at capture time.

This is what makes a five-year-old file diagnosable. It costs a few hundred bytes.
