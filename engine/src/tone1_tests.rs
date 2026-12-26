//! TONE1 (temporary, upstream #1371, drop when fixed upstream): Highlights and Whites at ±100 move a low-key raw's
//! brightest tones (on the bundled 5D Mark III tone curve, which renders them about 145 at -0.6 EV), a bright frame's
//! Highlights keep the strength they had, and the Punchy Mono preset's tone leaves the same order of change.
//! Synthetic flat fields, so the numbers are exact and need no photo.

use lightcraft_engine::develop::DevelopSettings;
use lightcraft_engine::pipeline::finish::base_tone;
use lightcraft_engine::pipeline::tone::{CameraTone, GREY};
use lightcraft_engine::pipeline::{RenderRequest, SourceInfo, render};
use lightcraft_raster::Rgb32f;
use serde_json::{Value, json};

const W: usize = 600;
const H: usize = 300;

fn canon_5d_mark_iii() -> SourceInfo {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../LightTableKit/Sources/LightTableKit/CameraProfiles/Canon_EOS_5D_Mark_III.json"
    );
    let profile: Value =
        serde_json::from_slice(&std::fs::read(path).expect("bundled profile")).expect("json");
    let knots: [[f32; 2]; 32] =
        serde_json::from_value(profile["tone"]["knots"].clone()).expect("32 knots");
    SourceInfo {
        raw: true,
        camera_tone: CameraTone::new(knots),
        ..SourceInfo::default()
    }
}

fn settings(extra: &Value) -> DevelopSettings {
    let mut s = json!({"process": 17});
    for (k, v) in extra.as_object().unwrap() {
        s[k] = v.clone();
    }
    serde_json::from_value(s).expect("settings")
}

fn punchy_mono(light: Value) -> Value {
    let mut light_all = json!({"contrast": 35.0, "blacks": -10.0, "highlights": -20.0});
    for (k, v) in light.as_object().unwrap() {
        light_all[k] = v.clone();
    }
    json!({
        "light": light_all,
        "curve": {"darks": 15.0, "lights": -5.0, "highlights": -20.0, "master": [
            {"x": 0.0, "y": 0.0}, {"x": 0.25, "y": 0.2}, {"x": 0.5, "y": 0.5},
            {"x": 0.75, "y": 0.8}, {"x": 1.0, "y": 1.0}]},
        "effects": {"clarity": 10.0},
        "profile": {"id": "lc.mono", "amount": 100.0}
    })
}

/// Left half `lit`, right half `ground` (scene linear); the mean 8-bit luma of each half's inner block.
fn halves(info: &SourceInfo, lit: f32, ground: f32, s: &DevelopSettings) -> (f32, f32) {
    let src = Rgb32f {
        width: W,
        height: H,
        data: (0..W * H)
            .map(|i| if i % W < W / 2 { [lit; 3] } else { [ground; 3] })
            .collect(),
    };
    let image = render(&src, info, s, &RenderRequest::fit(W, H)).image;
    let mean = |x0: usize, x1: usize| {
        let (mut sum, mut n) = (0.0f64, 0.0f64);
        for y in 40..H - 40 {
            for x in x0..x1 {
                let p = image.data[y * W + x];
                sum += 0.2126 * p[0] as f64 + 0.7152 * p[1] as f64 + 0.0722 * p[2] as f64;
                n += 1.0;
            }
        }
        (sum / n) as f32
    };
    (mean(40, W / 2 - 40), mean(W / 2 + 40, W - 40))
}

fn smooth(e0: f32, e1: f32, x: f32) -> f32 {
    let t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

#[test]
fn tone1_highlights_and_whites_move_a_low_key_raws_brightest_tones() {
    let info = canon_5d_mark_iii();
    let lit = GREY * (-0.6f32).exp2();
    let at = |light: Value| halves(&info, lit, 0.01, &settings(&json!({"light": light})));
    let (b0, g0) = at(json!({}));
    assert!(
        (130.0..165.0).contains(&b0),
        "the low-key highlight renders at {b0}"
    );
    let (hl_down, g_down) = at(json!({"highlights": -100.0}));
    let (hl_up, _) = at(json!({"highlights": 100.0}));
    let (w_down, _) = at(json!({"whites": -100.0}));
    let (w_up, _) = at(json!({"whites": 100.0}));
    assert!(hl_down < b0 - 25.0, "Highlights -100: {hl_down} vs {b0}");
    assert!(hl_up > b0 + 20.0, "Highlights +100: {hl_up} vs {b0}");
    assert!(w_down < b0 - 25.0, "Whites -100: {w_down} vs {b0}");
    assert!(w_up > b0 + 25.0, "Whites +100: {w_up} vs {b0}");
    assert!(
        (g_down - g0).abs() < 2.0,
        "the dark ground under Highlights -100: {g_down} vs {g0}"
    );
}

/// A daylight frame's highlights (+2.5 EV) come down under Highlights -100 as they did before TONE1: the engine's own
/// scene weight there is already about 1, and the flat field's base is its own level, so the old result is exact.
#[test]
fn tone1_keeps_a_bright_frames_highlights_strength() {
    let info = canon_5d_mark_iii();
    let ev = 2.5f32;
    let s = settings(&json!({"light": {"highlights": -100.0}}));
    let (got, _) = halves(&info, GREY * ev.exp2(), 0.01, &s);
    let tone = base_tone(&s, &info, 1.0);
    let before = tone.apply(GREY * (ev - 1.7 * smooth(-1.0, 2.8, ev)).exp2());
    let before = 255.0 * (1.055 * before.min(1.0).powf(1.0 / 2.4) - 0.055);
    assert!(
        (got - before).abs() < 3.0,
        "Highlights -100 at +2.5 EV: {got}, before TONE1 {before}"
    );
}

#[test]
fn tone1_a_preset_keeps_the_same_order_of_change() {
    let info = canon_5d_mark_iii();
    let lit = GREY * (-0.6f32).exp2();
    let delta = |plain: bool, light: Value, reference: Value| {
        let s = |l: Value| {
            if plain {
                settings(&json!({"light": l}))
            } else {
                settings(&punchy_mono(l))
            }
        };
        halves(&info, lit, 0.01, &s(light)).0 - halves(&info, lit, 0.01, &s(reference)).0
    };
    for (edit, reference) in [
        (json!({"highlights": -100.0}), json!({"highlights": 0.0})),
        (json!({"whites": 100.0}), json!({"whites": 0.0})),
        (json!({"whites": -100.0}), json!({"whites": 0.0})),
    ] {
        let (plain, preset) = (
            delta(true, edit.clone(), reference.clone()),
            delta(false, edit.clone(), reference),
        );
        let ratio = preset / plain;
        assert!(
            (0.4..2.5).contains(&ratio),
            "{edit}: {preset} with Punchy Mono, {plain} without"
        );
    }
}
