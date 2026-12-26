//! LOUPE1: the loupe's picture of a raw agrees with its export where highlights are clipped.
//!
//! The halo probe at the bottom is a measurement on a real file, not a check: ignored, run on its own with --release:
//! `LT_HALO_PROBE_SOURCE=/abs/5DM04152.CR2 rustup run stable cargo test --release --manifest-path engine/Cargo.toml
//! halo_probe -- --ignored --nocapture`.

use crate::tests::{scratch, session};
use lightcraft_engine::SourceLevel;
use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::pipeline::{OutputDepth, OutputSpace};
use serde_json::json;

const BLACK: u16 = 256;
const WHITE: u16 = 16000;

/// A 4800 x 3200 Bayer DNG (large enough that the engine's preview source bins it 2x2): grey, with a square of
/// saturated red whose red rises smoothly to past the clip point across it, as at a neon light's edge.
pub(crate) fn clipped_red_dng(name: &str) -> std::path::PathBuf {
    use lightcraft_raw::*;
    let (w, h) = (4800usize, 3200usize);
    let level = |v: f32| BLACK + ((WHITE - BLACK) as f32 * v.min(1.0)) as u16;
    let mut data = vec![0u16; w * h];
    for y in 0..h {
        for x in 0..w {
            let patch = (1600..3200).contains(&x) && (800..2400).contains(&y);
            let (red, green) = (y % 2 == 0 && x % 2 == 0, (x + y) % 2 == 1);
            data[y * w + x] = level(match (patch, red, green) {
                (false, ..) => 0.18,
                (true, true, _) => 0.15 + 1.0 * (x - 1600) as f32 / 1600.0,
                (true, _, true) => 0.05,
                (true, ..) => 0.02,
            });
        }
    }
    let raw = RawImage {
        format: RawFormat::Dng,
        width: w,
        height: h,
        cpp: 1,
        data: RawData::U16(data),
        cfa: Some(Cfa::bayer("RGGB").expect("cfa")),
        bits: 14,
        black: BlackLevel::uniform(BLACK as f32),
        white: vec![WHITE as f32],
        active_area: Rect::new(0, 0, w, h),
        crop: Rect::new(0, 0, w, h),
        orientation: Orientation::Normal,
        color: ColorData {
            illuminant: [17, 21],
            color_matrix: [
                Some(Mat3([
                    [0.9, 0.2, -0.15],
                    [-0.3, 1.25, 0.08],
                    [0.02, -0.12, 0.85],
                ])),
                Some(Mat3([
                    [0.7, 0.3, -0.1],
                    [-0.35, 1.3, 0.1],
                    [0.05, -0.2, 1.0],
                ])),
            ],
            as_shot_neutral: Some([0.5, 1.0, 0.7]),
            ..Default::default()
        },
        wb_multipliers: None,
        linearized: false,
        pixel_aspect: 1.0,
        opcodes: OpcodeLists::default(),
        metadata: Default::default(),
        lens_metadata: Default::default(),
    };
    let bytes = write_dng(
        &raw,
        &DngWriteOptions {
            compression: DngCompression::Uncompressed,
            ..Default::default()
        },
    )
    .expect("dng");
    let dir = scratch().join("loupe1");
    std::fs::create_dir_all(&dir).expect("folder");
    let path = dir.join(name);
    std::fs::write(&path, bytes).expect("write");
    path
}

fn linear(c: u8) -> f64 {
    let c = c as f64 / 255.0;
    if c <= 0.04045 {
        c / 12.92
    } else {
        ((c + 0.055) / 1.055).powf(2.4)
    }
}

/// CIE L* and C* (D65) of the mean linear colour of the pixels in `[x0, x1) x [y0, y1)` (fractions of the picture).
fn lch(px: &[[u8; 4]], w: usize, h: usize, (x0, y0, x1, y1): (f64, f64, f64, f64)) -> (f64, f64) {
    let (xa, xb) = ((x0 * w as f64) as usize, (x1 * w as f64) as usize);
    let (ya, yb) = ((y0 * h as f64) as usize, (y1 * h as f64) as usize);
    let mut sum = [0.0f64; 3];
    for y in ya..yb {
        for p in &px[y * w + xa..y * w + xb] {
            for c in 0..3 {
                sum[c] += linear(p[c]);
            }
        }
    }
    let n = ((xb - xa) * (yb - ya)) as f64;
    let [r, g, b] = sum.map(|s| s / n);
    let x = 0.4124 * r + 0.3576 * g + 0.1805 * b;
    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    let z = 0.0193 * r + 0.1192 * g + 0.9505 * b;
    let f = |t: f64| {
        if t > 0.008856 {
            t.cbrt()
        } else {
            7.787 * t + 16.0 / 116.0
        }
    };
    let (fx, fy, fz) = (f(x / 0.9505), f(y), f(z / 1.089));
    (
        116.0 * fy - 16.0,
        (500.0 * (fx - fy)).hypot(200.0 * (fy - fz)),
    )
}

fn flat(pixels: &[u8]) -> Vec<[u8; 4]> {
    pixels.as_chunks::<4>().0.to_vec()
}

