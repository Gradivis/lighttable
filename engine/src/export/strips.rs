//! Strip export: a large export rendered as full-width horizontal strips
//! through the engine's own windowed render (`RenderRequest::window`), so a 24 MP photo with heavy edits never holds
//! the whole frame's working planes at once. Each strip is rendered with `halo_for` rows of context above and below
//! and cut back; the source is decoded once and handed to every later strip. The strips' rows are gathered into one
//! output picture (4 bytes a pixel at 8 bits, 6 at 16) and encoded as a whole render is: by the engine's own encoders, an
//! 8-bit JPEG (rendered at 16 bits) by `super::jpeg`.
//!
//! Windows start on multiples of `ALIGN` rows (counting from where the engine's own window starts, which it grows for
//! the joint colour noise reduction: `grown_for`): the engine's box blurs re-prime their running sums every 32 rows
//! from the top of what they are given, so only a window on that grid adds the same floats in the same order.
//!
//! Not every edit comes out bit for bit. Measured against the whole render (`strips_tests`; 24 MP and 1.5 MP):
//! - identical: no edits, the light and colour sliders and curves, texture, sharpening and distortion;
//! - noise reduction, vignette and grain, crop and straighten: identical at 16 bits; at 8 bits about 100 to 180 of some
//!   4.7 million samples (1.5 MP) are 1 level off, where a value sits on a rounding edge;
//! - dehaze, within 1 level in 8 bits: a window takes the whole frame's airlight from the engine's own small render of
//!   the frame (its windowed render does this itself; there is no way to hand it the full-size render's value);
//! - clarity and highlights and shadows, within 1 and 2 levels in 8 bits at 24 MP, 3 on a small frame: the engine's
//!   fast guided filter blurs a copy shrunk up to 16 times, whose 32-row bands are 512 rows of the frame, so a window
//!   matches the whole frame's float rounding only some 3000 rows below its top; and the highlights and shadows base
//!   shrinks by 3 as well, whose cells line up with the frame's only when its height is a multiple of 3. Neither can be
//!   made to match without changing the engine.

use lightcraft_engine::RenderJob;
use lightcraft_engine::develop::DevelopSettings;
use lightcraft_engine::export::{ExportOptions, encode_with_metadata};
use lightcraft_engine::media::SourceRef;
use lightcraft_engine::pipeline::local::{
    BASE_COARSE_STEP, detail_scale, guided_fast_step, joint_colour_nr, nr_params, nrc_params,
    plane_sigmas,
};
use lightcraft_engine::pipeline::{DeepImage, DeepSamples, OutputDepth, PixelWindow, Quality};
use lightcraft_meta::Metadata;

use crate::grain1::apply::Window;
use crate::grain1::model::Grain1;

/// Window starts snap to this many rows (see the module notes).
pub(crate) const ALIGN: usize = 32;

/// Rows of context a strip needs above and below so that every neighbourhood the settings `s` read at `ppl` output
/// pixels per source long edge (an original `native_long` pixels long) lies inside its window: a three-box blur of
/// sigma reaches about 3 sigma, a guided filter blurs twice, and a fast one also shrinks and enlarges by its step. A
/// full-size blur also gets its three passes' 32-row bands, past which the running sums' rounding matches the whole
/// frame's again; a fast guided filter's shrunk bands are 16 times as tall, so it gets its reach only.
pub(crate) fn halo_for(s: &DevelopSettings, ppl: f64, native_long: usize) -> usize {
    const BANDS: usize = 3 * 32;
    let reach = |sigma: f32| (3.0 * sigma).ceil() as usize + 3;
    let blur = |sigma: f32| reach(sigma) + BANDS;
    let guided_fast = |sigma: f32| match guided_fast_step(sigma) {
        1 => 2 * blur(sigma),
        step => 2 * reach(sigma) + 4 * step,
    };
    // `lr_tone` false: on Apple ProRAW a windowed render reads its tone base from the whole frame (`frame_context`).
    let p = plane_sigmas(s, ppl, native_long as f64, Quality::Full, false);
    let base = p.base.map_or(0, |sg| {
        guided_fast(sg) + (BASE_COARSE_STEP + 1) * p.base_detail + BASE_COARSE_STEP
    });
    let nr = nr_params(s, detail_scale(ppl, native_long))
        .0
        .map_or(0, |n| 2 * blur(n.sigma));
    let reach = [
        base,
        p.clarity.map_or(0, guided_fast),
        p.texture.map_or(0, blur),
        p.sharpen.map_or(0, blur),
        p.dark.map_or(0, blur),
        p.chroma.map_or(0, blur),
        nr,
    ]
    .into_iter()
    .max()
    .unwrap_or(0);
    // (a few rows more for the resampling of the source, rounded up to whole cells)
    (reach + 8).next_multiple_of(ALIGN)
}

