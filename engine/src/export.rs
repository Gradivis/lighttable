//! `app.export` (E1, S-T, SM1): one photo as a JPEG, PNG, TIFF or JPEG XL, written only as a
//! new file.
//!
//! The engine has no `app.export` command of its own; this is the wrapper's, over the engine's export library
//! (its export job, then the render and encode; RIM1: not `prepare_export`, whose Lanczos rings round highlights). Only `KEYS` are read; every other option is refused by name, so a
//! format, a sidecar, Apple Photos, a size limit or sharpening can't slip in. The write guard, checked here and again
//! in Swift (`EmbeddedFinalExporter`):
//! - the target is an absolute path to a new, visible file named for its format, in a folder that exists (no folder is
//!   made), outside every `protect` folder and the photo's own original's folder, not in a hidden folder or a
//!   Lightroom folder (S-T), and not a catalogued original or its sidecar (`original_guard`);
//! - the file is written as a hidden temp beside the target and given the target's name only if that name is free
//!   (`renamex_np` with `RENAME_EXCL`, so a file that appears meanwhile is never replaced); a taken name gets `-2`,
//!   `-3`, ...; nothing is ever overwritten or deleted;
//! - a failure after the temp exists names it (`leftover`) for Swift to move to the Trash; nothing else is touched;
//! - E1m: `hold: true` stops after the temp and names it (`temp`), so Swift can write the persona's credit into it
//!   before Swift itself gives it a free name the same way (`renamex_np` with `RENAME_EXCL`).
//! - EXPORT-HIDDEN: with `tempFolder` (a folder on the target's own volume) the temp is written there, not beside the
//!   target. iCloud Drive's File Provider takes a dot-named temp it catches in a synced folder as a hidden item and
//!   keeps that after the rename, setting UF_HIDDEN on the finished file (seen on 2026-12-09 in fileproviderd's log).
//!   A temp outside the synced folder is never seen; the finished file arrives there already named.
//!
//! Q1c: an 8-bit JPEG is rendered at 16 bits and encoded here (`jpeg`), dithered in YCbCr at 4:4:4, never by the
//! engine's own JPEG encoder. With `pixels` (a 16-bit TIFF the caller made from this photo's held 16-bit export, with
//! Neural Denoise mixed in or heals drawn) nothing is rendered: those pixels are encoded as the photo's JPEG, with its
//! metadata, so the file is one JPEG generation.
//!
//! G1b: the photo's Film Grain (film_grain.rs) is added last, to each strip at its rows of the output frame or to the
//! whole picture, before it is encoded. A whole export renders through its own job and encodes as a strip export does. A held export (`hold`) gets none
//! (Swift composites, then adds it with `lt_grain_apply`); the `pixels` re-encode adds it before encoding.
//!
//! With `strips: true`, an export past `STRIP_MIN_PIXELS` renders in strips (`strips`) so its working memory stays bounded; its file is written the same way. Without it, it renders whole.

use std::ffi::CString;
use std::io::{self, Write};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use lightcraft_engine::catalog::{PhotoId, Source};
use lightcraft_engine::export::{
    Conflict, ExportFormat, ExportOptions, OutputSpace, Resize, TiffCompression, encode_deep,
    encode_with_metadata, export_metadata, output_size,
};
use lightcraft_engine::pipeline::{DeepImage, DeepSamples, Downscale, OutputDepth};
use serde_json::{Value, json};

use crate::grain1::apply::Window;
use crate::grain1::model::Grain1;
use crate::{LtSession, MAX_REGION_FRAME_PIXELS, err, film_grain, ok};

#[cfg(test)]
mod dither_tests;
#[cfg(test)]
mod grain_tests;
mod jpeg;
#[cfg(test)]
mod jpeg_tests;
mod png8;
#[cfg(test)]
mod size_survey;
mod strips;
#[cfg(test)]
pub(crate) mod strips_tests;
#[cfg(test)]
mod tests;

/// Past this many output pixels an export asked for `strips` renders in strips (`strips`); a smaller one renders whole.
pub(crate) const STRIP_MIN_PIXELS: usize = 8 << 20;

/// The working memory a strip's window may take, and what the engine's render takes per window pixel at its heaviest
/// (measured with `strips_tests::peak`: about 100 bytes with every neighbourhood slider and noise reduction on). A
/// strip is never under `STRIP_MIN_ROWS`, however wide its context: past that, more strips cost more time than they
/// save memory.
const STRIP_BUDGET_BYTES: usize = 640 << 20;
const STRIP_BYTES_PER_PIXEL: usize = 100;
const STRIP_MIN_ROWS: usize = 512;

/// How an export renders: the whole frame (the default), or with `strips: true` strips once it is past
/// `STRIP_MIN_PIXELS`. Tests force a strip height.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Render {
    Auto,
    Whole,
    #[cfg_attr(not(test), allow(dead_code))] // (only the tests force one)
    Strips {
        rows: usize,
        halo: usize,
    },
}

