//! GRAIN1 Film Grain kernel: dye-layer grain read from upstream's crystal tile.
//!
//! No FFI and no LightTable types here: only upstream's public crystal API (`CrystalTile`, `CrystalLook`,
//! `CrystalTile::row_field`, `lift`).
//!
//! - **Fields.** One tile per (Size, Roughness, seed), read at four fixed offsets: a shared field `S` and one per
//!   channel `L_r`, `L_g`, `L_b`. Each is a box mean of unit variance at a 6000 px render, independent of the others.
//! - **Colour.** `n_c = sqrt(1 − ρ)·S + sqrt(ρ)·L_c`, `ρ = Colour/100`: Colour 0 is exactly monochrome.
//! - **Response.** `Δ_c = k·n_c·w(Y)·shape(Y)·tone(Y)·lift(e_c)` on display-encoded values, `w(Y) = 1 − linear(Y)`:
//!   the print weight of upstream's Classic Grain, so grain fades to zero at black and white and keeps hue. `shape`
//!   is the ISO level's strength by tone, `tone` the Tone control's tilt.
//! - **ISO levels.** Parameter sets that look like that film speed: larger, rougher, stronger grain as ISO rises.

use std::sync::{Arc, Mutex};

use lightcraft_engine::pipeline::crystal::{CrystalLook, CrystalTile, TILE_PER_LONG, lift};

/// Bumped when the look changes for the same settings (including an upstream pin that changes `crystal.rs`).
// (read by the tests now; by the sidecar and goldens from G1c)
#[cfg_attr(not(test), allow(dead_code))]
pub const GRAIN1_MODEL_VERSION: u32 = 1;

/// A footprint this large (tile pixels: a render 24 px long or less) gets no grain, as in Classic Grain.
const MAX_FOOTPRINT: f32 = 500.0;
/// Encoded grey at which an ISO level's strength is specified (128 of 255).
const MID_GREY: f32 = 128.0 / 255.0;
/// Encoded greys of the shadow, mid and highlight knots of an ISO level's tone shape (20, 128, 245 of 255).
pub const SHAPE_GREYS: [f32; 3] = [20.0 / 255.0, MID_GREY, 245.0 / 255.0];
/// Where the four fields are read in the tile (tile pixels): `S`, then red, green, blue. At least 128 tile pixels
/// (64 reference pixels) apart on both axes, far beyond the widest crystal, so the fields are independent.
const OFFSETS: [(f32, f32); 4] = [(0.0, 0.0), (331.0, 157.0), (577.0, 409.0), (173.0, 719.0)];
/// Tiles kept (a preview and an export of a couple of photos).
const CACHE: usize = 4;

/// One film speed: what its grain looks like at the controls' defaults.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct IsoLevel {
    pub iso: u32,
    /// Classic Grain's Size (0–100) the crystals are drawn at when the Size control is at its default (25).
    pub size: f64,
    /// Classic Grain's Roughness (0–100) at the Roughness control's default (50).
    pub roughness: f64,
    /// Strength at Amount 100: 8-bit levels (standard deviation) at mid grey on a 6000 px export.
    pub strength: f64,
    /// Strength by tone relative to mid grey, at [`SHAPE_GREYS`] (the middle knot is 1).
    pub shape: [f64; 3],
    /// The Colour control's default for this level.
    pub colour: f64,
}

/// The film-speed levels. Fine and smooth at 100, coarse, clumpy and strong at 3200; faster films keep more grain in
/// the shadows. Classic Grain at its defaults (50 / 25 / 50) is 8.55 levels, Size 25 at Roughness 50.
pub const ISO_LEVELS: [IsoLevel; 4] = [
    IsoLevel {
        iso: 100,
        size: 8.0,
        roughness: 30.0,
        strength: 6.0,
        shape: [0.85, 1.0, 0.80],
        colour: 0.0,
    },
    IsoLevel {
        iso: 400,
        size: 25.0,
        roughness: 50.0,
        strength: 10.0,
        shape: [1.00, 1.0, 0.85],
        colour: 0.0,
    },
    IsoLevel {
        iso: 800,
        size: 40.0,
        roughness: 62.0,
        strength: 14.0,
        shape: [1.15, 1.0, 0.85],
        colour: 0.0,
    },
    IsoLevel {
        iso: 3200,
        size: 65.0,
        roughness: 80.0,
        strength: 22.0,
        shape: [1.35, 1.0, 0.90],
        colour: 0.0,
    },
];

