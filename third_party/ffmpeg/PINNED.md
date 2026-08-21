# Pinned FFmpeg

**Status:** record · **Pinned:** 2026-08-21

`docs/spec/10-phase-1.md` §4 requires FFmpeg to be pinned and vendored, and forbids
building against a system FFmpeg. This file is the human-readable record; the machine
-readable pin is `pin.json`, which `tools/fetch-ffmpeg.ps1` and CI both read.

---

## Current pin

| | |
|---|---|
| Version | `n9.0.1-6-g9d4ca21220` (release 9.0.1 "Lei", + 6 commits) |
| Source | [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds), tag `autobuild-2026-08-21-13-40` |
| Asset | `ffmpeg-n9.0.1-6-g9d4ca21220-win64-gpl-shared-9.0.zip` |
| SHA-256 | `52d6d3bd85a8f8c6a1946d63fc6537d4507422d13af2769ee2317efa794bafdc` |
| Size | 76,435,195 bytes |
| Toolchain | mingw-w64 cross build, gcc 15.2.0 (crosstool-NG 1.28.0.23_185f348) |

Install with:

```
powershell -ExecutionPolicy Bypass -File tools/fetch-ffmpeg.ps1
```

`bin/` and `lib/` are gitignored. `include/` is committed, because
`06-agent-guardrails.md` §2.5 requires grepping the vendored headers for a symbol
before writing a libav call, and that has to work offline. Re-running the fetch script
refreshes the headers, so **changing the pin shows up as a header diff in review.**

---

## Why a dated tag and not `latest`

BtbN publishes a rolling `latest` tag whose assets are replaced on every rebuild. The
same filename downloaded an hour apart is a different binary — we observed exactly that
while choosing this pin. The dated `autobuild-*` tag is immutable, so it is what
`pin.json` points at.

---

## Configure flags of the pinned build

Recorded because `01-encoding-parameters.md` §6 requires the FFmpeg version and build
to be reproducible from a transfer record years later.

```
--enable-gpl --enable-version3 --disable-debug --enable-shared --disable-static
--disable-w32threads --enable-pthreads --enable-vulkan --enable-libplacebo
--enable-libx264 --enable-libx265 --enable-libvpx --enable-libsvtav1 --enable-libaom
--enable-libopus --enable-libvorbis --enable-libmp3lame --enable-libzimg
--enable-vaapi --enable-amf --enable-ffnvcodec --enable-cuda-llvm --enable-libvpl
--enable-opencl  ... (full string in the `configuration:` line of `ffmpeg -version`)
```

**Note what is absent: `--enable-libshaderc` and `--enable-libglslang`.** The Vulkan
compute codecs are nonetheless present and their shaders link at runtime, so this build
carries its SPIR-V by another route. If a shader-level fault is ever suspected, a source
build with shaderc is the way to test it — that is what `tools/build-ffmpeg.ps1` is for.

---

## Verified against this build

`ffmpeg -encoders`, `-decoders`, `-hwaccels`, `-h encoder=ffv1_vulkan`, run 2026-08-21.
This is the verification `01-encoding-parameters.md` §1 asks for before Phase 1 closes.

| Check | Result |
|---|---|
| `ffv1` encoder (CPU) | present |
| `ffv1_vulkan` encoder | present |
| `ffv1` decoder | present, **"Supported hardware devices: vulkan"** — the Vulkan decode path is an hwaccel on the CPU decoder, not a separate `ffv1_vulkan` decoder entry |
| `vulkan` hwaccel | present |
| Other Vulkan encoders | `av1_vulkan`, `h264_vulkan`, `hevc_vulkan`, `prores_ks_vulkan` |

### Parameter deviations from `01-encoding-parameters.md` §1

Found by inspecting this build rather than assuming. **Neither is a spec error to
"fix" in code** — both need the spec updated first, per `CLAUDE.md`.

**`-coder 1` is deprecated on the CPU encoder and invalid on the Vulkan one.**
The CPU `ffv1` encoder lists `rice=0`, `range_def=-2`, `range_tab=2`, and
`ac=1 (… exists for compatibility and is deprecated)`. `ffv1_vulkan` lists only
`rice=0`, `range_def=-2`, `range_tab=2` — no `1`. The portable spelling of the spec's
intent ("range coder") is **`-coder 2`**.

**`-slices 24` has no direct Vulkan equivalent.** `ffv1_vulkan` exposes `-slices_h` and
`-slices_v` — a slice *grid*, not a count. The spec already says slice count is a tuning
parameter to be determined per (resolution × backend) during qualification; this is the
concrete shape that takes.

---

## Working state of the FFV1 Vulkan encoder

**Present is not the same as working.** On the development machine this encoder does not
produce a file for any Phase 1 raster. See
`docs/plan/findings/2026-08-21-ffv1-vulkan.md` for the full result and
`tools/verify-ffv1-vulkan.ps1` to reproduce it. Re-run that probe after any change to
the pin, the GPU, or the driver.

---

## History

| Date | Version | Why |
|---|---|---|
| 2026-08-21 | `n9.0.1-6-g9d4ca21220` | Initial pin. Replaced an unpinned system FFmpeg (gyan.dev git build, 2025-06-17) whose `ffv1_vulkan` shader failed to compile — that snapshot predates the finished encoder. |