/// The params `app.export` reads.
pub const KEYS: &[&str] = &[
    "id",
    "target",
    "format",
    "quality",
    "longEdge",
    "colorSpace",
    "bitDepth",
    "protect",
    "conflict",
    "removeLocation",
    "hold",
    "strips",
    "compression",
    "pixels",
    "tempFolder",
    "dither",
];

/// Options the engine has and LightTable does not offer, with why.
const REFUSED_KEYS: &[(&str, &str)] = &[
    (
        "addToPhotos",
        "LightTable never adds exports to Apple Photos",
    ),
    (
        "photosAlbum",
        "LightTable never adds exports to Apple Photos",
    ),
    ("limitKb", "a file size limit is not offered"),
    ("sharpen", "output sharpening is not offered"),
    ("sharpenAmount", "output sharpening is not offered"),
    ("path", "an export names one new file, `target`"),
    ("dir", "an export names one new file, `target`"),
    ("ids", "an export names one new file, `target`"),
    ("naming", "an export names one new file, `target`"),
    ("subfolder", "an export names one new file, `target`"),
    ("destinationMode", "an export names one new file, `target`"),
    ("startNumber", "an export names one new file, `target`"),
    ("metadata", "what metadata is written is not chosen here"),
    ("watermark", "watermarks are not offered"),
    ("dngCompression", "DNG is not exported"),
    (
        "tiffCompression",
        "a TIFF's compression is `compression`, none or lzw",
    ),
];

pub(crate) struct Request {
    id: PhotoId,
    target: String,
    options: ExportOptions,
    protect: Vec<PathBuf>,
    hold: bool,
    render: Render,
    /// Q1c: a 16-bit TIFF to encode as this photo's JPEG instead of rendering it.
    pixels: Option<PathBuf>,
    /// EXPORT-HIDDEN: where the temp is written when it is on the target's volume (`temp_for`).
    temp_folder: Option<PathBuf>,
    /// LT-PNG-DITHER: an 8-bit PNG rendered at 16 bits and rounded with `png8`'s noise, not the engine's ordered dither.
    pub(crate) dither: bool,
}

fn refused(msg: impl ToString) -> Value {
    err("refused", msg)
}