/// The level for `iso`, or ISO 400 for an unknown speed.
pub fn iso_level(iso: u32) -> IsoLevel {
    ISO_LEVELS
        .iter()
        .copied()
        .find(|l| l.iso == iso)
        .unwrap_or(ISO_LEVELS[1])
}

/// Film Grain's settings for one photo (the controls, 0–100 unless noted).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct GrainParams {
    /// 0 is off.
    pub amount: f64,
    /// 25 draws the ISO level's own crystal size; each step moves Classic Grain's Size by one.
    pub size: f64,
    /// 50 is the ISO level's own roughness; each step moves Classic Grain's Roughness by one.
    pub roughness: f64,
    pub colour: f64,
    /// −100 (more grain in the shadows) to +100 (more in the highlights).
    pub tone: f64,
    pub iso: u32,
    pub seed: u32,
}

impl Default for GrainParams {
    fn default() -> Self {
        GrainParams {
            amount: 0.0,
            size: 25.0,
            roughness: 50.0,
            colour: 0.0,
            tone: 0.0,
            iso: 400,
            seed: 0,
        }
    }
}

/// A control as a number in `lo..=hi`; `fallback` for NaN.
fn control(v: f64, lo: f64, hi: f64, fallback: f64) -> f64 {
    if v.is_nan() {
        fallback
    } else {
        v.clamp(lo, hi)
    }
}

/// sRGB encoded value to linear light.
#[inline]
fn linear(v: f32) -> f32 {
    if v <= 0.040_45 {
        v / 12.92
    } else {
        ((v + 0.055) / 1.055).powf(2.4)
    }
}

/// Print weight of an encoded luminance: zero at white, as Classic Grain's.
#[inline]
fn print_weight(y: f32) -> f32 {
    1.0 - linear(y)
}

/// Piecewise-linear interpolation through the three shape knots, constant outside them.
#[inline]
fn shape_at(shape: [f32; 3], y: f32) -> f32 {
    let [a, b, c] = SHAPE_GREYS;
    if y <= a {
        shape[0]
    } else if y <= b {
        shape[0] + (shape[1] - shape[0]) * (y - a) / (b - a)
    } else if y <= c {
        shape[1] + (shape[2] - shape[1]) * (y - b) / (c - b)
    } else {
        shape[2]
    }
}

type TileKey = (u64, u64, usize, u32);

static TILES: Mutex<Vec<(TileKey, Arc<CrystalTile>)>> = Mutex::new(Vec::new());

/// The tile of `look` and `seed`, from the cache or drawn (a few milliseconds, once per setting).
fn tile(look: CrystalLook, seed: u32) -> Option<Arc<CrystalTile>> {
    let key = (
        look.width.to_bits(),
        look.spread.to_bits(),
        look.layers,
        seed,
    );
    if let Ok(cache) = TILES.lock()
        && let Some((_, t)) = cache.iter().find(|(k, _)| *k == key)
    {
        return Some(t.clone());
    }
    let t = Arc::new(CrystalTile::new(look, seed)?);
    if let Ok(mut cache) = TILES.lock() {
        cache.retain(|(k, _)| *k != key);
        if cache.len() >= CACHE {
            cache.remove(0);
        }
        cache.push((key, t.clone()));
    }
    Some(t)
}

/// Film Grain ready to apply: the tile drawn and the controls turned into the model's numbers.
#[derive(Clone, Debug)]
pub struct Grain1 {
    tile: Arc<CrystalTile>,
    /// Encoded amplitude at unit field, unit tone weight and mid grey.
    k: f32,
    /// Weights of the shared and the per-channel field.
    shared: f32,
    own: f32,
    shape: [f32; 3],
    /// Tone tilt: the weight is `1 + tilt·(2Y − 1)`.
    tilt: f32,
}

