//! Q1c: the JPEG `app.export` now encodes itself (`super::jpeg`) carries exactly the metadata
//! the engine's own JPEG encoder wrote, and `pixels` encodes a caller's 16-bit TIFF as the same JPEG.
//!
//! `full_frame_jpeg` is a measurement, ignored by default (release, a real raw):
//! `LT_Q1C_RAW=/abs/photo.CR2 rustup run stable cargo test --release --manifest-path engine/Cargo.toml full_frame_jpeg -- --ignored --nocapture`

use super::tests::{export, folder};
use super::{Render, parse};
use crate::LtSession;
use crate::tests::{photo, session};
use lightcraft_engine::catalog::{Op, PhotoId};
use serde_json::{Value, json};
use std::time::Instant;

/// Every APPn segment before the first scan: (marker, payload).
fn app_segments(jpeg: &[u8]) -> Vec<(u8, Vec<u8>)> {
    assert!(jpeg.starts_with(&[0xff, 0xd8]), "not a JPEG");
    let mut out = Vec::new();
    let mut i = 2;
    while i + 4 <= jpeg.len() && jpeg[i] == 0xff {
        let marker = jpeg[i + 1];
        if marker == 0xda {
            break;
        }
        let len = u16::from_be_bytes([jpeg[i + 2], jpeg[i + 3]]) as usize;
        if (0xe0..=0xef).contains(&marker) {
            out.push((marker, jpeg[i + 4..i + 2 + len].to_vec()));
        }
        i += 2 + len;
    }
    out
}

/// The frame's component sampling factors (SOF0), one byte each.
fn sampling(jpeg: &[u8]) -> Vec<u8> {
    let at = jpeg
        .windows(2)
        .position(|w| w == [0xff, 0xc0])
        .expect("a baseline frame");
    let n = jpeg[at + 9] as usize;
    (0..n).map(|c| jpeg[at + 10 + c * 3 + 1]).collect()
}

fn credited(h: &LtSession, id: u64) {
    let mut s = h.lock();
    let mut meta = s.catalog.photo(PhotoId(id)).expect("photo").meta.clone();
    meta.creator = "Ana Example".into();
    meta.copyright = "© 2026 Ana Example".into();
    meta.copyright_url = "https://example.com/ana".into();
    meta.title = "Q1c metadata".into();
    meta.keywords = vec!["ramp".into(), "test".into()];
    s.catalog
        .apply(Op::SetMeta {
            id: PhotoId(id),
            meta: Box::new(meta),
        })
        .expect("metadata set");
}

fn made(h: &LtSession, p: Value) -> Vec<u8> {
    let mut r = parse(&p).expect("options");
    r.render = Render::Whole;
    h.make(&r).unwrap_or_else(|e| panic!("{e}")).0.bytes
}

/// The JFIF density, EXIF, XMP and ICC segments are the engine's own, byte for byte and in its order, so credit,
/// copyright, Artist and website survive as before; the file is 4:4:4.
#[test]
fn a_jpeg_carries_the_engines_own_metadata() {
    let h = session();
    let id = photo(&h);
    credited(&h, id);
    let target = folder("q1c-meta").join("meta.jpg");
    let p = json!({"id": id, "target": target.to_string_lossy(), "format": "jpeg", "quality": 98, "longEdge": 512});
    let new = made(&h, p.clone());
    let opts = parse(&p).expect("options").options;
    let old = lightcraft_engine::export::export_photo(&mut h.lock(), PhotoId(id), &opts, 1)
        .expect("the engine's own export")
        .bytes;
    let (a, b) = (app_segments(&new), app_segments(&old));
    assert_eq!(
        a.iter().map(|s| s.0).collect::<Vec<_>>(),
        vec![0xe0, 0xe1, 0xe1, 0xe2],
        "JFIF, EXIF, XMP, ICC"
    );
    assert_eq!(a, b, "the same APP segments as the engine's own JPEG");
    let m = lightcraft_meta::extract(&new);
    assert_eq!(m.artist.as_deref(), Some("Ana Example"));
    assert_eq!(m.copyright.as_deref(), Some("© 2026 Ana Example"));
    assert_eq!(m.copyright_url.as_deref(), Some("https://example.com/ana"));
    assert_eq!(m.title.as_deref(), Some("Q1c metadata"));
    assert_eq!(sampling(&new), vec![0x11; 3], "4:4:4");
}