pub(crate) fn parse(p: &Value) -> Result<Request, Value> {
    let Some(obj) = p.as_object() else {
        return Err(refused("params must be an object"));
    };
    for k in obj.keys() {
        if let Some((_, why)) = REFUSED_KEYS.iter().find(|(r, _)| r == k) {
            return Err(refused(format!("`{k}`: {why}")));
        }
        if !KEYS.contains(&k.as_str()) {
            return Err(refused(format!(
                "`{k}` is not an export option LightTable uses"
            )));
        }
    }
    let id = p
        .get("id")
        .and_then(Value::as_u64)
        .map(PhotoId)
        .ok_or_else(|| refused("missing id"))?;
    let target = p
        .get("target")
        .and_then(Value::as_str)
        .ok_or_else(|| refused("missing target"))?
        .to_string();
    let format = match p.get("format").and_then(Value::as_str) {
        Some(f) if f.eq_ignore_ascii_case("jpeg") => ExportFormat::Jpeg,
        Some(f) if f.eq_ignore_ascii_case("png") => ExportFormat::Png,
        Some(f) if f.eq_ignore_ascii_case("tiff") || f.eq_ignore_ascii_case("tif") => {
            ExportFormat::Tiff
        }
        // SM1: lossy at `quality`, the engine's default effort, not progressive.
        Some(f) if f.eq_ignore_ascii_case("jxl") => ExportFormat::Jxl,
        Some(f) => {
            return Err(refused(format!(
                "`{f}` is not a format LightTable exports (JPEG, PNG, TIFF and JPEG XL only)"
            )));
        }
        None => return Err(refused("`format` must be jpeg, png, tiff or jxl")),
    };
    let quality = match p.get("quality") {
        None => 90,
        Some(v) => {
            v.as_u64()
                .filter(|q| (1..=100).contains(q))
                .ok_or_else(|| refused("`quality` must be an integer 1..100"))? as u8
        }
    };
    let resize = match p.get("longEdge") {
        None => None,
        Some(v) => match v.as_u64() {
            Some(0) => None,
            Some(px) if px <= 65_535 => Some(Resize::long_edge(px as u32)),
            _ => {
                return Err(refused(
                    "`longEdge` must be a whole number of pixels, 0 for full size",
                ));
            }
        },
    };
    let color_space = match p.get("colorSpace").map(Value::as_str) {
        None => OutputSpace::Srgb,
        Some(Some(s)) if s.eq_ignore_ascii_case("srgb") => OutputSpace::Srgb,
        Some(Some(s)) if s.eq_ignore_ascii_case("displayP3") => OutputSpace::DisplayP3,
        Some(Some(s)) if s.eq_ignore_ascii_case("adobeRgb") => OutputSpace::AdobeRgb,
        Some(_) => {
            return Err(refused("`colorSpace` must be srgb, displayP3 or adobeRgb"));
        }
    };
    let bit_depth = match (p.get("bitDepth").map(Value::as_u64), format) {
        (None, _) | (Some(Some(8)), _) => 8,
        (Some(Some(16)), ExportFormat::Png | ExportFormat::Tiff | ExportFormat::Jxl) => 16,
        _ => {
            return Err(refused(
                "`bitDepth` must be 8, or 16 for PNG, TIFF and JPEG XL",
            ));
        }
    };
    // TIFF only, and only none or LZW (the engine's own default, ZIP, is not offered). The engine adds its horizontal
    // predictor to LZW by itself; no predictor is chosen here.
    let tiff_compression = match (p.get("compression").map(Value::as_str), format) {
        (None, _) => TiffCompression::Lzw,
        (Some(Some(c)), ExportFormat::Tiff) if c.eq_ignore_ascii_case("lzw") => {
            TiffCompression::Lzw
        }
        (Some(Some(c)), ExportFormat::Tiff) if c.eq_ignore_ascii_case("none") => {
            TiffCompression::None
        }
        (Some(_), ExportFormat::Tiff) => {
            return Err(refused("`compression` must be none or lzw"));
        }
        (Some(_), _) => return Err(refused("`compression` is for TIFF only")),
    };
    match p.get("conflict").map(Value::as_str) {
        None => {}
        Some(Some(c)) if c.eq_ignore_ascii_case("unique") => {}
        Some(_) => {
            return Err(refused(
                "`conflict`: an export never replaces a file, a name that exists gets a number",
            ));
        }
    }
    // the decision (2026-11-22): an export never carries the location (GPS, sublocation, city, state, country);
    // keywords, title, caption and rating stay. On unless asked, and it can't be turned off.
    match p.get("removeLocation").map(Value::as_bool) {
        None | Some(Some(true)) => {}
        Some(_) => {
            return Err(refused(
                "`removeLocation`: an export never carries the location",
            ));
        }
    }
    let protect = match p.get("protect") {
        None => Vec::new(),
        Some(v) => v
            .as_array()
            .and_then(|a| {
                a.iter()
                    .map(|f| f.as_str().filter(|s| s.starts_with('/')).map(PathBuf::from))
                    .collect::<Option<Vec<_>>>()
            })
            .ok_or_else(|| refused("`protect` must be a list of absolute folder paths"))?,
    };
    // Strips only when the caller asks (LightTable Mobile, for its memory); the Mac renders whole, as before.
    let render = match p.get("strips") {
        None | Some(Value::Bool(false)) => Render::Whole,
        Some(Value::Bool(true)) => Render::Auto,
        Some(_) => return Err(refused("`strips` must be true or false")),
    };
    let hold = match p.get("hold") {
        None => false,
        Some(Value::Bool(b)) => *b,
        Some(_) => return Err(refused("`hold` must be true or false")),
    };
    let pixels = match (p.get("pixels"), format) {
        (None, _) => None,
        // (the engine's own held temp, whose hidden name ends in `.lt-export-...`: read as a TIFF or refused then)
        (Some(Value::String(path)), ExportFormat::Jpeg) if path.starts_with('/') => {
            Some(PathBuf::from(path))
        }
        (Some(_), ExportFormat::Jpeg) => {
            return Err(refused(
                "`pixels` must be the absolute path of a 16-bit TIFF",
            ));
        }
        (Some(_), _) => return Err(refused("`pixels` is for JPEG only")),
    };
    let dither = match (p.get("dither"), format, bit_depth) {
        (None, _, _) => false,
        (Some(Value::Bool(b)), ExportFormat::Png, 8) => *b,
        (Some(Value::Bool(_)), _, _) => {
            return Err(refused("`dither` is for an 8-bit PNG only"));
        }
        (Some(_), _, _) => return Err(refused("`dither` must be true or false")),
    };
    let temp_folder = match p.get("tempFolder") {
        None => None,
        Some(Value::String(path)) if path.starts_with('/') => Some(PathBuf::from(path)),
        Some(_) => {
            return Err(refused(
                "`tempFolder` must be the absolute path of a folder",
            ));
        }
    };
    let options = ExportOptions {
        format,
        quality,
        resize,
        color_space,
        bit_depth: Some(bit_depth),
        tiff_compression,
        remove_location: true,
        conflict: Conflict::Unique,
        ..ExportOptions::default()
    };
    Ok(Request {
        id,
        target,
        options,
        protect,
        hold,
        render,
        pixels,
        temp_folder,
        dither,
    })
}

