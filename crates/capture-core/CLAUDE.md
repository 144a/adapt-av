# capture-core

The hot path: DeckLink frames → ring buffer → libav encode → Matroska. Everything here runs while a tape is playing, and a tape does not rewind for free — a fault mid-transfer costs the operator the whole pass and puts wear on an irreplaceable object.

## Rules specific to this crate

**Invariant D6.1 applies hardest here: capture frames are never dropped silently.** If a frame cannot be encoded, record a dropped-frame event with its timecode and fail the transfer's QC. Never drop without a record, and never let the failure surface only as a log line.

**No panics.** No `.unwrap()`, `.expect()`, `panic!`, `todo!`, or `unimplemented!` in any code reachable from the frame callback. A panic in a stream worker takes down a transfer mid-tape. Propagate errors; the supervisor decides what to do. A `PostToolUse` hook scans for these and will flag them — if one is genuinely correct, leave a comment saying why.

**No allocation in the frame callback.** Buffers are pooled and pre-allocated. The callback runs at frame rate on every one of up to 16 streams.

**Never discard a `Result`.** `let _ = something()?` in this crate is a silent frame loss waiting to happen.

**Preview is best-effort, capture is guaranteed.** Under pressure, drop preview frames first, then alert, then log. Never sacrifice a capture frame to keep a preview smooth.

## libav

FFmpeg is pinned and vendored. **Never write a libav call without grepping `third_party/ffmpeg/include` for the symbol first** — the API is versioned and removed functions (`avcodec_encode_video2`, `av_free_packet`, …) are still widely present in training data and documentation. Verification is one search away.

Vulkan path: `AV_HWDEVICE_TYPE_VULKAN` device context, `AVHWFramesContext` with `AV_PIX_FMT_VULKAN`. The load-bearing detail is that DeckLink's `IDeckLinkMemoryAllocator` supplies Vulkan-visible buffers so frames don't need an intermediate host copy (D1). If that proves impractical, report it — it changes the HD budget.

## Encoding parameters

Come from `docs/spec/01-encoding-parameters.md` and are **archival constraints, not defaults.** Several of them look wrong and are not: `-color_trc bt709` on SD, 720×486 for NTSC, bottom-field-first on 525-line. Don't fix them. Golden-file tests will catch it if you do, but read the spec first and save the round trip.

## Testing

`crates/loadgen` exercises this crate with synthetic frames and no hardware. Use it. Do not mock the capture stage to get a green run — see `docs/spec/07-testing-requirements.md` §4.
