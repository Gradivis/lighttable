//! Q1 and Q1c: 8-bit exports of smooth 16-bit gradients show no banding.
//!
//! PNG and TIFF at 8 bits keep the engine's own 8 x 8 Bayer dither (its `finish`, CPU and GPU alike). A JPEG is
//! rendered at 16 bits and dithered in YCbCr by `super::jpeg` at 4:4:4 (Q1c), so the dither is in the values the
//! encoder codes, and a dark saturated colour no longer bands in the RGB to YCbCr rounding. Each export is measured
//! against the same render exported at 16 bits; JPEGs are read back by two decoders, zune-jpeg and ImageIO.

use super::tests::folder;
use super::{Render, parse};
use crate::LtSession;
use crate::tests::session;
use serde_json::{Value, json};

const W: usize = 2048;
/// Three ramps of `RAMP` rows each: grey, sky blue, and a dark saturated red to purple.
const RAMP: usize = 128;
const H: usize = 3 * RAMP;

/// Slow ramps across the width, 16-bit RGB, each spanning some 15 to 30 8-bit levels per channel, so an undithered
/// 8-bit copy would show bands of 70 pixels and more.
fn gradient() -> Vec<u16> {
    let mut out = Vec::with_capacity(W * H * 3);
    for y in 0..H {
        for x in 0..W {
            let u = x as f64 / (W - 1) as f64;
            let rgb = match y / RAMP {
                0 => [0.30 + 0.10 * u; 3],
                1 => [0.35 + 0.10 * u, 0.55 + 0.07 * u, 0.80 + 0.06 * u],
                _ => [0.24 + 0.08 * u, 0.02 + 0.03 * u, 0.10 + 0.14 * u],
            };
            out.extend(rgb.map(|v| (v * 65_535.0).round() as u16));
        }
    }
    out
}

fn source(h: &LtSession) -> u64 {
    static MADE: std::sync::Once = std::sync::Once::new();
    let path = folder("dither-source").join("ramps.png");
    // (once per test process: the tests here run side by side)
    MADE.call_once(|| super::size_survey::write_png16(&path, (W, H), &gradient()));
    let r = h.execute(
        "library.import",
        &json!({"paths": [path.to_string_lossy()], "mode": "add"}),
    );
    let id = r["result"]["imported"][0]
        .as_u64()
        .unwrap_or_else(|| panic!("imported: {r}"));
    let r = h.execute("library.select", &json!({"ids": [id], "active": id}));
    assert_eq!(r["ok"], true, "{r}");
    id
}

/// The photo exported in memory with `extra` options (never written: the target only passes the guard), rendered
/// whole; its file's bytes.
fn exported(h: &LtSession, id: u64, name: &str, extra: Value) -> Vec<u8> {
    let mut p = json!({"id": id, "target": folder("dither-exports").join(name).to_string_lossy()});
    for (k, v) in extra.as_object().expect("options") {
        p[k] = v.clone();
    }
    let mut r = parse(&p).expect("options");
    r.render = Render::Whole;
    let (made, _) = h.make(&r).unwrap_or_else(|e| panic!("{name}: {e}"));
    assert_eq!((made.width, made.height), (W, H), "{name}");
    made.bytes
}

/// A file's samples as 0..1 RGB, by its own decoder (zune-jpeg for a JPEG).
fn samples(name: &str, bytes: &[u8]) -> Vec<f64> {
    match name.rsplit('.').next() {
        Some("png") => {
            let mut d = png::Decoder::new(std::io::Cursor::new(bytes))
                .read_info()
                .expect("a PNG");
            let mut buf = vec![0; d.output_buffer_size().expect("size")];
            let info = d.next_frame(&mut buf).expect("pixels");
            buf.truncate(info.buffer_size());
            match info.bit_depth {
                png::BitDepth::Sixteen => buf
                    .as_chunks::<2>()
                    .0
                    .iter()
                    .map(|b| u16::from_be_bytes(*b) as f64 / 65_535.0)
                    .collect(),
                _ => buf.into_iter().map(|v| v as f64 / 255.0).collect(),
            }
        }
        Some("tif") => tiff8(bytes),
        _ => zune_jpeg::JpegDecoder::new(std::io::Cursor::new(bytes))
            .decode()
            .expect("a JPEG")
            .into_iter()
            .map(|v| v as f64 / 255.0)
            .collect(),
    }
}

