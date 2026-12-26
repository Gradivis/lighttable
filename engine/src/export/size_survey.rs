//! File sizes of `app.export` (slice 2): not a check, a measurement. Ignored
//! by default; run it on its own (release, it renders 6000 x 4000 photos):
//!
//! `rustup run stable cargo test --release --manifest-path engine/Cargo.toml size_survey -- --ignored --nocapture`
//!
//! It makes photo-like 16-bit PNG sources in the temporary folder (smooth gradients, hard edges, fine detail and a
//! film-grain-like noise at several levels), exports each through `app.export` in every format the sheet offers and
//! prints the sizes and times. `LT_SIZE_SURVEY_SOURCE=/abs/path` adds that file first (an approved copy of a real
//! photo, such as a CR2; nothing is written beside it). For the PNGs it also re-encodes the exported pixels in memory with
//! stronger deflate settings (the png crate the engine already uses) and checks the decoded samples are identical, to
//! show how much a stronger encoder would save. Nothing here is used by the app; nothing is deleted.

use super::tests::{export, folder};
use crate::tests::session;
use serde_json::json;
use std::path::{Path, PathBuf};
use std::time::Instant;

const W: usize = 6000;
const H: usize = 4000;

/// A small xorshift generator: the same fixture every run.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> f64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 11) as f64 / (1u64 << 53) as f64
    }

    /// Roughly normal, mean 0 and standard deviation 1 (four uniforms summed).
    fn normal(&mut self) -> f64 {
        (self.next() + self.next() + self.next() + self.next() - 2.0) * 3f64.sqrt()
    }
}

/// A photo-like picture as 16-bit RGB: a sky gradient and vignette, a darker "subject" disc with fine stripes, hard
/// edged blocks, and grain with standard deviation `grain` in 8-bit levels (mostly luminance, a little chroma).
pub(super) fn fixture(w: usize, h: usize, grain: f64) -> Vec<u16> {
    let mut rng = Rng(0x9E37_79B9_7F4A_7C15);
    let mut out = Vec::with_capacity(w * h * 3);
    for y in 0..h {
        for x in 0..w {
            let (u, v) = (x as f64 / w as f64, y as f64 / h as f64);
            let d = ((u - 0.5).powi(2) + (v - 0.5).powi(2)).sqrt();
            let vignette = 1.0 - 1.4 * d * d;
            let mut rgb = [0.55 - 0.3 * v, 0.62 - 0.25 * v, 0.85 - 0.2 * v];
            let subject = ((u - 0.62).powi(2) * 2.25 + (v - 0.58).powi(2)).sqrt();
            if subject < 0.22 {
                let stripes = 0.06 * ((x as f64 * 0.35).sin() * (y as f64 * 0.11).cos());
                rgb = [0.62 + stripes, 0.45 + stripes, 0.38 + stripes];
            }
            if (0.08..0.3).contains(&u) && (0.62..0.9).contains(&v) {
                rgb = [0.12, 0.1, 0.09];
            }
            if (0.12..0.2).contains(&u) && (0.1..0.35).contains(&v) {
                rgb = [0.95, 0.93, 0.9];
            }
            let luma = rng.normal() * grain / 255.0;
            for value in rgb {
                let chroma = rng.normal() * grain * 0.3 / 255.0;
                let s = (value * vignette + luma + chroma).clamp(0.0, 1.0);
                out.push((s * 65_535.0).round() as u16);
            }
        }
    }
    out
}

pub(super) fn write_png16(path: &Path, (w, h): (usize, usize), samples: &[u16]) {
    let file = std::io::BufWriter::new(std::fs::File::create_new(path).expect("a new source"));
    let mut enc = png::Encoder::new(file, w as u32, h as u32);
    enc.set_color(png::ColorType::Rgb);
    enc.set_depth(png::BitDepth::Sixteen);
    enc.set_compression(png::Compression::Fast);
    let bytes: Vec<u8> = samples.iter().flat_map(|s| s.to_be_bytes()).collect();
    let mut w = enc.write_header().expect("header");
    w.write_image_data(&bytes).expect("pixels");
}

struct Decoded {
    raw: Vec<u8>,
    width: u32,
    height: u32,
    depth: png::BitDepth,
    colour: png::ColorType,
}

/// A PNG's raw samples (big-endian bytes for 16-bit), its size, depth and colour type.
fn decode_png(bytes: &[u8]) -> Decoded {
    let mut r = png::Decoder::new(std::io::Cursor::new(bytes))
        .read_info()
        .expect("a PNG");
    let mut raw = vec![0; r.output_buffer_size().expect("size")];
    let info = r.next_frame(&mut raw).expect("pixels");
    raw.truncate(info.buffer_size());
    Decoded {
        raw,
        width: info.width,
        height: info.height,
        depth: info.bit_depth,
        colour: info.color_type,
    }
}