/// Why an export of `w x h` pixels is refused: past the frame limit the zoomed renders use (64 Mpx), so one photo's
/// working memory stays bounded (about 3.2 GB on the CPU fallback, 1.35 GB on the GPU).
pub(crate) fn too_large(w: usize, h: usize) -> Option<String> {
    match w.checked_mul(h) {
        Some(px) if px <= MAX_REGION_FRAME_PIXELS => None,
        _ => Some(format!(
            "it would be {w} x {h} pixels, more than the 64 megapixels an export can make"
        )),
    }
}

/// The target as it will be written (its folder resolved), or why it is refused.
pub(crate) fn checked_target(
    target: &str,
    format: ExportFormat,
    protect: &[PathBuf],
) -> Result<PathBuf, String> {
    if !target.starts_with('/') {
        return Err(format!("{target:?} is not an absolute path"));
    }
    if target
        .split('/')
        .skip(1)
        .any(|part| part.is_empty() || part == "." || part == "..")
    {
        return Err(format!(
            "{target}: a path with `.`, `..` or `//` parts is refused"
        ));
    }
    let path = Path::new(target);
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    if name.starts_with('.') {
        return Err(format!("{target}: a hidden file is refused"));
    }
    let ext = path
        .extension()
        .map(|e| e.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();
    let fits = match format {
        ExportFormat::Jpeg => ext == "jpg" || ext == "jpeg",
        ExportFormat::Png => ext == "png",
        ExportFormat::Tiff => ext == "tif" || ext == "tiff",
        ExportFormat::Jxl => ext == "jxl",
        _ => false,
    };
    if !fits {
        return Err(format!(
            "{target}: the name must end in the format's extension"
        ));
    }
    let folder = path
        .parent()
        .ok_or_else(|| format!("{target}: no folder"))?;
    let folder = std::fs::canonicalize(folder)
        .ok()
        .filter(|f| f.is_dir())
        .ok_or_else(|| format!("{target}: its folder is not there (no folder is made)"))?;
    // As asked and as resolved, so a link to a hidden folder (or from one) is caught either way.
    if hidden_folder(path.parent().unwrap_or(path)) || hidden_folder(&folder) {
        return Err(format!(
            "{target} is in a hidden folder: an export is never written there"
        ));
    }
    if let Some(why) = lightroom_folder(&folder) {
        return Err(format!("{target} {why}: an export is never written there"));
    }
    // By identity (device and inode) of the folder and each folder above it, so a firmlink, a second mount or another
    // spelling of the same folder (NFC or NFD, case) is caught; by text as well, for a protected folder that is gone.
    let above: Vec<(u64, u64)> = folder.ancestors().filter_map(identity).collect();
    for p in protect {
        let p = std::fs::canonicalize(p).unwrap_or_else(|_| p.clone());
        if inside(&folder, &p) || identity(&p).is_some_and(|id| above.contains(&id)) {
            return Err(format!(
                "{target} is inside {}, which holds originals: an export is never written there",
                p.display()
            ));
        }
    }
    Ok(folder.join(name))
}

/// Whether `folder` or any folder above it has a hidden name (starts with `.`).
fn hidden_folder(folder: &Path) -> bool {
    folder
        .components()
        .any(|c| c.as_os_str().to_string_lossy().starts_with('.'))
}

fn ends_with_ignoring_case(name: &str, suffix: &str) -> bool {
    name.to_lowercase().ends_with(suffix)
}

/// Whether `folder` holds a `.lrcat` file; `None` when it can't be listed.
fn holds_lightroom_file(folder: &Path) -> Option<bool> {
    let entries = std::fs::read_dir(folder).ok()?;
    Some(
        entries
            .flatten()
            .any(|e| ends_with_ignoring_case(&e.file_name().to_string_lossy(), ".lrcat")),
    )
}

/// Why `folder` (resolved) belongs to a Lightroom library, or nil: it holds a `.lrcat` file; it or a folder above it
/// is a `.lrdata`, `.lrcat-data` or `.lrlibrary` folder; or it or a folder above it is a "Previews" or "Smart
/// Previews" folder next to a `.lrcat` file. Only the folder itself is listed for a `.lrcat` (a Photography folder
/// with a library somewhere above it is still allowed). A folder that can't be listed is refused, not guessed.
fn lightroom_folder(folder: &Path) -> Option<&'static str> {
    match holds_lightroom_file(folder) {
        None => {
            return Some("is in a folder that can't be listed (checked for a Lightroom library)");
        }
        Some(true) => return Some("is in a folder that holds a Lightroom library"),
        Some(false) => {}
    }
    for at in folder.ancestors() {
        let name = at
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        if [".lrdata", ".lrcat-data", ".lrlibrary"]
            .iter()
            .any(|s| ends_with_ignoring_case(&name, s))
        {
            return Some("is inside a Lightroom library's own folder");
        }
        if ends_with_ignoring_case(&name, "previews") {
            match at.parent().map(holds_lightroom_file) {
                Some(None) => {
                    return Some(
                        "is in a Previews folder whose folder can't be listed (checked for a Lightroom library)",
                    );
                }
                Some(Some(true)) => return Some("is inside a Lightroom library's previews"),
                _ => {}
            }
        }
    }
    None
}

