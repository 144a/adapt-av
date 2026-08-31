# decklink-shim

Thin C++ layer over the Blackmagic DeckLink SDK, exposing a C ABI for the Rust engine. Keep it thin — logic belongs in `crates/capture-core`, not here.

## The rule that matters most

**Never mock this away to get a green test run.**

This is the single most dangerous failure mode in the repo: an agent or developer who can't get the SDK linking stubs it out, gets green tests, and reports success. The gap stays invisible until hardware day, and by then everything downstream was built on a fiction.

- A mock may exist for testing. It must be named unmistakably (`MockDeckLink`, in a `mock` module, behind `#[cfg(test)]` or an explicit `mock-hardware` feature).
- **Hardware builds assert the real SDK is linked at compile time.** A release build that silently used a mock must be impossible, not merely unlikely.
- If the SDK won't link, **say so and stop.** That's a real blocker worth reporting, not a problem to route around.

## What this shim must surface

The engine needs more than frames. The DeckLink demuxer in FFmpeg was rejected precisely because it doesn't expose enough (see `docs/design/01-system-design.md` §7):

- Signal present / absent, and detected format
- Genlock / reference lock status
- Per-frame timecode: VITC, LTC, RP188
- Embedded audio channel count
- **Authoritative dropped-frame reporting** — the card knows, and invariant D6.1 depends on it being surfaced honestly
- Frame arrival timestamps

Anything the SDK cannot report must be surfaced as **unknown**, never as a plausible default. `null` means unknown; `0` means measured as zero. Conflating them produces a UI that confidently displays wrong information.

## Memory allocator

`IDeckLinkMemoryAllocator` is the load-bearing detail of D1: it lets the card DMA frames into Vulkan-visible memory, avoiding an intermediate host copy. At 8 × HD that's ~1.33 GB/s of copying avoided.

This is an open Phase 1 risk (`docs/spec/10-phase-1.md` §3). **If it proves impractical, report it before building on top** — it changes the HD budget and possibly the encoder strategy.

## COM lifetime

The SDK is COM-style on Windows. Reference counting errors here produce crashes and leaks that surface hours into a capture, which is the worst possible time. Wrap every interface pointer in RAII; never hand a raw `IDeckLink*` across the FFI boundary.

## Testing

Hardware-dependent tests are marked `#[ignore]` on the Rust side and documented with a manual run procedure. No line-coverage target applies to this crate — the number would be meaningless. What's required is the compile-time SDK assertion and a documented hardware test procedure (`docs/spec/07-testing-requirements.md` §1, §4).
