//! GRAIN1 kernel and determinism tests. The bench is `#[ignore]`d: run it in release with
//! `cargo test --release grain1::tests::bench -- --ignored --nocapture`.

use std::time::Instant;

use super::apply::{ApplyError, Window, apply};
use super::model::{GRAIN1_MODEL_VERSION, Grain1, GrainParams, ISO_LEVELS, SHAPE_GREYS};

fn params(iso: u32, colour: f64, seed: u32) -> GrainParams {
    GrainParams {
        amount: 100.0,
        colour,
        iso,
        seed,
        ..GrainParams::default()
    }
}

/// Per-channel grain (encoded units) on a flat grey window of `w` × `h` at `(ox, oy)` in a `full_w` × `full_h` frame.
fn grey_deltas(
    g: &Grain1,
    grey: f32,
    w: usize,
    h: usize,
    (ox, oy): (usize, usize),
    (fw, fh): (usize, usize),
) -> [Vec<f64>; 3] {
    let mut buf = vec![grey; w * h * 3];
    let win = Window {
        origin_x: ox,
        origin_y: oy,
        full_w: fw,
        full_h: fh,
    };
    apply(g, &mut buf, w, h, w * 3, 3, win).unwrap();
    [0, 1, 2].map(|c| {
        buf.iter()
            .skip(c)
            .step_by(3)
            .map(|&v| (v - grey) as f64)
            .collect()
    })
}

fn mean(v: &[f64]) -> f64 {
    v.iter().sum::<f64>() / v.len() as f64
}

fn std(v: &[f64]) -> f64 {
    let m = mean(v);
    (v.iter().map(|x| (x - m) * (x - m)).sum::<f64>() / v.len() as f64).sqrt()
}

fn corr(a: &[f64], b: &[f64]) -> f64 {
    let (ma, mb) = (mean(a), mean(b));
    let cov = a
        .iter()
        .zip(b)
        .map(|(x, y)| (x - ma) * (y - mb))
        .sum::<f64>()
        / a.len() as f64;
    cov / (std(a) * std(b))
}

const REF: (usize, usize) = (6000, 4000);

#[test]
fn colour_0_is_monochrome() {
    let g = Grain1::new(&params(800, 0.0, 3)).unwrap();
    let [r, gr, b] = grey_deltas(&g, 0.5, 256, 256, (1000, 1000), REF);
    assert!(std(&r) > 0.01);
    assert_eq!(r, gr);
    assert_eq!(r, b);
    assert!((corr(&r, &b) - 1.0).abs() < 1e-9);
}

#[test]
fn colour_100_decorrelates_the_channels() {
    let g = Grain1::new(&params(800, 100.0, 3)).unwrap();
    let [r, gr, b] = grey_deltas(&g, 0.5, 512, 512, (1000, 1000), REF);
    for (a, c) in [(&r, &gr), (&gr, &b), (&r, &b)] {
        let k = corr(a, c);
        assert!(k.abs() <= 0.1, "channel correlation {k}");
    }
}

#[test]
fn black_and_white_are_unchanged() {
    let g = Grain1::new(&GrainParams {
        colour: 60.0,
        tone: -100.0,
        ..params(3200, 0.0, 9)
    })
    .unwrap();
    for v in [0u8, 255] {
        let mut buf = vec![v; 300 * 200 * 4];
        apply(
            &g,
            &mut buf,
            300,
            200,
            1200,
            4,
            Window {
                origin_x: 10,
                origin_y: 20,
                full_w: 3000,
                full_h: 2000,
            },
        )
        .unwrap();
        assert!(buf.iter().all(|&s| s == v), "grey {v} changed");
    }
    for v in [0u16, 65535] {
        let mut buf = vec![v; 300 * 200 * 3];
        apply(
            &g,
            &mut buf,
            300,
            200,
            900,
            3,
            Window::whole(300 * 20, 200 * 20),
        )
        .unwrap();
        assert!(buf.iter().all(|&s| s == v), "grey {v} changed");
    }
}