/// An 8-bit RGB or RGBA TIFF's samples as 0..1 RGB.
fn tiff8(bytes: &[u8]) -> Vec<f64> {
    use tiff::decoder::{Decoder, DecodingResult};
    let mut d = Decoder::new(std::io::Cursor::new(bytes)).expect("a TIFF");
    let channels = match d.colortype().expect("colour type") {
        tiff::ColorType::RGB(8) => 3,
        tiff::ColorType::RGBA(8) => 4,
        other => panic!("not 8-bit RGB: {other:?}"),
    };
    let DecodingResult::U8(v) = d.read_image().expect("pixels") else {
        panic!("not 8-bit");
    };
    v.chunks_exact(channels)
        .flat_map(|p| [p[0], p[1], p[2]])
        .map(|v| v as f64 / 255.0)
        .collect()
}

/// A JPEG decoded by ImageIO (macOS's own decoder, as Preview and Safari read it), drawn into a bitmap in the image's own
/// colour space so nothing is colour-matched, as 0..1 RGB.
fn imageio(bytes: &[u8]) -> Vec<f64> {
    use std::ffi::c_void;
    type Ref = *const c_void;
    #[repr(C)]
    struct Rect([f64; 4]);
    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFDataCreate(alloc: Ref, bytes: *const u8, len: isize) -> Ref;
        fn CFRelease(r: Ref);
    }
    #[link(name = "ImageIO", kind = "framework")]
    unsafe extern "C" {
        fn CGImageSourceCreateWithData(data: Ref, options: Ref) -> Ref;
        fn CGImageSourceCreateImageAtIndex(source: Ref, index: usize, options: Ref) -> Ref;
    }
    #[link(name = "CoreGraphics", kind = "framework")]
    unsafe extern "C" {
        fn CGImageGetWidth(image: Ref) -> usize;
        fn CGImageGetHeight(image: Ref) -> usize;
        fn CGImageGetColorSpace(image: Ref) -> Ref;
        fn CGBitmapContextCreate(
            data: *mut c_void,
            w: usize,
            h: usize,
            bits: usize,
            row: usize,
            space: Ref,
            info: u32,
        ) -> Ref;
        fn CGContextDrawImage(context: Ref, rect: Rect, image: Ref);
    }
    const NONE_SKIP_LAST: u32 = 5;
    // SAFETY: test-only calls into ImageIO and CoreGraphics; every object made here is checked for null and released,
    // and the bitmap they draw into is `out`, which outlives the context.
    unsafe {
        let data = CFDataCreate(std::ptr::null(), bytes.as_ptr(), bytes.len() as isize);
        let source = CGImageSourceCreateWithData(data, std::ptr::null());
        assert!(!source.is_null(), "ImageIO can't read the JPEG");
        let image = CGImageSourceCreateImageAtIndex(source, 0, std::ptr::null());
        assert!(!image.is_null(), "ImageIO can't decode the JPEG");
        let (w, h) = (CGImageGetWidth(image), CGImageGetHeight(image));
        let mut out = vec![0u8; w * h * 4];
        let context = CGBitmapContextCreate(
            out.as_mut_ptr().cast(),
            w,
            h,
            8,
            w * 4,
            CGImageGetColorSpace(image),
            NONE_SKIP_LAST,
        );
        assert!(!context.is_null(), "no bitmap context");
        CGContextDrawImage(context, Rect([0.0, 0.0, w as f64, h as f64]), image);
        for r in [context, image, source, data] {
            CFRelease(r);
        }
        out.as_chunks::<4>()
            .0
            .iter()
            .flat_map(|p| [p[0], p[1], p[2]])
            .map(|v| v as f64 / 255.0)
            .collect()
    }
}