/// `pixels`: the held 16-bit TIFF of the same export, encoded as its JPEG, is the rendered JPEG byte for byte (one
/// generation, same metadata). Refused for any other format, a relative path or another size.
#[test]
fn pixels_encode_a_sixteen_bit_tiff_as_the_photos_jpeg() {
    let h = session();
    let id = photo(&h);
    credited(&h, id);
    let dir = folder("q1c-pixels");
    let tif = dir.join("deep.tif");
    let r = export(
        &h,
        json!({"id": id, "target": tif.to_string_lossy(), "format": "tiff", "bitDepth": 16, "compression": "none", "longEdge": 400}),
    );
    assert_eq!(r["ok"], true, "{r}");
    let target = dir.join("out.jpg");
    let base = json!({"id": id, "target": target.to_string_lossy(), "format": "jpeg", "quality": 98, "longEdge": 400});
    let mut from = base.clone();
    from["pixels"] = json!(tif.to_string_lossy());
    assert_eq!(made(&h, from.clone()), made(&h, base.clone()));
    let mut png = base.clone();
    png["format"] = json!("png");
    png["target"] = json!(dir.join("x.png").to_string_lossy());
    png["pixels"] = json!(tif.to_string_lossy());
    assert!(parse(&png).is_err());
    let mut relative = base.clone();
    relative["pixels"] = json!("deep.tif");
    assert!(parse(&relative).is_err());
    let mut other = from;
    other["longEdge"] = json!(300);
    let r = export(&h, other);
    assert_eq!(r["kind"], "exportFailed", "{r}");
    assert!(!dir.join("out.jpg").exists());
}

#[test]
#[ignore = "a measurement: a full-size raw, run on its own with --release"]
fn full_frame_jpeg() {
    let raw = std::env::var("LT_Q1C_RAW").expect("LT_Q1C_RAW=/abs/photo");
    let h = session();
    let r = h.execute("library.import", &json!({"paths": [raw], "mode": "add"}));
    let id = r["result"]["imported"][0]
        .as_u64()
        .unwrap_or_else(|| panic!("{r}"));
    let dir = folder("q1c-full");
    let deep = {
        let mut p = json!({"id": id, "target": dir.join("deep.tif").to_string_lossy(), "format": "tiff", "bitDepth": 16, "compression": "none"});
        p["strips"] = json!(false);
        let mut r = parse(&p).expect("options");
        r.render = Render::Whole;
        let bytes = h.make(&r).unwrap_or_else(|e| panic!("{e}")).0.bytes;
        super::jpeg::read_tiff16(&bytes, lightcraft_engine::pipeline::OutputSpace::Srgb)
            .expect("16-bit")
    };
    println!("frame {} x {}", deep.width, deep.height);
    let base =
        parse(&json!({"id": id, "target": dir.join("x.jpg").to_string_lossy(), "format": "jpeg"}))
            .expect("options")
            .options;
    photo_band(&deep, &base);
    let mut opts = parse(&json!({"id": id, "target": dir.join("x.jpg").to_string_lossy(), "format": "jpeg", "quality": 98}))
        .expect("options")
        .options;
    for q in [98u8, 100] {
        opts.quality = q;
        let mut best = f64::MAX;
        let mut size = 0;
        for _ in 0..3 {
            let t = Instant::now();
            size = super::jpeg::encode(&deep, &opts, None)
                .expect("encoded")
                .len();
            best = best.min(t.elapsed().as_secs_f64());
        }
        let t = Instant::now();
        std::hint::black_box(super::jpeg::ycbcr_dithered(
            match &deep.samples {
                lightcraft_engine::pipeline::DeepSamples::U16(v) => v,
                _ => unreachable!(),
            },
            deep.width,
            deep.height,
        ));
        println!(
            "Q1c q{q}: {:.2} MB, encode {best:.2} s (of which YCbCr and dither {:.2} s)",
            size as f64 / 1e6,
            t.elapsed().as_secs_f64()
        );
    }
    opts.quality = 100;
    let t = Instant::now();
    let old = lightcraft_engine::export::export_photo(&mut h.lock(), PhotoId(id), &opts, 1)
        .expect("engine export");
    println!(
        "engine q100 (render and encode): {:.2} MB, {:.2} s",
        old.bytes.len() as f64 / 1e6,
        t.elapsed().as_secs_f64()
    );
    let t = Instant::now();
    let r = export(
        &h,
        json!({"id": id, "target": dir.join("q98.jpg").to_string_lossy(), "format": "jpeg", "quality": 98}),
    );
    assert_eq!(r["ok"], true, "{r}");
    println!(
        "app.export q98 (render and encode): {} bytes, {:.2} s",
        r["result"]["bytes"],
        t.elapsed().as_secs_f64()
    );
}

/// A Gaussian of `sigma` over a `w x h` plane, as three box blurs each way, edges repeated.
fn blur(p: &[f64], (w, h): (usize, usize), sigma: f64) -> Vec<f64> {
    let r = (((4.0 * sigma * sigma + 1.0).sqrt() - 1.0) / 2.0).round() as isize;
    let mut cur = p.to_vec();
    for horizontal in [true, false] {
        let (len, lines) = if horizontal { (w, h) } else { (h, w) };
        let idx = |line: usize, i: usize| {
            if horizontal {
                line * w + i
            } else {
                i * w + line
            }
        };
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
    }
    cur
}