/// Rows the engine adds above a window by itself for `s` (the joint colour noise reduction's reach, as its windowed
/// render grows the window it is given: `pipeline::plan`).
pub(crate) fn grown_for(s: &DevelopSettings, ppl: f64, native_long: usize) -> usize {
    if !joint_colour_nr(s) {
        return 0;
    }
    nrc_params(s, detail_scale(ppl, native_long))
        .and_then(|p| p.passes.last().map(|p| (6.0 * p.sigma).ceil() as usize + 4))
        .unwrap_or(0)
}

/// One strip: output rows `y .. y + rows`, rendered from window rows `wy .. wy + wh`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Strip {
    pub y: usize,
    pub rows: usize,
    pub wy: usize,
    pub wh: usize,
}

/// The strips covering `h` rows, each at most `rows` tall, with `halo` rows of context; a window's start snaps down to
/// `ALIGN` and its end up to `ALIGN` or the frame's last row.
///
/// `grown`: rows the engine itself adds above a window it is given (`grown_for`); the start is snapped so that the
/// window the engine works on starts on a multiple of `ALIGN`.
pub(crate) fn plan(h: usize, rows: usize, halo: usize, grown: usize) -> Vec<Strip> {
    let rows = rows.max(1);
    let mut out = Vec::new();
    let mut y = 0;
    while y < h {
        let n = rows.min(h - y);
        let top = y.saturating_sub(halo);
        let wy = match top.checked_sub(grown) {
            Some(above) => above / ALIGN * ALIGN + grown,
            // (the engine's own window then starts at the frame's top)
            None => top / ALIGN * ALIGN,
        };
        let end = (y + n + halo).div_ceil(ALIGN).saturating_mul(ALIGN).min(h);
        out.push(Strip {
            y,
            rows: n,
            wy,
            wh: end - wy,
        });
        y += n;
    }
    out
}

/// What a strip export made: the encoded file, and why the GPU fell back to the CPU, if it did for any strip.
pub(crate) struct Encoded {
    pub bytes: Vec<u8>,
    pub gpu_fallback: Option<String>,
}

/// Renders `job` (the export job of a `w x h` frame) strip by strip and encodes it under `opts` with `meta`.
pub(crate) fn export(
    mut job: RenderJob,
    (w, h): (usize, usize),
    strips: &[Strip],
    opts: &ExportOptions,
    meta: Option<&Metadata>,
    grain: Option<&Grain1>,
    dither: bool,
) -> Result<Encoded, String> {
    let deep = job.request.depth != OutputDepth::U8;
    let mut fallback = None;
    let mut image = None;
    let mut samples = None;
    for s in strips {
        let mut strip = job.clone();
        strip.request.window = Some(PixelWindow {
            x: 0,
            y: s.wy,
            w,
            h: s.wh,
        });
        let result = strip.run();
        if let Some(loaded) = result.loaded {
            // Decoded once: every later strip reads the same picture.
            job.source = SourceRef::Loaded(Box::new(loaded));
        }
        fallback = fallback.or(result.gpu_fallback);
        let mut r = result.rendered?;
        if (r.image.width, r.image.height) != (w, s.wh) {
            return Err(format!(
                "a strip came back {} x {}, not {w} x {}",
                r.image.width, r.image.height, s.wh
            ));
        }
        let top = s.y - s.wy;
        if deep {
            let mut d = r
                .deep
                .as_ref()
                .ok_or("a strip came back without its high-bit-depth samples")?
                .crop(0, top, w, s.rows);
            super::add_grain_deep(grain, &mut d, s.y, (w, h))?;
            let all = samples.get_or_insert_with(|| DeepImage {
                width: w,
                height: 0,
                space: d.space,
                samples: match d.samples {
                    DeepSamples::U16(_) => DeepSamples::U16(Vec::with_capacity(w * h * 3)),
                    DeepSamples::F32(_) => DeepSamples::F32(Vec::with_capacity(w * h * 3)),
                },
            });
            match (&mut all.samples, d.samples) {
                (DeepSamples::U16(a), DeepSamples::U16(b)) => a.extend_from_slice(&b),
                (DeepSamples::F32(a), DeepSamples::F32(b)) => a.extend_from_slice(&b),
                _ => return Err("strips came back with different sample formats".into()),
            }
            all.height += s.rows;
        } else {
            let rows = &mut r.image.data[top * w..(top + s.rows) * w];
            let win = Window {
                origin_x: 0,
                origin_y: s.y,
                full_w: w,
                full_h: h,
            };
            crate::film_grain::add(grain, rows.as_flattened_mut(), (w, s.rows), 4, win)?;
            match &mut image {
                None => {
                    let mut first = r.image.crop(0, top, w, s.rows);
                    first.data.reserve_exact(w * h - first.data.len());
                    image = Some(first);
                }
                Some(all) => {
                    all.data.extend_from_slice(rows);
                    all.height += s.rows;
                }
            }
        }
    }
    let bytes = match (image, samples) {
        (Some(img), _) if img.height == h => encode_with_metadata(&img, opts, meta)?,
        (_, Some(d)) if d.height == h => super::encode_deep_render(&d, opts, dither, meta)?,
        _ => return Err("the strips did not cover the frame".into()),
    };
    Ok(Encoded {
        bytes,
        gpu_fallback: fallback,
    })
}