/// Re-encodes decoded pixels with `deflate` and `filter`; returns the bytes and the seconds it took.
fn reencode(d: &Decoded, deflate: png::DeflateCompression, filter: png::Filter) -> (Vec<u8>, f64) {
    let started = Instant::now();
    let mut out = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut out, d.width, d.height);
        enc.set_color(d.colour);
        enc.set_depth(d.depth);
        enc.set_deflate_compression(deflate);
        enc.set_filter(filter);
        let mut wr = enc.write_header().expect("header");
        wr.write_image_data(&d.raw).expect("pixels");
    }
    (out, started.elapsed().as_secs_f64())
}

fn mb(bytes: u64) -> String {
    format!("{:.1}", bytes as f64 / 1_000_000.0)
}

fn sources() -> Vec<(String, PathBuf)> {
    let mut all: Vec<(String, PathBuf)> = std::env::var("LT_SIZE_SURVEY_SOURCE")
        .map(|real| vec![("real".to_string(), PathBuf::from(real))])
        .unwrap_or_default();
    let dir = folder("survey-sources");
    all.extend([0.0, 1.0, 2.5, 5.0].iter().map(|&grain| {
        let path = dir.join(format!("grain-{grain}.png"));
        if !path.exists() {
            write_png16(&path, (W, H), &fixture(W, H, grain));
        }
        (format!("grain {grain}"), path)
    }));
    all
}

#[test]
#[ignore = "a measurement: renders 6000 x 4000 photos, run on its own with --release"]
fn size_survey() {
    let h = session();
    let configs: Vec<(&str, serde_json::Value)> = vec![
        ("PNG 8", json!({"format": "png", "bitDepth": 8})),
        ("PNG 16", json!({"format": "png", "bitDepth": 16})),
        (
            "TIFF 8 none",
            json!({"format": "tiff", "bitDepth": 8, "compression": "none"}),
        ),
        (
            "TIFF 8 LZW",
            json!({"format": "tiff", "bitDepth": 8, "compression": "lzw"}),
        ),
        (
            "TIFF 16 none",
            json!({"format": "tiff", "bitDepth": 16, "compression": "none"}),
        ),
        (
            "TIFF 16 LZW",
            json!({"format": "tiff", "bitDepth": 16, "compression": "lzw"}),
        ),
        ("JPEG 50", json!({"format": "jpeg", "quality": 50})),
        ("JPEG 70", json!({"format": "jpeg", "quality": 70})),
        ("JPEG 85", json!({"format": "jpeg", "quality": 85})),
        ("JPEG 95", json!({"format": "jpeg", "quality": 95})),
        ("JPEG 100", json!({"format": "jpeg", "quality": 100})),
    ];
    println!("source | export | MB | bytes per pixel | seconds (render and encode)");
    let mut pngs: Vec<(String, PathBuf)> = Vec::new();
    for (label, source) in sources() {
        let report = h.execute(
            "library.import",
            &json!({"paths": [source.to_string_lossy()], "mode": "add"}),
        );
        let id = report["result"]["imported"][0]
            .as_u64()
            .unwrap_or_else(|| panic!("imported {}: {report}", source.display()));
        let out = folder(&format!("survey-{}", label.replace(' ', "-")));
        for (name, extra) in &configs {
            let ext = match extra["format"].as_str() {
                Some("png") => "png",
                Some("tiff") => "tif",
                _ => "jpg",
            };
            let target = out.join(format!("{}.{ext}", name.replace(' ', "-")));
            let mut p = json!({"id": id, "target": target.to_string_lossy()});
            for (k, v) in extra.as_object().expect("object") {
                p[k] = v.clone();
            }
            let started = Instant::now();
            let r = export(&h, p);
            let seconds = started.elapsed().as_secs_f64();
            assert_eq!(r["ok"], true, "{label} {name}: {r}");
            let path = PathBuf::from(r["result"]["path"].as_str().expect("path"));
            let bytes = std::fs::metadata(&path).expect("written").len();
            let pixels = r["result"]["width"].as_u64().expect("width")
                * r["result"]["height"].as_u64().expect("height");
            println!(
                "{label} | {name} | {} | {:.2} | {seconds:.1}",
                mb(bytes),
                bytes as f64 / pixels as f64
            );
            if ext == "png" {
                pngs.push((format!("{label} {name}"), path));
            }
        }
    }
    println!(
        "\nPNG re-encoded in memory from the exported pixels (decoded samples compared: identical)"
    );
    println!(
        "png | engine MB | zlib 6 adaptive MB (s) | zlib 9 adaptive MB (s) | zlib 9 paeth MB (s)"
    );
    for (label, path) in pngs {
        let file = std::fs::read(&path).expect("png");
        let decoded = decode_png(&file);
        let mut cells = Vec::new();
        for (deflate, filter) in [
            (png::DeflateCompression::Level(6), png::Filter::Adaptive),
            (png::DeflateCompression::Level(9), png::Filter::Adaptive),
            (png::DeflateCompression::Level(9), png::Filter::Paeth),
        ] {
            let (bytes, seconds) = reencode(&decoded, deflate, filter);
            assert_eq!(
                decode_png(&bytes).raw,
                decoded.raw,
                "{label}: pixels must be identical"
            );
            cells.push(format!("{} ({seconds:.1})", mb(bytes.len() as u64)));
        }
        println!(
            "{label} | {} | {}",
            mb(file.len() as u64),
            cells.join(" | ")
        );
    }
}