/// What an 8-bit export does to one ramp, in 8-bit levels, against the 16-bit reference: the longest run of one value
/// along an 8-row band's column means (any channel), the mean error, the worst error of an 8 x 8 block's mean, and
/// `band`, the research's banding measure (`lt-dither/dither_lab.py` `metrics`): the error kept between a blur of 4 px
/// and one of 48 px (where a band lives: wider than dither and grain, narrower than the ramp), as luma, RMS.
#[derive(Debug)]
struct Banding {
    longest_run: usize,
    mean_error: f64,
    worst_block: f64,
    band: f64,
}

fn at(x: usize, y: usize, c: usize) -> usize {
    (y * W + x) * 3 + c
}

/// A Gaussian of `sigma` along rows (`step` 1) or columns (`step` W) of a `W x H` plane, as three box blurs, edges
/// repeated.
fn blur_pass(p: &[f64], sigma: f64, horizontal: bool) -> Vec<f64> {
    let r = ((((12.0 * sigma * sigma / 3.0) + 1.0).sqrt() - 1.0) / 2.0).round() as isize;
    let (len, lines) = if horizontal { (W, H) } else { (H, W) };
    let idx = |line: usize, i: usize| {
        if horizontal {
            line * W + i
        } else {
            i * W + line
        }
    };
    let mut cur = p.to_vec();
    for _ in 0..3 {
        let mut next = vec![0.0; cur.len()];
        for line in 0..lines {
            let get = |i: isize| cur[idx(line, i.clamp(0, len as isize - 1) as usize)];
            let mut sum: f64 = (-r..=r).map(get).sum();
            for i in 0..len {
                next[idx(line, i)] = sum / (2 * r + 1) as f64;
                sum += get(i as isize + r + 1) - get(i as isize - r);
            }
        }
        cur = next;
    }
    cur
}

fn blur(p: &[f64], sigma: f64) -> Vec<f64> {
    blur_pass(&blur_pass(p, sigma, true), sigma, false)
}

fn banding(out: &[f64], reference: &[f64]) -> [Banding; 3] {
    assert_eq!(out.len(), reference.len());
    let error: Vec<f64> = out
        .iter()
        .zip(reference)
        .map(|(o, r)| (o - r) * 255.0)
        .collect();
    // Luma of the error, as the research measured it (Rec. 709 weights).
    let luma: Vec<f64> = (0..W * H)
        .map(|i| 0.2126 * error[i * 3] + 0.7152 * error[i * 3 + 1] + 0.0722 * error[i * 3 + 2])
        .collect();
    let (fine, coarse) = (blur(&luma, 4.0), blur(&luma, 48.0));
    std::array::from_fn(|ramp| {
        let rows = ramp * RAMP..(ramp + 1) * RAMP;
        let mut longest_run = 0;
        for band in rows.clone().step_by(8) {
            for c in 0..3 {
                let mean = |x: usize| (band..band + 8).map(|y| out[at(x, y, c)]).sum::<f64>();
                let mut run = 1;
                for x in 1..W {
                    run = if mean(x) == mean(x - 1) { run + 1 } else { 1 };
                    longest_run = longest_run.max(run);
                }
            }
        }
        let n = RAMP * W * 3;
        let mean_error = rows
            .clone()
            .flat_map(|y| (0..W * 3).map(move |i| y * W * 3 + i))
            .map(|i| error[i])
            .sum::<f64>()
            / n as f64;
        let mut worst_block: f64 = 0.0;
        for by in rows.clone().step_by(8) {
            for bx in (0..W).step_by(8) {
                for c in 0..3 {
                    let sum: f64 = (by..by + 8)
                        .flat_map(|y| (bx..bx + 8).map(move |x| at(x, y, c)))
                        .map(|i| error[i])
                        .sum();
                    worst_block = worst_block.max((sum / 64.0).abs());
                }
            }
        }
        // Inside the ramp: 8 rows from its edges and 16 px from the sides, as the research's mask.
        let inner: Vec<f64> = (rows.start + 8..rows.end - 8)
            .flat_map(|y| (16..W - 16).map(move |x| y * W + x))
            .map(|i| fine[i] - coarse[i])
            .collect();
        let band = (inner.iter().map(|v| v * v).sum::<f64>() / inner.len() as f64).sqrt();
        Banding {
            longest_run,
            mean_error,
            worst_block,
            band,
        }
    })
}