/// A file's device and inode, as the engine's own `same_file` compares them (links followed).
fn identity(p: &Path) -> Option<(u64, u64)> {
    use std::os::unix::fs::MetadataExt;
    std::fs::metadata(p).ok().map(|m| (m.dev(), m.ino()))
}

/// Whether `folder` is `outer` or inside it, by whole path components, ignoring case (APFS's default).
fn inside(folder: &Path, outer: &Path) -> bool {
    let lower = |p: &Path| -> Vec<String> {
        p.components()
            .map(|c| c.as_os_str().to_string_lossy().to_lowercase())
            .collect()
    };
    let (f, o) = (lower(folder), lower(outer));
    f.len() >= o.len() && f[..o.len()] == o[..]
}

/// A failed publish: why, and the temp file it left (its own, hidden beside the target), if any.
#[derive(Debug)]
pub(crate) struct Failure {
    pub message: String,
    pub leftover: Option<PathBuf>,
}

static TEMPS: AtomicU64 = AtomicU64::new(0);

/// `temp_folder` when it is a folder on the target's own volume (so the temp can be renamed into place), else the
/// target's folder.
fn temp_home<'a>(target: &'a Path, temp_folder: Option<&'a Path>) -> Option<&'a Path> {
    let beside = target.parent()?;
    let device = |p: &Path| identity(p).map(|(dev, _)| dev);
    match temp_folder {
        Some(f) if f.is_dir() && device(f).is_some() && device(f) == device(beside) => Some(f),
        _ => Some(beside),
    }
}

fn temp_for(target: &Path, temp_folder: Option<&Path>) -> Option<PathBuf> {
    let name = target.file_name()?.to_string_lossy().into_owned();
    let n = TEMPS.fetch_add(1, Ordering::Relaxed);
    Some(
        temp_home(target, temp_folder)?
            .join(format!(".{name}.lt-export-{}-{n}", std::process::id())),
    )
}

/// Whether `leftover` is a temp `publish` makes for `target`, beside it or in `temp_folder` (the only file a failure
/// may leave).
pub(crate) fn is_own_temp(leftover: &Path, target: &Path, temp_folder: Option<&Path>) -> bool {
    let (Some(name), Some(own)) = (leftover.file_name(), target.file_name()) else {
        return false;
    };
    (leftover.parent() == target.parent()
        || temp_folder.is_some_and(|f| leftover.parent() == Some(f)))
        && name
            .to_string_lossy()
            .starts_with(&format!(".{}.lt-export-", own.to_string_lossy()))
}

/// `target`, then `stem-2.ext`, `stem-3.ext`, ...
fn candidates(target: &Path) -> impl Iterator<Item = PathBuf> + '_ {
    let stem = target
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let ext = target
        .extension()
        .map(|e| e.to_string_lossy().into_owned())
        .unwrap_or_default();
    std::iter::once(target.to_path_buf())
        .chain((2..10_000).map(move |n| target.with_file_name(format!("{stem}-{n}.{ext}"))))
}

/// Renames `from` to `to` only when nothing is at `to` (`AlreadyExists` otherwise); atomic.
pub(crate) fn rename_exclusive(from: &Path, to: &Path) -> io::Result<()> {
    let from = CString::new(from.as_os_str().as_bytes())?;
    let to = CString::new(to.as_os_str().as_bytes())?;
    // SAFETY: two NUL-terminated strings that live for the call (macOS's own no-replace rename; std has none).
    if unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) } == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

fn fail(message: String, leftover: Option<PathBuf>) -> Failure {
    Failure { message, leftover }
}

/// Writes `bytes` as a new hidden temp in `temp_folder` or beside `target` (`temp_home`; created exclusively, so
/// nothing is written over).
pub(crate) fn write_temp(
    bytes: &[u8],
    target: &Path,
    temp_folder: Option<&Path>,
) -> Result<PathBuf, Failure> {
    let tmp = temp_for(target, temp_folder).ok_or_else(|| fail("no file name".into(), None))?;
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&tmp)
        .map_err(|e| fail(format!("{}: {e}", tmp.display()), None))?;
    // On disk before it gets its name, so a crash never leaves a named file that is short.
    if let Err(e) = file.write_all(bytes).and_then(|()| file.sync_all()) {
        return Err(fail(format!("{}: {e}", tmp.display()), Some(tmp)));
    }
    Ok(tmp)
}

