# Highlights clip one channel at a time: the fit under the display peak stops the brightest channel at the peak

**Area:** `crates/pipeline/src/finish.rs` (and its twin `crates/gpu/src/wgsl/finish.wgsl`), process V5, raw sources.
Related: #5368 (bright saturated colours lose chroma past the peak), #3992, #1371.

## What happens

On a raw, a colour whose brightest channel passes the SDR peak is brought back under it twice, and both times the
brightest channel lands exactly on the peak while the other two stay where they were relative to the luminance:

1. the tone map's desaturation above the peak, `luminance_tone`:
   https://github.com/storytold/lightcraft/blob/45c417cf38a8e9941f30094745b86f6427b79f82/crates/pipeline/src/finish.rs#L854-L858
   (GPU: https://github.com/storytold/lightcraft/blob/45c417cf38a8e9941f30094745b86f6427b79f82/crates/gpu/src/wgsl/finish.wgsl#L803)
2. the output gamut map:
   https://github.com/storytold/lightcraft/blob/45c417cf38a8e9941f30094745b86f6427b79f82/crates/pipeline/src/finish.rs#L687
   (`gamut_map_to`, craft-libs https://github.com/storytold/craft-libs/blob/501dca9a0495d11e5c3f50e7ad7f1ec6574abd47/crates/develop/src/finish.rs#L134;
   GPU https://github.com/storytold/lightcraft/blob/45c417cf38a8e9941f30094745b86f6427b79f82/crates/gpu/src/wgsl/finish.wgsl#L881)

Both are hard stops at `peak`. So every pixel of a bright pale-blue sky that would go over has its blue at exactly
1.0 and its red and green under it: a flat, one-channel-clipped band, where Camera Raw and Lightroom roll the sky off
smoothly with no channel at 1.0. Saturated light (an LED wall) gets the same with its red channel.

The opposite end has a gap too: the camera tone curve only approaches the peak (its roll-off halves the remaining gap
every stop), so a light source's sensor-clipped core renders as a light grey a few levels under white, never on all
three channels together, where Camera Raw burns it out to white.

## Reproduce (synthetic pixels, current main)

Paste into the `tests` module of `crates/pipeline/src/finish.rs` and run
`cargo test -p lightcraft-pipeline one_channel_is_stopped_at_the_peak`:

```rust
#[test]
fn one_channel_is_stopped_at_the_peak() {
    let luma = [0.2126, 0.7152, 0.0722];
    let tone = ToneMap::new(0.0, 0.0, 0.0);
    // a bright pale-blue sky, 2.6 EV over grey, and an LED red
    for c in [[0.18 * 6.0 * 0.92, 0.18 * 6.0, 0.18 * 6.0 * 1.35], [0.18 * 3.0 * 3.2, 0.18 * 3.0 * 0.15, 0.18 * 3.0 * 0.1]] {
        let d = luminance_tone(&tone, c, 1.0);
        let (r, _) = gamut_map_to(d, luma, 1.0);
        let at_peak = r.iter().filter(|&&v| v >= 0.995).count();
        let lo = r.iter().cloned().fold(f32::INFINITY, f32::min);
        // fails today: one channel sits at the peak while another is well under it
        assert!(!(at_peak >= 1 && lo < 0.95), "one channel stopped at the peak: {r:?}");
    }
    // a light source 4 EV over grey: Camera Raw renders it white on all three channels
    let lamp = luminance_tone(&tone, [0.18 * 16.0; 3], 1.0);
    assert!(lamp.iter().all(|&v| v >= 0.995), "light source short of white: {lamp:?}");
}
```

## What we did locally (temporary patch, offered for discussion)

A shoulder in place of the hard stop, applied once in the output space, raws only, process V5:

- The tone map leaves raws 3 EV of headroom over the peak instead of fitting there, so the output map sees how far
  past the peak a colour is.
- In the output map, a pale colour keeps its luminance and its excursion above it rolls off within the room left
  under the peak (knee at half the room, limit three quarters of it); a saturated colour keeps its channel ratios
  and its brightest channel rolls off towards the peak (knee 0.8, limit 1). Slope 1 at each knee, so nothing under
  a knee changes and the curves are smooth.
- A colour whose scene luminance is 3.5 to 4 EV over grey goes to white at the peak (the core of a light source).

Measured on our own reference set against Camera Raw renders: one-channel clipping on a daylight sky frame from about
24 % of the frame to under 1 %, light-source cores clipping on all three channels at about Camera Raw's rate, mean
ΔE00 against Camera Raw unchanged or lower. We can share the patch (CPU and WGSL, with tests) if this direction is
of interest, or adapt it to whatever shape you prefer.
