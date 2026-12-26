**Title:** A raw's starting tone follows its own camera JPEG fit, so it is not the same per camera

**Related:** #5368, #1371, #3992. Below is the problem and an option we carry locally (the BASE1 approach).

### What happens
For a raw without a colour matrix, the starting look is fitted to the photo's own embedded JPEG:
[`fit_preview`](https://github.com/storytold/lightcraft/blob/bc991c9424d1fa1d750fc91c4bdd4829aa67a2c3/crates/engine/src/camera_preview/look_fit.rs#L10-L52).
The camera profile's pooled curve (one per camera, from the profile's `tone`,
[`CameraProfile::tone`](https://github.com/storytold/lightcraft/blob/bc991c9424d1fa1d750fc91c4bdd4829aa67a2c3/crates/engine/src/camera_profiles.rs#L61),
taken at [look_fit.rs#L29](https://github.com/storytold/lightcraft/blob/bc991c9424d1fa1d750fc91c4bdd4829aa67a2c3/crates/engine/src/camera_preview/look_fit.rs#L29))
is used only past the last tone the JPEG showed:
[`with_pooled_tone`](https://github.com/storytold/lightcraft/blob/bc991c9424d1fa1d750fc91c4bdd4829aa67a2c3/crates/engine/src/camera_preview/look_fit.rs#L57-L62)
calls [`extend_tone`](https://github.com/storytold/lightcraft/blob/bc991c9424d1fa1d750fc91c4bdd4829aa67a2c3/crates/engine/src/camera_preview/proxy.rs#L726-L771),
which keeps the photo's own knots where its JPEG taught them. The render then uses that curve as it is
([`base_tone`, finish.rs#L487-L488](https://github.com/storytold/lightcraft/blob/bc991c9424d1fa1d750fc91c4bdd4829aa67a2c3/crates/pipeline/src/finish.rs#L487-L488)).

So the shadow and mid-tone part of the starting curve is learned per photo. On our own raws (not shareable) we see the
same camera, with the same settings and no in-camera auto lighting, start at a clearly different brightness from frame
to frame: under strong coloured light (red LEDs, neon) and in low-key frames the fit comes out brighter in the mid tones
than in daylight frames of the same body, and its chroma curve takes chroma off the upper mid tones. Camera Raw's default
rendering (Adobe Standard, sliders at 0) is one curve for every frame of a camera. Presets made in Lightroom or Camera
Raw are tuned on that fixed start, so on a scene-dependent start no single exposure offset brings them back, and bright
saturated reds reach the display peak sooner, where #5368 takes their chroma.

### Reproduce
`crates/engine/src/camera_preview/scene_base_tests.rs`, plus `#[cfg(test)] mod scene_base_tests;` in
`crates/engine/src/camera_preview.rs` (`extend_tone` is `pub(super)`). Compiles and passes on main bc991c94 with the
bundled NIKON D750 profile (`assets/camera-profiles/NIKON_D750.json`, one of the three bundled profiles with a pooled
curve). Run with `cargo test --release -p lightcraft-engine scene_base -- --nocapture`.

```rust
use super::proxy::extend_tone;
use lightcraft_develop::DevelopSettings;
use lightcraft_pipeline::tone::CameraTone;
use lightcraft_pipeline::{RenderRequest, SourceInfo, render};
use lightcraft_raster::Rgb32f;

fn grey(curve: CameraTone, scene: f32) -> u8 {
    let info = SourceInfo { raw: true, camera_tone: Some(curve), ..Default::default() };
    let src = Rgb32f::from_fn(16, 16, |_, _| [scene; 3]);
    render(&src, &info, &DevelopSettings::default(), &RenderRequest::fit(16, 16)).image.data[8 * 16 + 8][1]
}

#[test]
fn scene_base_one_camera_two_starting_tones() {
    let pooled = crate::camera_profiles::get("NIKON D750").and_then(|p| p.tone).expect("bundled D750 pooled curve");
    let end = pooled.knots()[31][0];
    // what a JPEG shows: tones up to 1.5 EV under the pooled curve's end
    let taught = |lift: f32| {
        CameraTone::new(std::array::from_fn(|i| {
            let x = end * 2f32.powf(-1.5 - 11.0 * (31 - i) as f32 / 31.0);
            let fade = 1.0 - (x / (end * 2f32.powf(-1.5))).sqrt();
            [x, (pooled.apply(x) * (1.0 + lift * fade)).min(0.98)]
        }))
        .expect("monotone")
    };
    let (plain, lifted) = (extend_tone(&taught(0.0), &pooled), extend_tone(&taught(1.0), &pooled));
    let mut mid_gap = 0;
    for ev in [-6.0f32, -4.0, -2.0, -1.0, 0.0, 1.0] {
        let y = 0.18 * ev.exp2();
        let (a, b) = (grey(plain, y), grey(lifted, y));
        println!("{ev:+.0} EV from grey: plain {a}, lifted {b}");
        if (-4.0..=-1.0).contains(&ev) {
            mid_gap = mid_gap.max(b.abs_diff(a));
        }
    }
    let top = pooled.knots()[31][0];
    let (a, b) = (grey(plain, top), grey(lifted, top));
    println!("pooled curve's end: plain {a}, lifted {b}");
    assert!(mid_gap >= 10, "mid tones differ by {mid_gap}");
    assert!(a.abs_diff(b) <= 3, "the top is the pooled curve's");
}
```

"plain" is the pooled curve as a well-exposed JPEG would teach it; "lifted" has its mid tones raised, as a fit under
coloured light comes out. Both continue along the same pooled curve. Output on main (8-bit, flat grey):

```
-6 EV from grey: plain 8, lifted 14
-4 EV from grey: plain 28, lifted 38
-2 EV from grey: plain 87, lifted 101
-1 EV from grey: plain 133, lifted 140
+0 EV from grey: plain 177, lifted 177
+1 EV from grey: plain 218, lifted 218
pooled curve's end: plain 212, lifted 212
```

The top is the camera's; everything under it is the photo's own fit, and nothing downstream takes it out.

### Option we carry
A per-photo setting (`profile.standard_base`, off by default, omitted from the JSON when off, process V5 on, not Apple
ProRAW) that renders a raw with a camera curve on one fixed, scene-referred curve close to Camera Raw's default, with
no chroma curve, instead of the fitted one. Its exposure is the only per-camera part: it passes 0.25 EV under the fitted
curve's last knot, which `extend_tone` makes the pooled curve's end. In `base_tone` it is one extra match arm. On our
own raws it brought the starting brightness close to Camera Raw's on most coloured-light and daylight frames and made
imported presets land much nearer their Lightroom result.

### Open points
- Anchoring on the fitted curve's last knot is fragile when the extension's fade has not finished (the last knot then
  sits below the pooled end). The pooled curve itself, kept with the source, would be the clean anchor.
- Camera Raw's per-camera baseline differs from the camera JPEG's by different amounts per maker (larger on one Canon
  body than on one Fujifilm body in our raws), so a single offset is a compromise.
- Very dark high-ISO frames keep an additive floor against Camera Raw (black level or noise handling, not the curve),
  which no tone curve removes.
- Whether a fixed base should also drop the fitted chroma curve: on our raws dropping it kept more of a bright red's
  chroma, but on a Fujifilm frame the fitted curve's highlight desaturation was closer to Camera Raw.