/// Writes `bytes` as a hidden temp (`write_temp`) and gives it the first free name of `candidates`, with `rename`
/// (`rename_exclusive`; a test may fail it). Never writes over or removes anything.
pub(crate) fn publish(
    bytes: &[u8],
    target: &Path,
    temp_folder: Option<&Path>,
    rename: &dyn Fn(&Path, &Path) -> io::Result<()>,
) -> Result<PathBuf, Failure> {
    let tmp = write_temp(bytes, target, temp_folder)?;
    for candidate in candidates(target) {
        if std::fs::symlink_metadata(&candidate).is_ok() {
            continue;
        }
        match rename(&tmp, &candidate) {
            Ok(()) => return Ok(candidate),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(fail(format!("{}: {e}", candidate.display()), Some(tmp))),
        }
    }
    Err(fail(
        format!("{}: no free file name", target.display()),
        Some(tmp),
    ))
}

impl LtSession {
    /// `app.export`: see the module notes. `{path, width, height, bytes, gpuFallback?}` (`temp` for `path` when held), or `{ok: false, kind,
    /// error, leftover?}` with kind `refused` (an option or format not offered), `guard` (the target), `tooLarge` or
    /// `exportFailed`.
    pub(crate) fn export(&self, p: &Value) -> Value {
        let r = match parse(p) {
            Ok(r) => r,
            Err(e) => return e,
        };
        let out = self.export_parsed(&r);
        self.release(r.id);
        out
    }

    fn export_parsed(&self, r: &Request) -> Value {
        let (made, target) = match self.make(r) {
            Ok(m) => m,
            Err(e) => return e,
        };
        let Made {
            bytes,
            width,
            height,
            gpu_fallback,
        } = made;
        let temp_folder = r.temp_folder.as_deref();
        let written = if r.hold {
            write_temp(&bytes, &target, temp_folder)
        } else {
            publish(&bytes, &target, temp_folder, &rename_exclusive)
        };
        match written {
            Ok(path) => {
                let mut v = json!({
                    "width": width,
                    "height": height,
                    "bytes": bytes.len(),
                });
                v[if r.hold { "temp" } else { "path" }] = json!(path.to_string_lossy());
                if let Some(why) = gpu_fallback {
                    v["gpuFallback"] = json!(why);
                }
                ok(v)
            }
            Err(f) => {
                let mut v = err("exportFailed", f.message);
                if let Some(left) = f.leftover.filter(|l| is_own_temp(l, &target, temp_folder)) {
                    v["leftover"] = json!(left.to_string_lossy());
                }
                v
            }
        }
    }

    /// The export's file, encoded in memory, and the target it is to be written as; or the refusal to send back.
    fn make(&self, r: &Request) -> Result<(Made, PathBuf), Value> {
        let grain = if r.hold && r.pixels.is_none() {
            None
        } else {
            self.film_grain(r.id.0, false)
        };
        let (work, target) = {
            let mut s = self.lock();
            let Some(photo) = s.catalog.photo(r.id) else {
                return Err(err("exportFailed", "no such photo"));
            };
            let mut protect = r.protect.clone();
            if let Source::File { path } = &photo.source
                && let Some(folder) = Path::new(path).parent()
            {
                protect.push(folder.to_path_buf());
            }
            let target = checked_target(&r.target, r.options.format, &protect)
                .map_err(|e| err("guard", e))?;
            s.original_guard()
                .check(&target)
                .map_err(|e| err("guard", e))?;
            let (w, h) = output_size(photo, &r.options);
            if let Some(why) = too_large(w, h) {
                return Err(err("tooLarge", why));
            }
            let meta = export_metadata(photo, &s.catalog, &r.options);
            if let Some(pixels) = &r.pixels {
                let work = Work::Pixels(Box::new(PixelsWork {
                    path: pixels.clone(),
                    meta,
                    size: (w, h),
                }));
                (work, target)
            } else {
                let work = self
                    .render_work(&mut s, r, (w, h), meta)
                    .map_err(|e| err("exportFailed", e))?;
                (work, target)
            }
        };
        Ok((made(work, r, grain.as_ref())?, target))
    }

    /// The render of an export of `w x h` (in strips or whole, through its own job), set up
    /// under the session's lock.
    fn render_work(
        &self,
        s: &mut lightcraft_engine::Session,
        r: &Request,
        (w, h): (usize, usize),
        meta: Option<lightcraft_meta::Metadata>,
    ) -> Result<Work, String> {
        let photo = s.catalog.photo(r.id).ok_or("no such photo")?;
        let original = match &photo.source {
            Source::File { path } => Some(path.clone()),
            _ => None,
        };
        let space = r.options.effective_space();
        let setup = |s: &mut lightcraft_engine::Session| {
            let job = strip_plan(s, r, (w, h)).map(|plan| {
                (
                    s.export_job(r.id, w, h, space, render_depth(&r.options, r.dither)),
                    plan,
                )
            });
            match job {
                // AI Defringe corrects the whole source in every render: once, whole, rather than once a strip.
                Some((Ok(mut job), plan)) if job.ai_defringe.is_none() => {
                    job.request.exact_size = true;
                    // RIM1: the engine's export Lanczos rings below black round clipped highlights; Mitchell does not.
                    job.request.downscale = Downscale::Smooth;
                    Ok(Work::Strips(Box::new(StripWork {
                        job,
                        plan,
                        meta,
                        size: (w, h),
                    })))
                }
                Some((Err(e), _)) => Err(e),
                // RIM1: every format through its own job (the engine's `prepare_export` would shrink with Lanczos),
                // set up as `prepare_export` sets up its export render, with the smooth filter.
                _ => s
                    .export_job(r.id, w, h, space, render_depth(&r.options, r.dither))
                    .map(|mut job| {
                        job.request.exact_size = true;
                        job.request.downscale = Downscale::Smooth;
                        job.key ^= 0x86e2_fadc_0917_b435;
                        Work::Rendered(Box::new(RenderedWork { job, meta }))
                    }),
            }
        };
        match &self.denoise_work {
            Some(work) => work.lend(s, original.as_deref(), setup),
            None => setup(s),
        }
    }