/// A raw the loupe shows at a laptop size is developed from the same source as its full-size export (the engine alone
/// would use its binned preview source), and the two agree on the clipped red.
#[test]
fn the_loupe_develops_a_raw_from_the_exports_source_and_agrees_with_the_export() {
    let h = session();
    let path = clipped_red_dng("clipped-red.dng");
    let report = h.execute("library.import", &json!({"paths": [path], "mode": "add"}));
    assert_eq!(report["ok"], true, "{report}");
    let id = report["result"]["imported"][0].as_u64().expect("imported");
    {
        let mut s = h.lock();
        let job = s.loupe_job(PhotoId(id), 1200, 800, true).expect("job");
        assert_eq!(
            job.level,
            SourceLevel::Preview,
            "the engine alone develops this size from its preview source"
        );
        let job = crate::from_the_exports_source(&mut s, job);
        assert_eq!(job.level, SourceLevel::Full);
        let thumb = s.loupe_job(PhotoId(id), 256, 256, true).expect("job");
        assert_eq!(
            crate::from_the_exports_source(&mut s, thumb).level,
            SourceLevel::Thumb,
            "tiles keep theirs"
        );
    }
    let patch = (0.5, 0.3, 0.65, 0.7);
    let loupe = h.render(id, 1200, 800, 0, 1).expect("loupe render");
    let loupe = lch(&flat(&loupe.pixels), loupe.width, loupe.height, patch);
    let export = h
        .lock()
        .export_job(PhotoId(id), 4800, 3200, OutputSpace::Srgb, OutputDepth::U8)
        .expect("export job");
    assert_eq!(export.level, SourceLevel::Full);
    let export = export.run().rendered.expect("export render").image;
    assert_eq!((export.width, export.height), (4800, 3200));
    let export = lch(&export.data, export.width, export.height, patch);
    assert!(
        export.1 > 10.0,
        "the patch is coloured (the grey around it is not): {export:?}"
    );
    assert!(
        (loupe.0 - export.0).abs() < 1.0 && (loupe.1 - export.1).abs() < 1.0,
        "loupe {loupe:?} against export {export:?}"
    );
}

/// The 5DM04152 halo (LOUPE1): its red arc's chroma in the loupe as the engine alone makes it
/// (binned preview), in the loupe now, and in a full-size export, on Color. The box is the one Q1a measured on a
/// 1024 x 1536 render, scaled to each picture.
#[test]
#[ignore = "a measurement: renders a real raw file, run on its own with --release"]
fn halo_probe() {
    let Ok(source) = std::env::var("LT_HALO_PROBE_SOURCE") else {
        return;
    };
    if std::env::var_os("LT_FIT_PROBE_GPU").is_some() {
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
    let color = h.execute(
        "develop.merge",
        &json!({"settings": {"profile": {"id": "lc.color"}}}),
    );
    assert_eq!(color["ok"], true, "{color}");
    let halo = |px: &[[u8; 4]], w: usize, ht: usize| {
        let (xa, xb) = (440 * w / 1024, 580 * w / 1024);
        let (ya, yb) = (720 * ht / 1536, 800 * ht / 1536);
        let mut box_px: Vec<[u8; 4]> = (ya..yb)
            .flat_map(|y| px[y * w + xa..y * w + xb].to_vec())
            .collect();
        box_px.sort_by_key(|p| std::cmp::Reverse(p[0] as i32 - p[1] as i32));
        let all = box_px.len();
        let whole = lch(&box_px, all, 1, (0.0, 0.0, 1.0, 1.0));
        box_px.truncate((all / 4).max(1));
        let quarter = lch(&box_px, box_px.len(), 1, (0.0, 0.0, 1.0, 1.0));
        box_px.truncate((all / 20).max(1));
        let n = box_px.len();
        // any photo: the bright, saturated pixels of the whole picture (a channel at 250 or more, another at 200 or less)
        let mut bright: Vec<[u8; 4]> = px
            .iter()
            .filter(|p| p[..3].iter().max() >= Some(&250) && p[..3].iter().min() <= Some(&200))
            .copied()
            .collect();
        if bright.is_empty() {
            bright.push([0; 4]);
        }
        let share = bright.len() as f64 / px.len() as f64 * 100.0;
        (
            lch(&box_px, n, 1, (0.0, 0.0, 1.0, 1.0)),
            quarter,
            whole,
            lch(&bright, bright.len(), 1, (0.0, 0.0, 1.0, 1.0)),
            share,
        )
    };
    let loupe = h.render(id, 1024, 1536, 0, 1).expect("loupe");
    let loupe = halo(&flat(&loupe.pixels), loupe.width, loupe.height);
    let mut binned = h
        .lock()
        .loupe_job(PhotoId(id), 1024, 1536, true)
        .expect("job");
    binned.view_cache = None;
    let binned = binned.run().rendered.expect("binned").image;
    let binned = halo(&binned.data, binned.width, binned.height);
    let (w, ht) = {
        let s = h.lock();
        let p = s.catalog.photo(PhotoId(id)).expect("photo");
        (p.width as usize, p.height as usize)
    };
    let export = h
        .lock()
        .export_job(
            PhotoId(id),
            w.max(ht),
            w.max(ht),
            OutputSpace::Srgb,
            OutputDepth::U8,
        )
        .expect("export job");
    let export = export.run().rendered.expect("export").image;
    let export = halo(&export.data, export.width, export.height);
    println!(
        "HALO L/C (box: reddest 5 %, reddest quarter, whole; whole picture's bright saturated pixels, their %): binned {binned:.1?}, loupe {loupe:.1?}, export {export:.1?}"
    );
}