#[test]
fn hostile_settings_and_samples_stay_finite() {
    assert!(
        Grain1::new(&GrainParams {
            amount: f64::NAN,
            ..params(400, 0.0, 0)
        })
        .is_none()
    );
    assert!(
        Grain1::new(&GrainParams {
            amount: 0.0,
            ..params(400, 0.0, 0)
        })
        .is_none()
    );
    assert!(
        Grain1::new(&GrainParams {
            amount: -5.0,
            ..params(400, 0.0, 0)
        })
        .is_none()
    );
    let wild = GrainParams {
        amount: f64::INFINITY,
        size: f64::NAN,
        roughness: f64::INFINITY,
        colour: f64::NAN,
        tone: f64::NEG_INFINITY,
        iso: 7,
        seed: u32::MAX,
    };
    let g = Grain1::new(&wild).unwrap();
    let samples = [
        f32::NAN,
        f32::INFINITY,
        f32::NEG_INFINITY,
        -1.0,
        2.0,
        1e30,
        -1e30,
        0.0,
        1.0,
        0.5,
        f32::MIN_POSITIVE,
    ];
    let (w, h) = (samples.len(), samples.len());
    let mut buf: Vec<f32> = (0..w * h * 3)
        .map(|i| samples[(i * 7 + i / 3) % samples.len()])
        .collect();
    let before = buf.clone();
    apply(
        &g,
        &mut buf,
        w,
        h,
        w * 3,
        3,
        Window {
            origin_x: 5,
            origin_y: 9,
            full_w: 1000,
            full_h: 800,
        },
    )
    .unwrap();
    for (px, was) in buf.chunks(3).zip(before.chunks(3)) {
        if was.iter().all(|v| v.is_finite()) {
            assert!(px.iter().all(|v| v.is_finite()), "{was:?} -> {px:?}");
        } else {
            assert_eq!(
                px.iter().map(|v| v.to_bits()).collect::<Vec<_>>(),
                was.iter().map(|v| v.to_bits()).collect::<Vec<_>>()
            );
        }
    }

    let mut b8 = vec![128u8; 40 * 4];
    let whole = Window::whole(10, 4);
    assert_eq!(
        apply(&g, &mut b8, 10, 4, 20, 2, whole),
        Err(ApplyError::Channels)
    );
    assert_eq!(
        apply(&g, &mut b8, 10, 4, 29, 3, whole),
        Err(ApplyError::Stride)
    );
    assert_eq!(
        apply(&g, &mut b8, 10, 5, 40, 4, Window::whole(10, 5)),
        Err(ApplyError::BufferTooShort)
    );
    assert_eq!(
        apply(
            &g,
            &mut b8,
            10,
            4,
            40,
            4,
            Window {
                origin_x: 1,
                ..whole
            }
        ),
        Err(ApplyError::OutsideFrame)
    );
    assert_eq!(
        apply(
            &g,
            &mut b8,
            10,
            4,
            40,
            4,
            Window {
                origin_y: usize::MAX,
                ..whole
            }
        ),
        Err(ApplyError::OutsideFrame)
    );
    assert_eq!(
        apply(&g, &mut b8, usize::MAX, 4, 40, 4, whole),
        Err(ApplyError::Stride)
    );
    assert_eq!(apply(&g, &mut b8, 0, 0, 0, 4, whole), Ok(()));
    apply(&g, &mut b8, 10, 4, 40, 4, whole).unwrap();
    assert!(
        b8.iter().all(|&v| v == 128),
        "a 10 px frame is too small for grain"
    );
}

fn srgb_linear(v: f64) -> f64 {
    if v <= 0.040_45 {
        v / 12.92
    } else {
        ((v + 0.055) / 1.055).powf(2.4)
    }
}

/// The table's strength (8-bit levels) of `iso` at Amount 100 and encoded grey `v`, worked out from the published
/// numbers alone: the level's strength and shape knot, Classic Grain's print weight `lift(v)·(1 − linear(v))`.
fn table_levels(strength: f64, knot: f64, v: f64) -> f64 {
    let lift = |v: f64| if v <= 0.040_45 { v } else { (v + 0.055) / 2.4 };
    let weight = |v: f64| lift(v) * (1.0 - srgb_linear(v));
    strength * knot * weight(v) / weight(128.0 / 255.0)
}

