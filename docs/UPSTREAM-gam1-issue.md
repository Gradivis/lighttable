**Title:** Bright saturated colours past the display peak are desaturated towards luminance (LED reds lose about half their chroma)

**Related:** #3992. Below is the problem and a fix we carry locally (the GAM1 approach).

### What happens
Two steps bring a colour whose brightest channel passes the display peak back into range by moving it towards its luminance at constant luminance:

1. The desaturation above `peak` in `luminance_tone`: [crates/pipeline/src/finish.rs#L846-L860](https://github.com/storytold/lightcraft/blob/f52b87abfa9bd40a03f62b94d17cef1d865f0728/crates/pipeline/src/finish.rs#L846-L860); on the GPU, [crates/gpu/src/wgsl/finish.wgsl#L802-L806](https://github.com/storytold/lightcraft/blob/f52b87abfa9bd40a03f62b94d17cef1d865f0728/crates/gpu/src/wgsl/finish.wgsl#L802-L806).
2. The output gamut map, `gamut_map_to`, called at [crates/pipeline/src/finish.rs#L687](https://github.com/storytold/lightcraft/blob/f52b87abfa9bd40a03f62b94d17cef1d865f0728/crates/pipeline/src/finish.rs#L687) (soft proofing at [#L679](https://github.com/storytold/lightcraft/blob/f52b87abfa9bd40a03f62b94d17cef1d865f0728/crates/pipeline/src/finish.rs#L679)) and defined in craft-libs at [crates/develop/src/finish.rs#L134-L145](https://github.com/storytold/craft-libs/blob/b2d2a1e948c43d95aa769d4f0a06fe6b869edc39/crates/develop/src/finish.rs#L134-L145); on the GPU, `gamut_scale` / `gamut_apply` at [finish.wgsl#L595-L616](https://github.com/storytold/lightcraft/blob/f52b87abfa9bd40a03f62b94d17cef1d865f0728/crates/gpu/src/wgsl/finish.wgsl#L595-L616), applied at [#L881](https://github.com/storytold/lightcraft/blob/f52b87abfa9bd40a03f62b94d17cef1d865f0728/crates/gpu/src/wgsl/finish.wgsl#L881).

For a saturated red this lowers red and raises green and blue, so LED reds, neon and stage light render flat and salmon. Past the peak the colour gives up chroma to keep a luminance it cannot show.

### Reproduce
`crates/pipeline/tests/gam1_led_reds.rs` (compiles and passes on main f52b87abf; `DevelopSettings::default()` is `Process::LATEST`, which is V17). Run with `cargo test --release -p lightcraft-pipeline --test gam1_led_reds -- --nocapture`.

```rust
use lightcraft_develop::{DevelopSettings, Process};
use lightcraft_pipeline::{RenderRequest, SourceInfo, render};
use lightcraft_raster::Rgb32f;

#[test]
fn led_reds_past_the_display_peak() {
    assert_eq!(DevelopSettings::default().process.process(), Process::V17);
    let info = SourceInfo { raw: true, ..Default::default() };
    let fields = [
        ("LED red", [0.5f32, 0.08, 0.03]),
        ("deep LED red", [0.8, 0.03, 0.012]),
        ("magenta LED", [0.45, 0.04, 0.35]),
        ("pale sky", [0.9, 1.0, 1.3]),
        ("mid-tone", [0.12, 0.1, 0.08]),
    ];
    for (name, rgb) in fields {
        for gain in [1.0f32, 2.0, 4.0] {
            let src = Rgb32f::from_fn(32, 32, |_, _| rgb.map(|v| v * gain));
            let p = render(&src, &info, &DevelopSettings::default(), &RenderRequest::fit(32, 32)).image.data[16 * 32 + 16];
            println!("{name} x{gain}: {}, {}, {}", p[0], p[1], p[2]);
        }
    }
}
```

8-bit sRGB output, main f52b87abf versus main plus the GAM1 approach:

| Field (Rec. 2020 linear) | Gain | Main | GAM1 approach |
|---|---|---|---|
| LED red `[0.5, 0.08, 0.03]` | x1 | 233, 47, 35 | 233, 47, 35 |
| | x2 | 255, 123, 119 | 255, 53, 39 |
| | x4 | 255, 201, 200 | 255, 53, 39 |
| Deep LED red `[0.8, 0.03, 0.012]` | x1 | 255, 46, 75 | 255, 0, 59 |
| | x2 | 255, 146, 153 | 255, 0, 59 |
| | x4 | 255, 223, 224 | 255, 31, 68 |
| Magenta LED `[0.45, 0.04, 0.35]` | x2 | 255, 91, 203 | 255, 0, 196 |
| | x4 | 255, 183, 226 | 255, 0, 196 |
| Pale sky `[0.9, 1.0, 1.3]` | x1, x2, x4 | 222, 235, 255 / 244, 248, 255 / 250, 252, 255 | unchanged |
| Mid-tone `[0.12, 0.1, 0.08]` | x1, x2, x4 | 106, 91, 81 / 144, 124, 111 / 191, 165, 148 | unchanged |

The 1 EV threshold below is measured on the colour after the tone curve, not on the scene gain. The curve holds luminance under white, so the LED red at x4 lands only 0.85 EV past the peak and is not whitened (same result as x2); the deeper red at x4 lands 1.46 EV past and starts to whiten (green 31).

### The GAM1 approach
Only past the peak (nothing at or under it changes, so rendered sources stay passthrough):
- a **saturated** colour is scaled down to the peak: channel ratios, so hue and saturation, are kept and luminance gives way;
- a **pale** one keeps today's constant-luminance desaturation (a bright sky still whitens), blended by saturation `(max - min) / max` from 0.5 to 0.9;
- a colour more than **1 EV past the peak** returns to today's whitening, fully by 3 EV, so light sources still burn out to white;
- in the output map, negative channels are still brought in along the line to luminance (any hue-keeping move to the gamut edge lands on the same chromaticity), then the peak is fitted as above. Soft proofing uses the same map, so proofing sRGB on sRGB stays identical.

Gated to process V5 and later and not Apple ProRAW, so older processes keep their goldens; CPU and GPU agree in an equivalence test with LED reds. ACES-style per-channel gamut compression gave similar chroma but moved pink-red hues by several degrees, so we dropped it.

On our own LED-lit raws (not shareable) this narrows the gap to Camera Raw without closing it. Part of the green is already in the scene colour after the camera matrix, and in a camera look whose chroma curve was fitted to the camera's sRGB JPEG (#3992), before any clipping.