    /// Lets go of the photo's decoded pictures, so a batch holds one photo's at a time.
    fn release(&self, id: PhotoId) {
        self.forget_stages(id.0);
        let mut s = self.lock();
        s.media.forget(id);
        // DN1: an export may have found its denoised picture. DN2: the loupe's next render asks for it again itself.
        s.media.denoise.remove(id);
        s.xmp.auto_write = false;
    }
}

/// Renders and encodes `work` with `grain` added last, without the session's lock, as a render runs.
fn made(work: Work, r: &Request, grain: Option<&Grain1>) -> Result<Made, Value> {
    let failed = |e: String| err("exportFailed", e);
    let made = match work {
        Work::Strips(work) => {
            let StripWork {
                job,
                plan,
                meta,
                size: (w, h),
            } = *work;
            let e = strips::export(
                job,
                (w, h),
                &plan,
                &r.options,
                meta.as_ref(),
                grain,
                r.dither,
            )
            .map_err(|e| err("exportFailed", e))?;
            Made {
                bytes: e.bytes,
                width: w,
                height: h,
                gpu_fallback: e.gpu_fallback,
            }
        }
        Work::Rendered(work) => {
            let RenderedWork { job, meta } = *work;
            let deep = job.request.depth != OutputDepth::U8;
            let result = job.run();
            let mut rendered = result.rendered.map_err(failed)?;
            let (bytes, width, height) = if deep {
                let mut d = rendered
                    .deep
                    .ok_or_else(|| failed("the render has no 16-bit samples".into()))?;
                let size = (d.width, d.height);
                add_grain_deep(grain, &mut d, 0, size).map_err(failed)?;
                let bytes = encode_deep_render(&d, &r.options, r.dither, meta.as_ref());
                (bytes.map_err(failed)?, d.width, d.height)
            } else {
                let img = &mut rendered.image;
                let size = (img.width, img.height);
                film_grain::add(
                    grain,
                    img.data.as_flattened_mut(),
                    size,
                    4,
                    Window::whole(size.0, size.1),
                )
                .map_err(failed)?;
                let bytes = encode_with_metadata(img, &r.options, meta.as_ref()).map_err(failed)?;
                (bytes, size.0, size.1)
            };
            Made {
                bytes,
                width,
                height,
                gpu_fallback: result.gpu_fallback,
            }
        }
        Work::Pixels(work) => {
            let PixelsWork { path, meta, size } = *work;
            let bytes =
                std::fs::read(&path).map_err(|e| failed(format!("{}: {e}", path.display())))?;
            let mut deep =
                jpeg::read_tiff16(&bytes, r.options.effective_space()).map_err(failed)?;
            drop(bytes);
            if (deep.width, deep.height) != size {
                return Err(failed(format!(
                    "the 16-bit picture is {} x {}, not the export's {} x {}",
                    deep.width, deep.height, size.0, size.1
                )));
            }
            add_grain_deep(grain, &mut deep, 0, size).map_err(failed)?;
            Made {
                bytes: jpeg::encode(&deep, &r.options, meta.as_ref()).map_err(failed)?,
                width: size.0,
                height: size.1,
                gpu_fallback: None,
            }
        }
    };
    Ok(made)
}

/// G1b: adds `grain` to `d`, rows `y ..` of a `frame`-sized output (16-bit samples; a float picture is linear light,
/// which the display-encoded grain is not for, and no LightTable export makes one).
pub(crate) fn add_grain_deep(
    grain: Option<&Grain1>,
    d: &mut DeepImage,
    y: usize,
    (fw, fh): (usize, usize),
) -> Result<(), String> {
    let win = Window {
        origin_x: 0,
        origin_y: y,
        full_w: fw,
        full_h: fh,
    };
    match &mut d.samples {
        DeepSamples::U16(v) => film_grain::add(grain, v, (d.width, d.height), 3, win),
        DeepSamples::F32(_) => Ok(()),
    }
}

