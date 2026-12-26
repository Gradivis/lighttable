//! BASE1 (temporary, see upstream #3992/#1371 area; drop when fixed upstream): `profile.standard_base` puts a raw on the
//! fixed Adobe-like base. Synthetic flat fields on the bundled 5D Mark III curve, and the same curve with its toe lifted
//! as a neon frame's camera JPEG teaches it: off, the two render differently in the shadows; on, identically (only the
//! curve's top, set by the pooled profile, decides the base). Off is exactly as before. No photo is needed.

use lightcraft_engine::develop::DevelopSettings;
use lightcraft_engine::pipeline::tone::CameraTone;
use lightcraft_engine::pipeline::{RenderRequest, SourceInfo, render};
use lightcraft_raster::Rgb32f;
use serde_json::{Value, json};

fn knots() -> [[f32; 2]; 32] {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../LightTableKit/Sources/LightTableKit/CameraProfiles/Canon_EOS_5D_Mark_III.json"
    );
    let profile: Value =
        serde_json::from_slice(&std::fs::read(path).expect("bundled profile")).expect("json");
    serde_json::from_value(profile["tone"]["knots"].clone()).expect("32 knots")
}

fn source(lift: f32) -> SourceInfo {
    // the toe lifted by `lift` (display, scaled away to nothing at the top knot), the top kept
    let k = knots();
    let top = k[31][0];
    let lifted = k.map(|[x, y]| [x, (y + lift * (1.0 - x / top)).min(k[31][1])]);
    SourceInfo {
        raw: true,
        camera_tone: CameraTone::new(lifted),
        ..SourceInfo::default()
    }
}

fn grey(level: f32, info: &SourceInfo, standard: bool) -> u8 {
    let s: DevelopSettings =
        serde_json::from_value(json!({"process": 17, "profile": {"standard_base": standard}}))
            .expect("settings");
    let src = Rgb32f {
        width: 32,
        height: 32,
        data: vec![[level; 3]; 32 * 32],
    };
    render(&src, info, &s, &RenderRequest::fit(32, 32))
        .image
        .data[16 * 32 + 16][1]
}

#[test]
fn base1_the_standard_base_ignores_a_lifted_toe() {
    let (plain, lifted) = (source(0.0), source(0.03));
    let shadow = 0.01;
    let (off_plain, off_lifted) = (grey(shadow, &plain, false), grey(shadow, &lifted, false));
    let (on_plain, on_lifted) = (grey(shadow, &plain, true), grey(shadow, &lifted, true));
    eprintln!("shadow: off {off_plain}/{off_lifted}, on {on_plain}/{on_lifted}");
    assert!(
        off_lifted >= off_plain + 10,
        "the lifted toe shows when off"
    );
    assert_eq!(on_plain, on_lifted, "one base whatever the toe");
    assert!(on_lifted + 10 <= off_lifted, "the base has no lifted toe");
    // BASE2 moved the anchor from -0.25 to 0.0 EV of the pooled curve's top: this shadow is
    // 25, where BASE1's anchor gave 21, the camera curve's own level.
    assert!(
        on_plain.abs_diff(25) <= 1,
        "the base's own shadow level: {on_plain}"
    );
}

#[test]
fn base1_off_is_the_camera_curve_and_on_keeps_the_top() {
    let info = source(0.0);
    let absent: DevelopSettings = serde_json::from_value(json!({"process": 17})).expect("settings");
    assert!(!absent.profile.standard_base);
    assert!(
        !serde_json::to_string(&absent)
            .unwrap()
            .contains("standard_base"),
        "omitted when off"
    );
    let high = knots()[31][0] * 1.4;
    let (off, on) = (grey(high, &info, false), grey(high, &info, true));
    eprintln!("top: off {off}, on {on}");
    assert!(
        off.abs_diff(on) <= 12,
        "near the camera's top: off {off} on {on}"
    );
}