/// The research's photo measurement (`lt-dither/dither_lab.py` `photo` and `metrics`) on a real frame: a 1200 x 1200
/// crop of the 16-bit render, smoothed (sigma 3, standing for a clean backdrop or heavy noise reduction, where banding
/// shows), encoded by Q1c at 98 and by the engine's path (RGB Bayer dither, its own encoder) at 100 and 98; band = RMS
/// luma error between a 4 px and a 48 px blur, over the crop's smooth areas.
fn photo_band(
    deep: &lightcraft_engine::pipeline::DeepImage,
    opts: &lightcraft_engine::export::ExportOptions,
) {
    use lightcraft_codecs::{ChromaSubsampling, EncodeImage, EncodeMeta, Samples};
    use lightcraft_engine::pipeline::{DeepImage, DeepSamples};
    let lightcraft_engine::pipeline::DeepSamples::U16(v) = &deep.samples else {
        unreachable!()
    };
    let (cw, ch, x0) = (1200, 1200.min(deep.height), 1800.min(deep.width - 1200));
    let size = (cw, ch);
    let planes: Vec<Vec<f64>> = (0..3)
        .map(|c| {
            let p: Vec<f64> = (0..ch)
                .flat_map(|y| (0..cw).map(move |x| (y, x)))
                .map(|(y, x)| v[(y * deep.width + x0 + x) * 3 + c] as f64 / 65_535.0 * 255.0)
                .collect();
            blur(&p, size, 3.0)
        })
        .collect();
    let luma = |p: &[Vec<f64>], i: usize| 0.2126 * p[0][i] + 0.7152 * p[1][i] + 0.0722 * p[2][i];
    let y: Vec<f64> = (0..cw * ch).map(|i| luma(&planes, i)).collect();
    let ys = blur(&y, size, 2.0);
    let mask: Vec<bool> = (0..cw * ch)
        .map(|i| {
            let (x, yy) = (i % cw, i / cw);
            if !(16..cw - 16).contains(&x) || !(16..ch - 16).contains(&yy) {
                return false;
            }
            let gx = (ys[i + 1] - ys[i - 1]) / 2.0;
            let gy = (ys[i + cw] - ys[i - cw]) / 2.0;
            y[i] > 2.0 && y[i] < 250.0 && gx.hypot(gy) < 0.5
        })
        .collect();
    let band = |decoded: &[u8]| {
        let e: Vec<f64> = (0..cw * ch)
            .map(|i| {
                let d = |c: usize| decoded[i * 3 + c] as f64 - planes[c][i];
                0.2126 * d(0) + 0.7152 * d(1) + 0.0722 * d(2)
            })
            .collect();
        let (fine, coarse) = (blur(&e, size, 4.0), blur(&e, size, 48.0));
        let (sum, n) = (0..cw * ch)
            .filter(|&i| mask[i])
            .fold((0.0, 0usize), |(s, n), i| {
                (s + (fine[i] - coarse[i]).powi(2), n + 1)
            });
        (sum / n as f64).sqrt()
    };
    let decode = |b: &[u8]| {
        zune_jpeg::JpegDecoder::new(std::io::Cursor::new(b))
            .decode()
            .expect("a JPEG")
    };
    let smooth = DeepImage {
        width: cw,
        height: ch,
        space: deep.space,
        samples: DeepSamples::U16(
            (0..cw * ch)
                .flat_map(|i| (0..3).map(move |c| (i, c)))
                .map(|(i, c)| {
                    (planes[c][i] / 255.0 * 65_535.0)
                        .round()
                        .clamp(0.0, 65_535.0) as u16
                })
                .collect(),
        ),
    };
    let mut o = opts.clone();
    o.quality = 98;
    let new = super::jpeg::encode(&smooth, &o, None).expect("Q1c");
    // The engine's 8-bit render: its `finish` floors v * 255 plus the Bayer offset at absolute coordinates.
    const BAYER: [u8; 64] = [
        0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26, 12, 44, 4, 36, 14, 46, 6, 38,
        60, 28, 52, 20, 62, 30, 54, 22, 3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57,
        25, 15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21,
    ];
    let rgb8: Vec<u8> = (0..cw * ch)
        .flat_map(|i| (0..3).map(move |c| (i, c)))
        .map(|(i, c)| {
            let off = (BAYER[(i / cw % 8) * 8 + (i % cw % 8)] as f64 + 0.5) / 64.0;
            (planes[c][i] + off).clamp(0.0, 255.0) as u8
        })
        .collect();
    let img = EncodeImage::new(cw as u32, ch as u32, 3, Samples::U8(&rgb8));
    println!(
        "photo crop (smoothed, smooth-area mask {:.0} %):",
        100.0 * mask.iter().filter(|m| **m).count() as f64 / mask.len() as f64
    );
    println!(
        "  Q1c 98: band {:.3}, {} KB",
        band(&decode(&new)),
        new.len() / 1024
    );
    for q in [100u8, 98] {
        let old = lightcraft_codecs::encode::encode_jpeg(
            &img,
            q,
            ChromaSubsampling::S444,
            &EncodeMeta::default(),
        )
        .expect("engine");
        println!(
            "  engine {q}: band {:.3}, {} KB",
            band(&decode(&old)),
            old.len() / 1024
        );
    }
}