/// What an export renders, set up under the session's lock and run without it.
enum Work {
    Strips(Box<StripWork>),
    /// Rendered whole (RIM1: every format, with the smooth filter): an 8-bit JPEG at 16 bits, encoded by `jpeg` (Q1c);
    /// any other at its own depth, encoded as a strip export is.
    Rendered(Box<RenderedWork>),
    /// Q1c: the caller's 16-bit TIFF of this export, encoded by `jpeg`; nothing is rendered.
    Pixels(Box<PixelsWork>),
}

struct RenderedWork {
    job: lightcraft_engine::RenderJob,
    meta: Option<lightcraft_meta::Metadata>,
}

struct PixelsWork {
    path: PathBuf,
    meta: Option<lightcraft_meta::Metadata>,
    size: (usize, usize),
}

/// The depth an export renders at: an 8-bit JPEG at 16 bits (`jpeg` quantises it), as a dithered PNG (`png8`),
/// anything else at its own.
pub(crate) fn render_depth(o: &ExportOptions, dither: bool) -> OutputDepth {
    match o.format {
        ExportFormat::Jpeg => OutputDepth::U16,
        ExportFormat::Png if dither => OutputDepth::U16,
        _ => o.effective_depth(),
    }
}

/// A 16-bit (or deeper) render encoded as the export's file: an 8-bit JPEG by `jpeg`, a dithered 8-bit PNG by `png8`,
/// anything else by the engine at the render's depth.
pub(crate) fn encode_deep_render(
    d: &DeepImage,
    o: &ExportOptions,
    dither: bool,
    meta: Option<&lightcraft_meta::Metadata>,
) -> Result<Vec<u8>, String> {
    match o.format {
        ExportFormat::Jpeg => jpeg::encode(d, o, meta),
        ExportFormat::Png if dither => encode_with_metadata(&png8::dithered(d)?, o, meta),
        _ => encode_deep(d, o, meta),
    }
}

/// The export job of the whole `size` frame, its strips and the metadata to embed.
struct StripWork {
    job: lightcraft_engine::RenderJob,
    plan: Vec<strips::Strip>,
    meta: Option<lightcraft_meta::Metadata>,
    size: (usize, usize),
}

/// The context rows each strip of photo `id`'s export `w` pixels wide needs (`strips::halo_for`), and the rows the
/// engine adds above its window itself (`strips::grown_for`).
pub(crate) fn strip_halo(
    s: &lightcraft_engine::Session,
    id: PhotoId,
    w: usize,
) -> Option<(usize, usize)> {
    let p = s.catalog.photo(id)?;
    let frame = lightcraft_engine::pipeline::geometry::Frame::new(
        p.width.max(1) as usize,
        p.height.max(1) as usize,
        &p.develop,
        true,
    );
    let native_long = p.width.max(p.height).max(1) as usize;
    let ppl = frame.px_per_long(w);
    Some((
        strips::halo_for(&p.develop, ppl, native_long),
        strips::grown_for(&p.develop, ppl, native_long),
    ))
}

/// The strips an export of `w x h` renders, or `None` to render it whole: small enough, asked for whole, one strip
/// would be the frame, a 16-bit export with spots, or a strip the engine can't render alone (what its spots or mask
/// strokes read would take a window past one render), as for a zoomed view.
fn strip_plan(
    s: &mut lightcraft_engine::Session,
    r: &Request,
    (w, h): (usize, usize),
) -> Option<Vec<strips::Strip>> {
    // The engine grows a window for what its spots read only in 8-bit renders: a deeper one with spots renders whole.
    let spots = !s.catalog.photo(r.id)?.develop.spots.is_empty();
    if spots && render_depth(&r.options, r.dither) != OutputDepth::U8 {
        return None;
    }
    let (halo, grown) = strip_halo(s, r.id, w)?;
    let (rows, halo) = match r.render {
        Render::Whole => return None,
        Render::Strips { rows, halo } => (rows, halo),
        Render::Auto if w * h <= STRIP_MIN_PIXELS => return None,
        Render::Auto => {
            let window_rows = STRIP_BUDGET_BYTES / STRIP_BYTES_PER_PIXEL / w.max(1);
            (
                window_rows.saturating_sub(2 * halo).max(STRIP_MIN_ROWS),
                halo,
            )
        }
    };
    let plan = strips::plan(h, rows, halo, grown);
    let alone = |st: &strips::Strip| {
        let window = lightcraft_engine::pipeline::PixelWindow {
            x: 0,
            y: st.wy,
            w,
            h: st.wh,
        };
        s.region_job(r.id, w, h, window, true).is_some()
    };
    (plan.len() > 1 && plan.iter().all(alone)).then_some(plan)
}

/// An encoded export, before it is written.
pub(crate) struct Made {
    pub bytes: Vec<u8>,
    pub width: usize,
    pub height: usize,
    pub gpu_fallback: Option<String>,
}