/// The run an undithered copy would show: the width over the fewest 8-bit levels any channel of any ramp spans.
fn undithered_run(reference: &[f64]) -> usize {
    let span =
        |y: usize, c: usize| (reference[at(W - 1, y, c)] - reference[at(0, y, c)]).abs() * 255.0;
    let fewest = (0..3)
        .flat_map(|ramp| (0..3).map(move |c| span(ramp * RAMP + RAMP / 2, c)))
        .fold(f64::MAX, f64::min);
    (W as f64 / fewest.max(1.0)) as usize
}

const RAMPS: [&str; 3] = ["grey", "sky", "red-purple"];

fn show(name: &str, b: &[Banding; 3]) {
    for (ramp, b) in RAMPS.iter().zip(b) {
        println!(
            "{name} {ramp}: band {:.3}, longest run {} px, mean error {:+.4}, worst 8x8 block {:.3} levels",
            b.band, b.longest_run, b.mean_error, b.worst_block
        );
    }
}

/// PNG 8 and TIFF 8 keep the engine's RGB dither: the band means step every few pixels where an undithered copy holds
/// a level for 70 and more, the mean error is nil and every 8 x 8 block tracks the reference within a tenth of a level.
/// `LT_STRIP_GPU=1` renders on the GPU, whose `finish` dithers with the same table.
#[test]
fn lossless_eight_bit_exports_of_a_smooth_gradient_do_not_band() {
    super::strips_tests::gpu_if_asked();
    let h = session();
    let id = source(&h);
    let reference = samples(
        "reference.png",
        &exported(
            &h,
            id,
            "reference.png",
            json!({"format": "png", "bitDepth": 16}),
        ),
    );
    let plain = undithered_run(&reference);
    assert!(
        plain >= 64,
        "the fixture should band without dither ({plain} px)"
    );
    let lossless = [
        ("eight.png", json!({"format": "png"})),
        (
            "eight.tif",
            json!({"format": "tiff", "bitDepth": 8, "compression": "none"}),
        ),
    ];
    for (name, extra) in lossless {
        let b = banding(&samples(name, &exported(&h, id, name, extra)), &reference);
        show(name, &b);
        for (ramp, b) in RAMPS.iter().zip(&b) {
            assert!(b.longest_run <= 16, "{name} {ramp}: {b:?}");
            assert!(b.mean_error.abs() <= 0.01, "{name} {ramp}: {b:?}");
            assert!(b.worst_block <= 0.1, "{name} {ramp}: {b:?}");
        }
    }
}

/// The engine's own JPEG encoder (the path before Q1c) on its 8-bit RGB-dithered render, at `q`.
fn engine_jpeg(h: &LtSession, id: u64, q: u8) -> Vec<u8> {
    let opts = lightcraft_engine::export::ExportOptions {
        format: lightcraft_engine::export::ExportFormat::Jpeg,
        quality: q,
        remove_location: true,
        ..Default::default()
    };
    lightcraft_engine::export::export_photo(
        &mut h.lock(),
        lightcraft_engine::catalog::PhotoId(id),
        &opts,
        1,
    )
    .expect("the engine's own export")
    .bytes
}