/// The four fields of one row of pixels: shared, red, green, blue (the last three empty at Colour 0).
#[derive(Default)]
pub struct RowFields {
    pub s: Vec<f32>,
    pub rgb: [Vec<f32>; 3],
}

impl Grain1 {
    /// Film Grain for `p`, or `None` when it adds nothing (Amount 0, or a setting with no grain).
    pub fn new(p: &GrainParams) -> Option<Grain1> {
        let level = iso_level(p.iso);
        let amount = control(p.amount, 0.0, 100.0, 0.0);
        let levels = amount / 100.0 * level.strength;
        if levels <= 0.0 {
            return None;
        }
        let size = control(
            level.size + control(p.size, 0.0, 100.0, 25.0) - 25.0,
            0.0,
            100.0,
            level.size,
        );
        let roughness = control(
            level.roughness + control(p.roughness, 0.0, 100.0, 50.0) - 50.0,
            0.0,
            100.0,
            50.0,
        );
        let rho = control(p.colour, 0.0, 100.0, level.colour) / 100.0;
        let tile = tile(CrystalLook::new(size, roughness), p.seed)?;
        let shape = level.shape.map(|v| v as f32);
        let mid = lift(MID_GREY) * print_weight(MID_GREY);
        Some(Grain1 {
            tile,
            k: (levels / 255.0) as f32 / mid,
            shared: (1.0 - rho).sqrt() as f32,
            own: rho.sqrt() as f32,
            shape,
            tilt: (control(p.tone, -100.0, 100.0, 0.0) / 200.0) as f32,
        })
    }

    /// Whether the per-channel fields are read (Colour above 0).
    pub fn coloured(&self) -> bool {
        self.own > 0.0
    }

    /// An output pixel's side in tile pixels for a frame `long_edge` pixels long, or `None` when a render that small
    /// gets no grain.
    pub fn footprint(long_edge: usize) -> Option<f32> {
        let foot = (TILE_PER_LONG / long_edge as f64) as f32;
        (long_edge > 0 && foot.is_finite() && foot < MAX_FOOTPRINT).then_some(foot)
    }

    /// The fields of the first `n` pixels of frame row `row`, for pixels `foot` tile pixels wide. A pure function of
    /// (`row`, column, `foot`): every window of a frame reads its columns from a row started at column 0, so a strip
    /// or a region gets exactly the whole render's grain.
    pub fn row_fields(&self, row: usize, n: usize, foot: f32, out: &mut RowFields) {
        let y = (row as f32 + 0.5) * foot;
        let x = 0.5 * foot;
        let read = |i: usize, v: &mut Vec<f32>| {
            v.resize(n, 0.0);
            let (ox, oy) = OFFSETS[i];
            self.tile.row_field(x + ox, y + oy, foot, foot, true, v);
        };
        read(0, &mut out.s);
        if self.coloured() {
            for (c, v) in out.rgb.iter_mut().enumerate() {
                read(c + 1, v);
            }
        }
    }

    /// Display-encoded colour `e` with grain, from the pixel's shared field `s` and per-channel fields `l` (ignored at
    /// Colour 0). A pixel that isn't finite is returned unchanged.
    #[inline]
    pub fn apply(&self, e: [f32; 3], s: f32, l: [f32; 3]) -> [f32; 3] {
        if !e.iter().all(|v| v.is_finite()) {
            return e;
        }
        let y = (0.2126 * e[0] + 0.7152 * e[1] + 0.0722 * e[2]).clamp(0.0, 1.0);
        let weight = self.k
            * print_weight(y)
            * shape_at(self.shape, y)
            * (1.0 + self.tilt * (2.0 * y - 1.0));
        let shared = self.shared * s;
        let mut out = e;
        for c in 0..3 {
            let n = if self.coloured() {
                shared + self.own * l[c]
            } else {
                shared
            };
            let d = weight * n * lift(e[c]);
            if d.is_finite() {
                out[c] = e[c] + d;
            }
        }
        out
    }
}