#[test]
fn iso_strength_matches_the_table_and_rises_with_iso() {
    let mut last = [0.0f64; 3];
    for level in ISO_LEVELS {
        let g = Grain1::new(&params(level.iso, 0.0, 11)).unwrap();
        let mut row = [0.0f64; 3];
        for (i, &grey) in SHAPE_GREYS.iter().enumerate() {
            let [d, _, _] = grey_deltas(&g, grey, 768, 768, (2000, 1000), REF);
            let measured = std(&d) * 255.0;
            let want = table_levels(level.strength, level.shape[i], grey as f64);
            eprintln!(
                "ISO {} grey {:.0}: measured {measured:.2}, table {want:.2}",
                level.iso,
                grey * 255.0
            );
            assert!(
                (measured / want - 1.0).abs() < 0.05,
                "ISO {} grey {grey}: {measured} vs {want}",
                level.iso
            );
            assert!(
                measured > last[i],
                "ISO {} is not stronger than the level below at grey {grey}",
                level.iso
            );
            row[i] = measured;
        }
        last = row;
    }
}

#[test]
fn same_seed_same_field_other_seed_decorrelated() {
    let a = Grain1::new(&params(400, 30.0, 5)).unwrap();
    let a2 = Grain1::new(&params(400, 30.0, 5)).unwrap();
    let b = Grain1::new(&params(400, 30.0, 6)).unwrap();
    let at = (1500, 900);
    let [da, ..] = grey_deltas(&a, 0.4, 512, 512, at, REF);
    let [da2, ..] = grey_deltas(&a2, 0.4, 512, 512, at, REF);
    let [db, ..] = grey_deltas(&b, 0.4, 512, 512, at, REF);
    assert_eq!(da, da2);
    let k = corr(&da, &db);
    assert!(k.abs() <= 0.05, "seed correlation {k}");
}

/// A fixed synthetic picture: gradients and a few edges in every channel.
fn picture<T>(
    w: usize,
    h: usize,
    channels: usize,
    max: u32,
    stride_pad: usize,
    to: impl Fn(u32) -> T,
) -> (Vec<T>, usize) {
    let stride = w * channels + stride_pad;
    let mut out = Vec::with_capacity(stride * h);
    for y in 0..h {
        for x in 0..w {
            for c in 0..channels {
                let v = (x as u32 * 7919
                    + y as u32 * 6151
                    + c as u32 * 104_729
                    + ((x / 37 + y / 23) as u32 & 1) * 9973)
                    % (max + 1);
                out.push(to(v));
            }
        }
        for _ in 0..stride_pad {
            out.push(to(max / 2));
        }
    }
    (out, stride)
}

/// Rows `y0..y0 + h`, columns `x0..x0 + w` of `buf` (rows `stride` apart), packed.
fn cut<T: Copy>(
    buf: &[T],
    stride: usize,
    channels: usize,
    (x0, y0, w, h): (usize, usize, usize, usize),
) -> Vec<T> {
    (y0..y0 + h)
        .flat_map(|y| {
            buf[y * stride + x0 * channels..y * stride + (x0 + w) * channels]
                .iter()
                .copied()
        })
        .collect()
}

fn seams<T: super::apply::Sample + PartialEq + std::fmt::Debug + Into<f64>>(
    max: u32,
    to: impl Fn(u32) -> T,
) {
    let (fw, fh, ch) = (1501, 1001, 4);
    let g = Grain1::new(&GrainParams {
        amount: 80.0,
        colour: 40.0,
        tone: 30.0,
        ..params(800, 0.0, 7)
    })
    .unwrap();
    let (original, stride) = picture(fw, fh, ch, max, 8, &to);
    let mut whole = original.clone();
    apply(&g, &mut whole, fw, fh, stride, ch, Window::whole(fw, fh)).unwrap();
    assert!(whole != original);

    let bounds = [0, 97, 225, 353, 640, 641, 1001];
    for pair in bounds.windows(2) {
        let (y0, y1) = (pair[0], pair[1]);
        let mut strip = original[y0 * stride..y1 * stride].to_vec();
        apply(
            &g,
            &mut strip,
            fw,
            y1 - y0,
            stride,
            ch,
            Window {
                origin_x: 0,
                origin_y: y0,
                full_w: fw,
                full_h: fh,
            },
        )
        .unwrap();
        assert!(strip == whole[y0 * stride..y1 * stride], "strip {y0}..{y1}");
    }
    for rect in [
        (333, 217, 401, 299),
        (1, 1, 1499, 999),
        (1500, 1000, 1, 1),
        (777, 3, 13, 997),
        (0, 999, 1501, 2),
    ] {
        let (x0, y0, w, h) = rect;
        let mut part = cut(&original, stride, ch, rect);
        apply(
            &g,
            &mut part,
            w,
            h,
            w * ch,
            ch,
            Window {
                origin_x: x0,
                origin_y: y0,
                full_w: fw,
                full_h: fh,
            },
        )
        .unwrap();
        let want = cut(&whole, stride, ch, rect);
        let diff = part
            .iter()
            .zip(&want)
            .map(|(&a, &b)| (a.into() - b.into()).abs())
            .fold(0.0, f64::max);
        assert_eq!(diff, 0.0, "window {rect:?}");
    }
}