/// Q1c: a JPEG at 98 (LightTable's default) bands no more, in all, than the engine's own encoder did at 100, and far
/// less than it did at 98, read back by zune-jpeg and by ImageIO alike; the two decoders agree. Measured 2026-12-03
/// (band in levels, grey / sky / dark red-purple): Q1c 98 0.050 / 0.076 / 0.074, engine 100
/// 0.041 / 0.096 / 0.077, engine 98 0.056 / 0.174 / 0.159. The bounds below leave a little room over those; Q1c 100 and
/// 95 are printed too. `LT_Q1C_PRINT=1` prints everything without checking.
#[test]
fn jpeg_exports_of_a_smooth_gradient_do_not_band() {
    super::strips_tests::gpu_if_asked();
    let check = std::env::var("LT_Q1C_PRINT").is_err();
    let h = session();
    let id = source(&h);
    let reference = samples(
        "reference.png",
        &exported(
            &h,
            id,
            "reference.png",
            json!({"format": "png", "bitDepth": 16}),
        ),
    );
    let mut before = 0.0;
    for q in [100u8, 98] {
        let name = format!("engine-q{q}.jpg");
        let bytes = engine_jpeg(&h, id, q);
        println!("{name}: {} bytes", bytes.len());
        let b = banding(&samples(&name, &bytes), &reference);
        show(&name, &b);
        if q == 100 {
            before = b.iter().map(|b| b.band).sum();
        }
    }
    let mut sizes = Vec::new();
    for q in [100, 98, 95] {
        let name = format!("q{q}.jpg");
        let bytes = exported(&h, id, &name, json!({"format": "jpeg", "quality": q}));
        sizes.push(bytes.len());
        let zune = samples(&name, &bytes);
        let io = imageio(&bytes);
        let apart = zune
            .iter()
            .zip(&io)
            .map(|(a, b)| (a - b).abs())
            .sum::<f64>()
            / zune.len() as f64
            * 255.0;
        println!(
            "{name}: {} bytes, decoders {apart:.3} levels apart on average",
            bytes.len()
        );
        assert!(
            apart <= 0.1,
            "{name}: zune-jpeg and ImageIO differ by {apart:.3} levels on average"
        );
        for (decoder, out) in [("zune", &zune), ("imageio", &io)] {
            let b = banding(out, &reference);
            show(&format!("{name} ({decoder})"), &b);
            if q != 98 || !check {
                continue;
            }
            let all: f64 = b.iter().map(|b| b.band).sum();
            assert!(
                all <= before * 1.1,
                "{name} ({decoder}): band {all:.3} in all, the engine's 100 {before:.3}"
            );
            for (ramp, b) in RAMPS.iter().zip(&b) {
                assert!(b.band <= 0.09, "{name} {ramp} ({decoder}): {b:?}");
                assert!(b.longest_run <= 40, "{name} {ramp} ({decoder}): {b:?}");
                // (ImageIO's YCbCr to RGB rounds dark reds up by some 0.06 of a level)
                assert!(
                    b.mean_error.abs() <= 0.08,
                    "{name} {ramp} ({decoder}): {b:?}"
                );
            }
        }
    }
    // File size: smaller at each step down, and at 98 well under the 100 file.
    assert!(sizes[0] > sizes[1] && sizes[1] > sizes[2], "{sizes:?}");
    assert!((sizes[1] as f64) < 0.85 * sizes[0] as f64, "{sizes:?}");
}

/// What a later resize by someone else does to an 8-bit file (LT-PNG-DITHER): each 2 x 2 block's mean, rounded to a
/// whole 8-bit level (`round`) or not (the reference), drawn back at full size so `banding` reads it as before.
fn halved(s: &[f64], round: bool) -> Vec<f64> {
    let mut out = vec![0.0; s.len()];
    for by in (0..H).step_by(2) {
        for bx in (0..W).step_by(2) {
            for c in 0..3 {
                let cells = [(bx, by), (bx + 1, by), (bx, by + 1), (bx + 1, by + 1)];
                let mean = cells.iter().map(|&(x, y)| s[at(x, y, c)]).sum::<f64>() / 4.0;
                let v = if round {
                    (mean * 255.0).round() / 255.0
                } else {
                    mean
                };
                for (x, y) in cells {
                    out[at(x, y, c)] = v;
                }
            }
        }
    }
    out
}

