//! Q1c: every 8-bit JPEG `app.export` makes is encoded here, from a 16-bit render.
//!
//! JPEG stores YCbCr, so an 8-bit RGB picture is converted and rounded a second time inside the encoder. That second
//! rounding is what bands dark saturated reds and purples even at quality 100, and the encoder's quantisation then
//! removes the engine's RGB dither below 100. Here the 16-bit samples are converted to YCbCr in floating point (BT.601,
//! full range, as JFIF defines it), each channel gets the engine's own 8 x 8 Bayer dither (offset per channel, at
//! absolute pixel coordinates, so a strip export gets the same numbers as a whole one) and is rounded once, and the
//! result goes to `jpeg-encoder` as YCbCr at 4:4:4. The APP segments are the engine's own, in its order: JFIF with the
//! density, EXIF, XMP, then the ICC profile.

use jpeg_encoder::{ColorType, Density, Encoder, SamplingFactor};
use lightcraft_engine::export::{ExportOptions, named_space};
use lightcraft_engine::pipeline::{DeepImage, DeepSamples, OutputSpace};
use lightcraft_meta::Metadata;

/// The engine's ordered dither table (`pipeline/src/finish.rs`).
const BAYER: [[u8; 8]; 8] = [
    [0, 32, 8, 40, 2, 34, 10, 42],
    [48, 16, 56, 24, 50, 18, 58, 26],
    [12, 44, 4, 36, 14, 46, 6, 38],
    [60, 28, 52, 20, 62, 30, 54, 22],
    [3, 35, 11, 43, 1, 33, 9, 41],
    [51, 19, 59, 27, 49, 17, 57, 25],
    [15, 47, 7, 39, 13, 45, 5, 37],
    [63, 31, 55, 23, 61, 29, 53, 21],
];

/// Where each channel's copy of the table starts (rows, columns): shifted so Y, Cb and Cr never step together, as
/// measured beforehand (rolled by 3c, 5c).
const SHIFT: [(usize, usize); 3] = [(0, 0), (3, 5), (6, 2)];

/// The threshold offset (0..1) of channel `c` at pixel `(x, y)`.
fn offset(c: usize, x: usize, y: usize) -> f32 {
    let (dy, dx) = SHIFT[c];
    (BAYER[(y + 8 - dy) % 8][(x + 8 - dx) % 8] as f32 + 0.5) / 64.0
}

/// `samples` (16-bit RGB, `w x h`) as dithered 8-bit YCbCr. One thread (no priority inversion): about 80 ms for a 22 MP
/// frame, against some 250 ms for the encoder.
pub(crate) fn ycbcr_dithered(samples: &[u16], w: usize, h: usize) -> Vec<u8> {
    let mut out = vec![0u8; w * h * 3];
    for (i, px) in out.as_chunks_mut::<3>().0.iter_mut().enumerate() {
        let (x, y) = (i % w, i / w);
        let s = &samples[i * 3..i * 3 + 3];
        let [r, g, b] = [0, 1, 2].map(|c| s[c] as f32 * (255.0 / 65_535.0));
        let ycc = [
            0.299 * r + 0.587 * g + 0.114 * b,
            -0.168_736 * r - 0.331_264 * g + 0.5 * b + 128.0,
            0.5 * r - 0.418_688 * g - 0.081_312 * b + 128.0,
        ];
        for c in 0..3 {
            px[c] = (ycc[c] + offset(c, x, y)).floor().clamp(0.0, 255.0) as u8;
        }
    }
    out
}

/// The 16-bit render `img` as an 8-bit JPEG at `o.quality`, 4:4:4, with `meta` and the render's colour space's profile.
pub(crate) fn encode(
    img: &DeepImage,
    o: &ExportOptions,
    meta: Option<&Metadata>,
) -> Result<Vec<u8>, String> {
    let DeepSamples::U16(samples) = &img.samples else {
        return Err("a JPEG is made from a 16-bit render".into());
    };
    let (w, h) = (img.width, img.height);
    let (Ok(w16), Ok(h16)) = (u16::try_from(w), u16::try_from(h)) else {
        return Err("JPEG dimensions are limited to 65535".into());
    };
    if w == 0 || h == 0 || samples.len() < w * h * 3 {
        return Err("the render has no picture to encode".into());
    }
    let ycc = ycbcr_dithered(samples, w, h);
    let mut out = Vec::with_capacity(w * h);
    let mut e = Encoder::new(&mut out, o.quality.clamp(1, 100));
    e.set_sampling_factor(SamplingFactor::R_4_4_4);
    e.set_density(match o.ppi {
        0 => Density::None,
        p => Density::Inch { x: p, y: p },
    });
    let bad = |what: &str, e: jpeg_encoder::EncodingError| {
        format!("the {what} could not be written: {e}")
    };
    if let Some(m) = meta {
        let exif = [&b"Exif\0\0"[..], &lightcraft_meta::write_exif(m)].concat();
        e.add_app_segment(1, &exif).map_err(|e| bad("EXIF", e))?;
        let xmp = [
            &b"http://ns.adobe.com/xap/1.0/\0"[..],
            lightcraft_meta::write_xmp(m, None).as_bytes(),
        ]
        .concat();
        e.add_app_segment(1, &xmp).map_err(|e| bad("XMP", e))?;
    }
    e.add_icc_profile(&profile(img.space))
        .map_err(|e| bad("colour profile", e))?;
    e.encode(&ycc, w16, h16, ColorType::Ycbcr)
        .map_err(|e| bad("JPEG", e))?;
    Ok(out)
}

/// The ICC profile the engine embeds for `space`.
pub(crate) fn profile(space: OutputSpace) -> Vec<u8> {
    lightcraft_codecs::icc::write_named(named_space(space))
}

/// A 16-bit RGB (or RGBA, alpha dropped) TIFF's samples, `w x h`, or why not.
pub(crate) fn read_tiff16(bytes: &[u8], space: OutputSpace) -> Result<DeepImage, String> {
    use tiff::ColorType as Tc;
    use tiff::decoder::{Decoder, DecodingResult, Limits};
    let bad = |e: tiff::TiffError| format!("the 16-bit picture could not be read: {e}");
    let mut d = Decoder::new(std::io::Cursor::new(bytes))
        .map_err(bad)?
        .with_limits(Limits::unlimited());
    let (w, h) = d.dimensions().map_err(bad)?;
    let channels = match d.colortype().map_err(bad)? {
        Tc::RGB(16) => 3,
        Tc::RGBA(16) => 4,
        other => {
            return Err(format!(
                "the picture to encode is not 16-bit RGB ({other:?})"
            ));
        }
    };
    let DecodingResult::U16(v) = d.read_image().map_err(bad)? else {
        return Err("the picture to encode is not 16-bit".into());
    };
    let (w, h) = (w as usize, h as usize);
    if v.len() < w * h * channels {
        return Err("the 16-bit picture is short".into());
    }
    let samples = if channels == 3 {
        v
    } else {
        v.as_chunks::<4>()
            .0
            .iter()
            .flat_map(|p| [p[0], p[1], p[2]])
            .collect()
    };
    Ok(DeepImage {
        width: w,
        height: h,
        space,
        samples: DeepSamples::U16(samples),
    })
}
