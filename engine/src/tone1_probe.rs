//! TONE1 (temporary, upstream #1371, drop when fixed upstream): what Highlights and Whites at ±100 do to a real raw.
//! Not a check, a measurement: ignored, run on its own with --release, on a copy of the raw (never the original):
//!
//! `LT_TONE1_SOURCE=/abs/copy/IMG.CR2 rustup run stable cargo test --release --manifest-path engine/Cargo.toml
//! tone1_probe -- --ignored --nocapture`
//!
//! Prints, for each edit, the whole frame's 8-bit luma p50 and p99.9 and the bright region's p50 (the region: the
//! pixels at or above the unedited render's p99), with and without the Punchy Mono preset's tone and mono profile.

use crate::tests::session;
use serde_json::{Value, json};

fn luma(px: &[u8]) -> Vec<f32> {
    px.as_chunks::<4>()
        .0
        .iter()
        .map(|p| 0.2126 * p[0] as f32 + 0.7152 * p[1] as f32 + 0.0722 * p[2] as f32)
        .collect()
}

fn percentile(values: &mut [f32], q: f32) -> f32 {
    values.sort_by(f32::total_cmp);
    values[((values.len() - 1) as f32 * q).round() as usize]
}

fn punchy_mono() -> Value {
    json!({
        "light": {"contrast": 35.0, "blacks": -10.0, "highlights": -20.0},
        "curve": {"darks": 15.0, "lights": -5.0, "highlights": -20.0, "master": [
            {"x": 0.0, "y": 0.0}, {"x": 0.25, "y": 0.2}, {"x": 0.5, "y": 0.5},
            {"x": 0.75, "y": 0.8}, {"x": 1.0, "y": 1.0}]},
        "effects": {"clarity": 10.0},
        "profile": {"id": "lc.mono", "amount": 100.0}
    })
}

#[test]
#[ignore = "a measurement: renders a real raw file, run on its own with --release"]
fn tone1_probe() {
    let Ok(source) = std::env::var("LT_TONE1_SOURCE") else {
        return;
    };
    if std::env::var_os("LT_TONE1_GPU").is_some() {
        lightcraft_engine::gpu::warm_up();
        let started = std::time::Instant::now();
        while !lightcraft_engine::gpu::ready() && started.elapsed().as_secs() < 60 {
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        assert!(lightcraft_engine::gpu::ready(), "no GPU device");
    }
    let h = session();
    let report = h.execute("library.import", &json!({"paths": [source], "mode": "add"}));
    assert_eq!(report["ok"], true, "{report}");
    let id = report["result"]["imported"][0].as_u64().expect("imported");
    let picked = h.execute("library.select", &json!({"ids": [id], "active": id}));
    assert_eq!(picked["ok"], true, "{picked}");
    let mut request = 0;
    for (name, base) in [("plain", json!({})), ("punchy", punchy_mono())] {
        let mut region: Option<Vec<usize>> = None;
        for (label, light) in [
            ("ref", json!({})),
            ("HL-100", json!({"highlights": -100.0})),
            ("HL+100", json!({"highlights": 100.0})),
            ("W-100", json!({"whites": -100.0})),
            ("W+100", json!({"whites": 100.0})),
        ] {
            let mut settings = base.clone();
            for k in ["highlights", "whites"] {
                if settings["light"][k].is_null() {
                    settings["light"][k] = json!(0.0);
                }
            }
            for (k, v) in light.as_object().unwrap() {
                settings["light"][k] = v.clone();
            }
            let merged = h.execute("develop.merge", &json!({"settings": settings}));
            assert_eq!(merged["ok"], true, "{merged}");
            request += 1;
            let r = h.render(id, 2400, 1600, 0, request).expect("render");
            let y = luma(&r.pixels);
            let cut = percentile(&mut y.clone(), 0.99);
            let bright =
                region.get_or_insert_with(|| (0..y.len()).filter(|&i| y[i] >= cut).collect());
            let mut inside: Vec<f32> = bright.iter().map(|&i| y[i]).collect();
            println!(
                "TONE1 {name} {label}: p50 {:.0}, p99.9 {:.0}, bright p50 {:.0}",
                percentile(&mut y.clone(), 0.5),
                percentile(&mut y.clone(), 0.999),
                percentile(&mut inside, 0.5)
            );
        }
    }
}
