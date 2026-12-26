//! GAM1 (temporary, see upstream #3992 area; drop when fixed upstream): on the bundled 5D Mark III tone curve, an LED
//! red pushed past the display peak keeps its chroma (its green stays low, its luminance gives way), where process V4,
//! which keeps the old map, lifts green towards the colour's luminance; a pale sky past the peak renders as it does on
//! V4's map (still whitens); an unsaturated mid-tone is untouched. Synthetic flat fields, so no photo is needed.

use lightcraft_engine::develop::DevelopSettings;
use lightcraft_engine::pipeline::tone::CameraTone;
use lightcraft_engine::pipeline::{RenderRequest, SourceInfo, render};
use lightcraft_raster::Rgb32f;
use serde_json::{Value, json};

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

/// The 8-bit sRGB colour of a flat `rgb` field (Rec. 2020 scene linear) at `process`.
fn field(rgb: [f32; 3], process: u32) -> [u8; 3] {
    let s: DevelopSettings = serde_json::from_value(json!({"process": process})).expect("settings");
    let src = Rgb32f {
        width: 64,
        height: 64,
        data: vec![rgb; 64 * 64],
    };
    let p = render(&src, &canon_5d_mark_iii(), &s, &RenderRequest::fit(64, 64))
        .image
        .data[32 * 64 + 32];
    [p[0], p[1], p[2]]
}

#[test]
fn gam1_an_led_red_past_the_peak_keeps_its_chroma() {
    let red = [0.5, 0.08, 0.03];
    let (new, old) = (field(red, 17), field(red, 4));
    eprintln!("LED red: process 17 {new:?}, V4 {old:?}");
    assert!(new[0] >= 250, "{new:?}");
    assert!(
        f32::from(new[1]) < 0.7 * f32::from(old[1]),
        "green {new:?} vs V4 {old:?}"
    );
}

#[test]
fn gam1_a_pale_sky_still_whitens_and_a_mid_tone_is_untouched() {
    let sky = [0.9, 1.0, 1.3];
    let p = field(sky, 17);
    eprintln!("pale sky: process 17 {p:?}");
    assert!(p.iter().all(|&c| c >= 235), "{p:?}");
    let mid = [0.12, 0.1, 0.08];
    let p = field(mid, 17);
    eprintln!("mid-tone: process 17 {p:?}");
    assert!(p[0] > p[1] && p[1] > p[2] && p[0] < 230, "{p:?}");
}
