//! Masks step 1: what each kind of mask looks like on the pinned engine, as small stored
//! pictures. The masks go in as a sidecar's do (`lt.replaceSettings`) and the picture is developed by the engine's own
//! pipeline on the CPU, so it is the same on every Mac. Each picture is first compared with the unmasked one, inside and
//! outside the mask, so a mask the engine quietly ignored can't pass.
//!
//! After a pin that means to change masks: `LT_MASK_GOLDENS=write rustup run stable cargo test --release
//! --manifest-path engine/Cargo.toml mask_tests`, then look at the pictures before committing them.

use crate::LtSession;
use crate::tests::{photo, session};
use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::media::SourceRef;
use lightcraft_raster::Rgba8;
use serde_json::{Value, json};
use std::path::PathBuf;

const EDGE: usize = 96;

/// The stored pictures are drawn with Vivid lights; unset is Smooth from process V1007, so the look is named.
fn develop(h: &LtSession, id: u64, masks: Value) -> Rgba8 {
    develop_as(h, id, masks, "vivid_lights")
}

fn develop_as(h: &LtSession, id: u64, masks: Value, highlights: &str) -> Rgba8 {
    let mut settings = h.execute("develop.get", &json!({"id": id}))["result"].clone();
    settings["masks"] = masks;
    settings["profile"]["highlights"] = json!(highlights);
    let r = h.execute(
        "lt.replaceSettings",
        &json!({"id": id, "settings": settings}),
    );
    assert_eq!(r["ok"], true, "{r}");
    // Once through the session, so its source is loaded; then on the CPU, whatever GPU there is.
    h.render(id, EDGE as u32, EDGE as u32, 0, 1)
        .expect("render");
    let job = h
        .lock()
        .loupe_job(PhotoId(id), EDGE, EDGE, true)
        .expect("job");
    let SourceRef::Loaded(source) = &job.source else {
        panic!("the source is not loaded")
    };
    lightcraft_engine::pipeline::render(&source.image, &job.info, &job.settings, &job.request).image
}

/// Every mask here lightens by 1.5 EV, which shows on every tone of the photo (`everywhere` below).
fn mask(components: Value) -> Value {
    json!([{"id": 1, "name": "Mask 1", "on_photo": true, "components": components, "adjust": {"exposure": 1.5}}])
}

fn radial(op: &str, x: f64) -> Value {
    json!({"op": op, "shape": {"kind": "radial", "center": {"x": x, "y": 0.25}, "rx": 0.25, "ry": 0.15,
        "angle": 0, "feather": 20, "invert": false}})
}

type Points = &'static [(usize, usize)];

/// Name, components, pixels inside the mask, pixels outside it. The demo photo is a dusk sky (blue at the top left, warm
/// lower down) over dark trees (about y 40) and pale water.
fn cases() -> Vec<(&'static str, Value, Points, Points)> {
    let two = |op: &str| json!([radial("add", 0.35), radial(op, 0.65)]);
    vec![
        (
            "linear",
            json!([{"shape": {"kind": "linear", "start": {"x": 0.5, "y": 0.1}, "end": {"x": 0.5, "y": 0.5}}}]),
            &[(10, 3), (85, 3)],
            &[(10, 37), (48, 57)],
        ),
        (
            "radial",
            json!([radial("add", 0.35)]),
            &[(34, 16), (22, 16)],
            &[(74, 16), (34, 42)],
        ),
        (
            "brush-erase",
            json!([{"shape": {"kind": "brush", "strokes": [
                {"points": [[0.1, 0.65], [0.9, 0.65]], "size": 0.08, "feather": 30, "flow": 100, "density": 100},
                {"points": [[0.5, 0.5], [0.5, 0.8]], "size": 0.08, "feather": 30, "flow": 100, "density": 100, "erase": true}
            ]}}]),
            &[(20, 42), (76, 42)],
            &[(48, 42), (48, 16), (20, 60)],
        ),
        (
            "luminance",
            json!([{"shape": {"kind": "luminanceRange", "lo": 0.6, "hi": 1.0, "lo_feather": 0.05, "hi_feather": 0.05}}]),
            &[(48, 27), (85, 32)],
            &[(10, 42), (10, 37)],
        ),
        (
            "colour",
            json!([{"shape": {"kind": "colorRange", "samples": [[0.579, 0.011, -0.067]], "refine": 80}}]),
            &[(10, 7)],
            &[(48, 27), (10, 42), (48, 57)],
        ),
        (
            "add",
            two("add"),
            &[(22, 16), (48, 16), (74, 16)],
            &[(48, 57)],
        ),
        (
            "subtract",
            two("subtract"),
            &[(22, 16)],
            &[(48, 16), (74, 16), (48, 57)],
        ),
        (
            "intersect",
            two("intersect"),
            &[(48, 16)],
            &[(22, 16), (74, 16), (48, 57)],
        ),
    ]
}