fn png_bit_depth(bytes: &[u8]) -> png::BitDepth {
    png::Decoder::new(std::io::Cursor::new(bytes))
        .read_info()
        .expect("a PNG")
        .info()
        .bit_depth
}

/// LT-PNG-DITHER: a PNG 8 with `dither` keeps the ramps as smooth as the engine's own
/// ordered dither does in the file itself, and keeps them far smoother once the file is halved and rounded again
/// (a web resize), where the ordered pattern averages away and the bands come back. Measured 2026-12-22 on these
/// ramps, grey / sky / red-purple, band in levels: in the file, strong 0.023 / 0.022 / 0.023; halved, ordered 0.200 /
/// 0.152 / 0.107, strong 0.072 / 0.061 / 0.047.
#[test]
fn a_dithered_png_keeps_a_smooth_gradient_through_a_halving() {
    super::strips_tests::gpu_if_asked();
    let h = session();
    let id = source(&h);
    let reference = samples(
        "reference.png",
        &exported(
            &h,
            id,
            "reference.png",
            json!({"format": "png", "bitDepth": 16}),
        ),
    );
    let plain_bytes = exported(&h, id, "plain.png", json!({"format": "png"}));
    let plain = samples("plain.png", &plain_bytes);
    let bytes = exported(
        &h,
        id,
        "strong.png",
        json!({"format": "png", "dither": true}),
    );
    println!(
        "plain.png {} bytes, strong.png {} bytes",
        plain_bytes.len(),
        bytes.len()
    );
    assert_eq!(png_bit_depth(&bytes), png::BitDepth::Eight);
    let strong = samples("strong.png", &bytes);
    let stored = banding(&strong, &reference);
    show("strong.png", &stored);
    for (ramp, b) in RAMPS.iter().zip(&stored) {
        assert!(b.band <= 0.05, "strong {ramp}: {b:?}");
        assert!(b.mean_error.abs() <= 0.02, "strong {ramp}: {b:?}");
        // (random noise: a block's mean wanders by about 0.06 of a level, at most some 0.26 over the ramps)
        assert!(b.worst_block <= 0.35, "strong {ramp}: {b:?}");
    }
    let half_ref = halved(&reference, false);
    let before = banding(&halved(&plain, true), &half_ref);
    let after = banding(&halved(&strong, true), &half_ref);
    show("plain.png halved", &before);
    show("strong.png halved", &after);
    for ((ramp, b), a) in RAMPS.iter().zip(&before).zip(&after) {
        assert!(
            a.band <= 0.5 * b.band,
            "{ramp}: strong {a:?}, ordered {b:?}"
        );
    }
}

/// The dither is placed by the pixel's place in the whole frame, so a strip export's file holds the same samples as
/// the whole render's.
#[test]
fn a_dithered_png_in_strips_matches_the_whole_render() {
    let h = session();
    let id = source(&h);
    let p = json!({"id": id, "target": folder("dither-exports").join("strips.png").to_string_lossy(),
        "format": "png", "dither": true});
    let mut r = parse(&p).expect("options");
    r.render = Render::Strips { rows: 96, halo: 32 };
    let plan = super::strip_plan(&mut h.lock(), &r, (W, H)).expect("a strip plan");
    assert!(plan.len() > 1);
    let (strips, _) = h.make(&r).expect("strips");
    let whole = exported(
        &h,
        id,
        "whole.png",
        json!({"format": "png", "dither": true}),
    );
    assert_eq!(
        samples("strips.png", &strips.bytes),
        samples("whole.png", &whole)
    );
}
