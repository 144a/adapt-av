# Finding — the spec's CLI form silently drops colour primaries and field order

**Date:** 2026-08-21 · **Status:** open, needs a spec change
**Bears on:** `01-encoding-parameters.md` §2, acceptance criterion #2, guardrail §2.1
**Severity:** high — this is the failure mode the project exists to prevent

---

## What happens

`01-encoding-parameters.md` §2 gives the source-format tagging in `ffmpeg` CLI form:
`-color_primaries`, `-color_trc`, `-colorspace`, `-field_order`. Written literally as
output options on an FFV1/Matroska encode, **two of the four do not reach the file.**

Encoding 720×486 with the spec's own values, then probing the result:

| Tag | Passed on the command line | In the file |
|---|---|---|
| `display_aspect_ratio` | `-aspect 4:3` | `4:3` ✓ |
| `color_space` | `-colorspace smpte170m` | `smpte170m` ✓ |
| `color_primaries` | `-color_primaries smpte170m` | **`unknown`** ✗ |
| `color_trc` | `-color_trc bt709` | **absent** ✗ |
| `field_order` | `-field_order bt` | **`progressive`** ✗ |

Re-encoding the identical source through the `setparams` filter instead:

```
-vf setparams=color_primaries=smpte170m:color_trc=bt709:colorspace=smpte170m:field_mode=bff
```

gives `color_primaries=smpte170m` and `field_order=bt`. Same encoder, same container,
same values — correct this time.

## Why it matters more than it looks

The two tags that vanish are the two the specs single out as most dangerous:

- **Field order.** `01-…` §2: *"525/60 is bottom-field-first; 625/50 SDI is top-field-first.
  This is the single most common tagging error in tape digitization and it is invisible
  until someone deinterlaces."* The file here claims **progressive** for interlaced NTSC.
- **Colour primaries.** `smpte170m` vs `bt709` is the BT.601/BT.709 confusion that
  `design §A2` calls the number-one archival defect.

And the failure is silent in every direction. The command exits 0. The file plays. The
picture looks right. Nothing surfaces until someone deinterlaces a master years later and
the fields comb — by which point every file made under this configuration is wrong, and
`06-agent-guardrails.md` §1's opening claim ("a wrong `-color_trc` produces a file that
plays perfectly and is wrong forever") has come true literally.

## Cause

Output options like `-color_primaries` set fields on the `AVCodecContext`. What the
Matroska muxer writes comes from the stream's colour properties as the encoder reports
them, and for FFV1 not every field survives that trip. `setparams` sets the properties on
the **frames**, which do carry through. This is a long-standing FFmpeg sharp edge, not a
bug in this build — but the spec is written as though the CLI form were sufficient, and
it is not.

## What to change

**The spec first, then the code** (`CLAUDE.md`). Concretely:

1. **`01-encoding-parameters.md` §2 gains a note** that the CLI form is illustrative of
   *intent*, not a working incantation, and that tagging must be verified in the output
   rather than assumed from the flags. Give the `setparams` form as the CLI equivalent.
2. **The capture path is unaffected in mechanism but not in risk.** Per D1 the encoder is
   libav in-process, so it sets these on the `AVCodecContext` *and* on each `AVFrame`
   (`AVFrame.color_primaries`, `color_trc`, `colorspace`, and the interlace flags). Doing
   only the former reproduces this bug in Rust. Note it in `crates/capture-core`.
3. **The golden-file test must assert the tags in the output**, via
   `mediainfo --Output=JSON`, and must never assert that the right flags were passed.
   This finding is the argument for that harness existing: a test written against the
   *inputs* would be green right now on a wrongly-tagged file.

## Effect on the plan

- New finding **F8** in `docs/plan/phase-1-delivery-plan.md`.
- **PR 5 must not be written from the spec's CLI form.** It writes frame-level colour
  properties and proves them by reading the file back.
- Acceptance criterion #2 ("confirmed via MediaInfo") already demands output-side
  verification. This finding shows why that wording was chosen and why it must not be
  softened into checking the encoder configuration.
- Worth re-checking once MediaInfo is installed (H3): `ffprobe` and `mediainfo` read
  Matroska colour elements slightly differently, and acceptance #2 names MediaInfo
  specifically.

## Reproduce

```
tools/verify-ffv1-vulkan.ps1     # unrelated, but shows the vendored ffmpeg path
```

Then, with `third_party/ffmpeg/bin/ffmpeg.exe`:

```
ffmpeg -f lavfi -i "smptebars=size=720x486:rate=30000/1001:duration=1" \
       -c:v ffv1 -level 3 -coder 2 -context 1 -g 1 -slicecrc 1 -pix_fmt yuv422p10le \
       -color_primaries smpte170m -color_trc bt709 -colorspace smpte170m \
       -field_order bt -aspect 4:3 out.mkv

ffprobe -v error -select_streams v:0 \
        -show_entries stream=color_primaries,color_trc,color_space,field_order \
        -of default=noprint_wrappers=1 out.mkv
```