/// The largest channel difference between two pictures at a pixel.
fn moved(a: &Rgba8, b: &Rgba8, (x, y): (usize, usize)) -> u8 {
    let i = y * a.width + x;
    (0..3)
        .map(|c| a.data[i][c].abs_diff(b.data[i][c]))
        .max()
        .unwrap_or(0)
}

fn golden(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(format!("src/mask_goldens/{name}.png"))
}

#[test]
fn every_kind_of_mask_changes_what_it_selects_and_looks_as_stored() {
    let h = session();
    let id = photo(&h);
    let whole = mask(
        json!([{"shape": {"kind": "luminanceRange", "lo": 0.0, "hi": 1.0, "lo_feather": 0.1, "hi_feather": 0.1}}]),
    );
    let plain = develop(&h, id, json!([]));
    assert_eq!((plain.width, plain.height), (96, 64));
    let everywhere = develop(&h, id, whole.clone());
    // Smooth, what a new raw gets: a mask still stays where it was put (no stored pictures for it).
    let smooth = develop_as(&h, id, json!([]), "smooth");
    let smooth_everywhere = develop_as(&h, id, whole, "smooth");
    let write_goldens = std::env::var("LT_MASK_GOLDENS").is_ok_and(|v| v == "write");
    for (name, components, inside, outside) in cases() {
        let masked = develop(&h, id, mask(components.clone()));
        let smooth_masked = develop_as(&h, id, mask(components), "smooth");
        for (masked, plain, everywhere) in [
            (&masked, &plain, &everywhere),
            (&smooth_masked, &smooth, &smooth_everywhere),
        ] {
            for &at in inside {
                let d = moved(masked, plain, at);
                assert!(d >= 8, "{name}: {at:?} is in the mask but moved only {d}");
            }
            for &at in outside {
                assert!(
                    moved(everywhere, plain, at) >= 8,
                    "{name}: {at:?} would not show a mask"
                );
                let d = moved(masked, plain, at);
                assert!(d <= 1, "{name}: {at:?} is outside the mask but moved {d}");
            }
        }
        if write_goldens {
            write(&golden(name), &masked);
        }
        let stored = read(&golden(name), &masked);
        let worst = (0..masked.data.len())
            .map(|i| {
                (
                    moved(&masked, &stored, (i % masked.width, i / masked.width)),
                    i,
                )
            })
            .max()
            .expect("pixels");
        assert!(
            worst.0 <= 2,
            "{name}: differs from the stored picture by {} at ({}, {})",
            worst.0,
            worst.1 % masked.width,
            worst.1 / masked.width
        );
    }
}

fn write(path: &std::path::Path, p: &Rgba8) {
    let file = std::fs::File::create(path).expect("create");
    let mut e = png::Encoder::new(file, p.width as u32, p.height as u32);
    e.set_color(png::ColorType::Rgb);
    let rgb: Vec<u8> = p.data.iter().flat_map(|c| [c[0], c[1], c[2]]).collect();
    e.write_header()
        .expect("header")
        .write_image_data(&rgb)
        .expect("data");
}

fn read(path: &std::path::Path, like: &Rgba8) -> Rgba8 {
    let file = std::fs::File::open(path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    let mut r = png::Decoder::new(std::io::BufReader::new(file))
        .read_info()
        .expect("png");
    let mut rgb = vec![0; r.output_buffer_size().expect("size")];
    let info = r.next_frame(&mut rgb).expect("frame");
    assert_eq!(
        (info.width as usize, info.height as usize),
        (like.width, like.height),
        "{}",
        path.display()
    );
    Rgba8 {
        width: like.width,
        height: like.height,
        data: rgb
            .as_chunks::<3>()
            .0
            .iter()
            .map(|c| [c[0], c[1], c[2], 255])
            .collect(),
    }
}
