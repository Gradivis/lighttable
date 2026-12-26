//! GRAIN1: Film Grain on a buffer of display-encoded samples (8-bit, 16-bit or float), which may be a window of a
//! larger output frame (a strip or a loupe region). The grain is anchored to the whole frame, so any window gets
//! exactly the whole render's grain.

use super::model::{Grain1, RowFields};

/// Where a buffer sits in its output frame (pixels).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Window {
    pub origin_x: usize,
    pub origin_y: usize,
    pub full_w: usize,
    pub full_h: usize,
}

impl Window {
    /// A buffer that is the whole frame.
    pub fn whole(w: usize, h: usize) -> Window {
        Window {
            origin_x: 0,
            origin_y: 0,
            full_w: w,
            full_h: h,
        }
    }
}

/// A display-encoded sample.
pub trait Sample: Copy + Send + Sync {
    fn to_unit(self) -> f32;
    fn from_unit(v: f32) -> Self;
}

impl Sample for u8 {
    #[inline]
    fn to_unit(self) -> f32 {
        self as f32 / 255.0
    }
    #[inline]
    fn from_unit(v: f32) -> u8 {
        (v * 255.0).round().clamp(0.0, 255.0) as u8
    }
}

impl Sample for u16 {
    #[inline]
    fn to_unit(self) -> f32 {
        self as f32 / 65535.0
    }
    #[inline]
    fn from_unit(v: f32) -> u16 {
        (v * 65535.0).round().clamp(0.0, 65535.0) as u16
    }
}

/// Deep samples are kept as they are, outside 0–1 too.
impl Sample for f32 {
    #[inline]
    fn to_unit(self) -> f32 {
        self
    }
    #[inline]
    fn from_unit(v: f32) -> f32 {
        v
    }
}

/// Why a buffer couldn't take grain.
#[derive(Debug, PartialEq, Eq)]
pub enum ApplyError {
    Channels,
    Stride,
    BufferTooShort,
    OutsideFrame,
}

/// Below this many pixels the grain is added on the calling thread.
const PARALLEL_FROM: usize = 1 << 16;

/// Adds `grain` to `buf`: `h` rows of `w` pixels of `channels` (3, or 4 with alpha left alone) samples, rows `stride`
/// samples apart, at `win` in the output frame. A frame too small for grain is left unchanged.
pub fn apply<T: Sample>(
    grain: &Grain1,
    buf: &mut [T],
    w: usize,
    h: usize,
    stride: usize,
    channels: usize,
    win: Window,
) -> Result<(), ApplyError> {
    if channels != 3 && channels != 4 {
        return Err(ApplyError::Channels);
    }
    let row_len = w.checked_mul(channels).ok_or(ApplyError::Stride)?;
    if stride < row_len {
        return Err(ApplyError::Stride);
    }
    if w == 0 || h == 0 {
        return Ok(());
    }
    let need = (h - 1)
        .checked_mul(stride)
        .and_then(|v| v.checked_add(row_len))
        .ok_or(ApplyError::BufferTooShort)?;
    if buf.len() < need {
        return Err(ApplyError::BufferTooShort);
    }
    let fits = |o: usize, n: usize, full: usize| o.checked_add(n).is_some_and(|end| end <= full);
    if !fits(win.origin_x, w, win.full_w) || !fits(win.origin_y, h, win.full_h) {
        return Err(ApplyError::OutsideFrame);
    }
    let Some(foot) = Grain1::footprint(win.full_w.max(win.full_h)) else {
        return Ok(());
    };
    let buf = &mut buf[..need];
    let rows = |chunk: &mut [T], first: usize| {
        let mut fields = RowFields::default();
        for (r, row) in chunk.chunks_mut(stride).enumerate() {
            let x0 = win.origin_x;
            grain.row_fields(win.origin_y + first + r, x0 + w, foot, &mut fields);
            for (i, px) in row[..row_len].chunks_exact_mut(channels).enumerate() {
                let s = fields.s[x0 + i];
                let l = if grain.coloured() {
                    fields.rgb.each_ref().map(|v| v[x0 + i])
                } else {
                    [0.0; 3]
                };
                let e = grain.apply([px[0].to_unit(), px[1].to_unit(), px[2].to_unit()], s, l);
                for (o, v) in px.iter_mut().zip(e) {
                    *o = T::from_unit(v);
                }
            }
        }
    };
    let threads = std::thread::available_parallelism()
        .map_or(1, |n| n.get())
        .min(h);
    if threads <= 1 || w * h < PARALLEL_FROM {
        rows(buf, 0);
        return Ok(());
    }
    let per = h.div_ceil(threads);
    std::thread::scope(|scope| {
        for (i, chunk) in buf.chunks_mut(per * stride).enumerate() {
            let rows = &rows;
            scope.spawn(move || rows(chunk, i * per));
        }
    });
    Ok(())
}