#[test]
fn whole_strips_and_windows_match_8_bit() {
    seams(255, |v| v as u8);
}

#[test]
fn whole_strips_and_windows_match_16_bit() {
    seams(65535, |v| v as u16);
}

#[test]
fn smaller_render_is_the_downscaled_full_size_grain() {
    let g = Grain1::new(&params(800, 50.0, 21)).unwrap();
    let (ox, oy, n) = (1024, 768, 256);
    let full = grey_deltas(&g, 0.5, n, n, (ox, oy), REF);
    for k in [2, 4, 8] {
        let m = n / k;
        let small = grey_deltas(&g, 0.5, m, m, (ox / k, oy / k), (REF.0 / k, REF.1 / k));
        let mut worst = 0.0f64;
        for c in 0..3 {
            for y in 0..m {
                for x in 0..m {
                    let block: f64 = (0..k)
                        .flat_map(|j| (0..k).map(move |i| (y * k + j) * n + x * k + i))
                        .map(|i| full[c][i])
                        .sum::<f64>()
                        / (k * k) as f64;
                    worst = worst.max((small[c][y * m + x] - block).abs());
                }
            }
        }
        assert!(worst <= 1e-4, "1/{k}: {worst}");
    }
}

fn median_ms(mut run: impl FnMut()) -> f64 {
    let mut t: Vec<f64> = (0..5)
        .map(|_| {
            let s = Instant::now();
            run();
            s.elapsed().as_secs_f64() * 1e3
        })
        .collect();
    t.sort_by(f64::total_cmp);
    t[2]
}

#[test]
#[ignore = "bench: run in release"]
fn bench() {
    let t = Instant::now();
    let g = Grain1::new(&GrainParams {
        amount: 50.0,
        ..params(400, 0.0, 0xbe7c)
    })
    .unwrap();
    eprintln!(
        "GRAIN1 model v{GRAIN1_MODEL_VERSION}, tile draw (ISO 400, first use): {:.1} ms",
        t.elapsed().as_secs_f64() * 1e3
    );
    let gc = Grain1::new(&GrainParams {
        amount: 50.0,
        ..params(400, 50.0, 0xbe7c)
    })
    .unwrap();
    for (name, w, h) in [("24 MP", 6000, 4000), ("45 MP", 8256, 5504)] {
        let (mut buf, stride) = picture(w, h, 3, 65535, 0, |v| v as u16);
        for (label, grain) in [("Colour 0", &g), ("Colour 50", &gc)] {
            let ms =
                median_ms(|| apply(grain, &mut buf, w, h, stride, 3, Window::whole(w, h)).unwrap());
            eprintln!("{name} RGB16 {label}: {ms:.1} ms");
        }
    }
    for (name, w, h) in [
        ("fit loupe 2.5 MP", 1936, 1290),
        ("drag 2048 px", 2048, 1365),
    ] {
        let (mut buf, stride) = picture(w, h, 4, 255, 0, |v| v as u8);
        for (label, grain) in [("Colour 0", &g), ("Colour 50", &gc)] {
            let ms =
                median_ms(|| apply(grain, &mut buf, w, h, stride, 4, Window::whole(w, h)).unwrap());
            eprintln!("{name} RGBA8 {label}: {ms:.1} ms");
        }
    }
}
