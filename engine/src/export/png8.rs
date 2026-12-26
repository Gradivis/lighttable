//! LT-PNG-DITHER: an 8-bit PNG asked for with `dither` is rendered at 16 bits and
//! rounded to 8 here with triangular (TPDF) noise of one level either way, in place of the engine's 8 x 8 ordered
//! dither. Both keep the file itself free of bands; the ordered pattern averages away when the file is later
//! resized, and the bands come back, where this noise mostly survives a halving. The noise comes from a hash of the
//! pixel's place in the whole frame and its channel, so a strip export gets the same numbers as a whole one, and an
//! export made twice is the same file.

use lightcraft_engine::pipeline::{DeepImage, DeepSamples};
use lightcraft_raster::Rgba8;

/// A uniform 0..1 from `(x, y, channel, draw)`: a 32-bit integer hash (lowbias32), no state.
fn uniform(x: usize, y: usize, c: usize, draw: u32) -> f32 {
    let mut h = (x as u32).wrapping_mul(0x9E37_79B1)
        ^ (y as u32).wrapping_mul(0x85EB_CA77)
        ^ (c as u32).wrapping_mul(0xC2B2_AE3D)
        ^ draw.wrapping_mul(0x27D4_EB2F);
    h ^= h >> 16;
    h = h.wrapping_mul(0x7FEB_352D);
    h ^= h >> 15;
    h = h.wrapping_mul(0x846C_A68B);
    h ^= h >> 16;
    (h >> 8) as f32 / (1u32 << 24) as f32
}

/// The 16-bit render `img` as opaque 8-bit RGBA, each sample rounded once with TPDF noise.
pub(crate) fn dithered(img: &DeepImage) -> Result<Rgba8, String> {
    let DeepSamples::U16(samples) = &img.samples else {
        return Err("a dithered PNG is made from a 16-bit render".into());
    };
    let (w, h) = (img.width, img.height);
    if samples.len() < w * h * 3 {
        return Err("the render has no picture to encode".into());
    }
    let data = samples
        .as_chunks::<3>()
        .0
        .iter()
        .take(w * h)
        .enumerate()
        .map(|(i, px)| {
            let (x, y) = (i % w, i / w);
            let q = |c: usize| {
                let noise = uniform(x, y, c, 0) - uniform(x, y, c, 1);
                (px[c] as f32 * (255.0 / 65_535.0) + 0.5 + noise)
                    .floor()
                    .clamp(0.0, 255.0) as u8
            };
            [q(0), q(1), q(2), 255]
        })
        .collect();
    Ok(Rgba8 {
        width: w,
        height: h,
        data,
    })
}
