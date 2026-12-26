//! LightTable's C ABI over `lightcraft_engine::Session` (S3b).
//!
//! JSON text crosses the boundary; pixels come back as an `LtImage`. The engine never writes a sidecar from here:
//! LightTable's SidecarWriter (Swift) is the only writer, so the commands that would write one are refused and
//! auto-write is forced off after every command. Only the commands LightTable uses are let through (`ALLOWED`), so a
//! new use is a deliberate change here, covered by the contract tests.
//!
//! `unsafe` is confined to the `extern "C"` functions at the bottom (reading C strings, and owning the pointers this
//! crate hands out) and the one libc call in `export::rename_exclusive`. Every entry point catches panics, so none
//! crosses into Swift. `app.export` (export.rs) is the one command that writes a file other than through Swift: a
//! new JPEG or PNG only, under the write guard there.

use std::collections::{HashMap, HashSet};
use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Mutex};

use lightcraft_engine::catalog::{MediaKind, PhotoId};
use lightcraft_engine::develop::{DevelopSettings, MaskShape};
use lightcraft_engine::media::{DecodedSource, SourceRef};
use lightcraft_engine::pipeline::geometry::Frame;
use lightcraft_engine::pipeline::{MaskView, Overlay, PixelWindow, StageCache};
use lightcraft_engine::sidecar::{merge_into, parse_sidecar, read_packet};
use lightcraft_engine::{RenderJob, Session, SourceLevel};
use serde_json::{Value, json};

#[cfg(test)]
mod base1_tests;
mod camera_colour;
mod defringe;
mod denoise_work;
#[cfg(test)]
mod dodge_burn_tests;
mod export;
mod film_grain;
#[cfg(test)]
mod film_grain_tests;
#[cfg(test)]
mod fit_probe;
#[cfg(test)]
mod frame_size_tests;
#[cfg(test)]
mod gam1_tests;
mod grain1;
#[cfg(test)]
mod loupe_tests;
#[cfg(test)]
mod mask_step2_tests;
#[cfg(test)]
mod mask_tests;
#[cfg(test)]
mod speed_probe;
mod stack;
#[cfg(test)]
mod tests;
#[cfg(test)]
mod tone1_probe;
#[cfg(test)]
mod tone1_tests;

// Swift calls in from any thread: the session moves between threads behind its Mutex, and a render job runs off the
// lock. Contract test 11: this stops compiling if either stops being Send.
const _: fn() = || {
    fn send<T: Send>() {}
    send::<Session>();
    send::<lightcraft_engine::RenderJob>();
};

/// MEM1: the most photos whose fit-render stage caches are kept. Each keeps its intermediate pictures and an `Arc` of
/// the photo's decoded source (which `StageCache::bytes` does not count), so an unbounded map grew to tens of GB over an
/// editing session; four covers the photo on screen and the neighbours prefetched either side of it.
pub(crate) const MAX_FIT_STAGE_PHOTOS: usize = 4;

/// MEM1: the most bytes the fit stage caches may hold together (`StageCache::bytes`, the GPU renderer's stage buffers
/// kept with them and, PERF-E, each photo's decoded source estimate), about 3 GB. Checked when a render takes its cache,
/// so one render may add past it until the next. The photo being rendered is kept even when it alone is over.
pub(crate) const FIT_STAGE_BUDGET_BYTES: usize = 3 << 30;

/// SPEED-KEEP: the decoded originals kept with `originalsBudgetMb`: the photo on screen and the neighbour rendered ahead on
/// either side of it.
pub(crate) const KEPT_ORIGINALS: usize = 3;

/// MEM1: the fit renders' stage caches by photo, the least recently rendered evicted first. An evicted cache a render
/// still holds stays alive through its `Arc` until that render ends; only the map lets go of it.
pub(crate) struct FitStages {
    caches: HashMap<u64, Arc<StageCache>>,
    /// PERF-E: the bytes of the decoded source each photo's last render through its cache used, an estimate of the
    /// source that cache keeps an `Arc` of. Upstream keeps that `Arc` private and `StageCache::bytes` leaves it out, so
    /// it is the size, not the buffer: a cache holding two sources (two output sizes from different levels) is
    /// under-counted, and the newest photo's source is usually shared with the engine's own source cache.
    sources: HashMap<u64, usize>,
    /// Photos by last render, least recent first.
    order: Vec<u64>,
    pub(crate) max_photos: usize,
    pub(crate) budget_bytes: usize,
}

impl Default for FitStages {
    fn default() -> Self {
        FitStages {
            caches: HashMap::new(),
            sources: HashMap::new(),
            order: Vec::new(),
            max_photos: MAX_FIT_STAGE_PHOTOS,
            budget_bytes: FIT_STAGE_BUDGET_BYTES,
        }
    }
}

impl FitStages {
    /// `photo`'s cache (made if new), now the most recent; then the least recent others go until both caps hold.
    fn take(&mut self, photo: u64) -> Arc<StageCache> {
        self.order.retain(|&p| p != photo);
        self.order.push(photo);
        let stages = self.caches.entry(photo).or_default().clone();
        // `photo` is last in `order`, so it is never the one taken from the front.
        while self.order.len() > 1
            && (self.order.len() > self.max_photos || self.bytes() > self.budget_bytes)
        {
            let oldest = self.order.remove(0);
            self.caches.remove(&oldest);
            self.sources.remove(&oldest);
        }
        stages
    }

    fn bytes(&self) -> usize {
        self.caches.values().map(|c| cache_bytes(c)).sum::<usize>() + self.source_bytes_estimate()
    }

    /// PERF-E: the decoded sources the kept caches pin, by size (see `sources`).
    fn source_bytes_estimate(&self) -> usize {
        self.sources.values().sum()
    }

    /// PERF-E: a render through `stages` used a decoded source of `bytes`. Ignored unless `stages` is still the photo's
    /// kept cache (a region render's, or one evicted while it rendered, pins nothing here).
    fn note_source(&mut self, photo: u64, stages: &Arc<StageCache>, bytes: usize) {
        if self
            .caches
            .get(&photo)
            .is_some_and(|kept| Arc::ptr_eq(kept, stages))
        {
            self.sources.insert(photo, bytes);
        }
    }

    /// SPEED-KEEP: only the photo rendered last keeps its stages.
    fn keep_latest(&mut self) {
        while self.order.len() > 1 {
            let oldest = self.order[0];
            self.remove(&oldest);
        }
    }

    pub(crate) fn remove(&mut self, photo: &u64) -> Option<Arc<StageCache>> {
        self.order.retain(|p| p != photo);
        self.sources.remove(photo);
        self.caches.remove(photo)
    }

    #[cfg(test)]
    pub(crate) fn contains_key(&self, photo: &u64) -> bool {
        self.caches.contains_key(photo)
    }

    #[cfg(test)]
    pub(crate) fn photos(&self) -> Vec<u64> {
        self.order.clone()
    }
}

/// A stage cache's intermediate pictures and the GPU renderer's buffers kept with them.
fn cache_bytes(c: &StageCache) -> usize {
    c.bytes() + lightcraft_engine::gpu::stage_bytes(c)
}

/// PERF-E: the bytes of a decoded source's picture (linear RGB, three f32 per pixel).
fn decoded_bytes(d: &DecodedSource) -> usize {
    d.image.data.len() * 3 * std::mem::size_of::<f32>()
}

pub struct LtSession {
    session: Mutex<Session>,
    /// SPEED-KEEP: the decoded originals this session keeps (`KEPT_ORIGINALS`, or the engine's one).
    kept_originals: usize,
    stages: Mutex<FitStages>,
    region_stages: Mutex<HashMap<u64, Arc<StageCache>>>,
    /// The one folder `lt.importCameraProfiles` may read (`cameraProfileRoot`, absolute); none: it reads nothing.
    camera_profile_root: Option<String>,
    /// PRE1b: the one folder `lt.importLutProfiles` may read (`lutProfileRoot`, absolute); none: it reads nothing.
    lut_profile_root: Option<String>,
    /// The `.cube` files already given to the engine's `profile.import`, so asking again adds only the new ones (a
    /// second import of one file would add it again under a `-2` id).
    lut_files: Mutex<HashSet<String>>,
    /// DF1: LightTable's own defringe models folder (`defringeModelsDir`, absolute); none: no model is ever found.
    defringe_models_dir: Option<std::path::PathBuf>,
    defringe_install_failed: Mutex<defringe::FailedInstall>,
    /// DF1: photos whose correction `lt.aiDefringe` could not make, and why (not tried again until a model is installed).
    defringe_make_failed: Mutex<HashMap<u64, String>>,
    /// DN1: the folder an export's denoised pictures are made in (`denoiseWorkDir`, absolute); none: an export of a
    /// photo with Denoise on fails with the engine's message.
    denoise_work: Option<denoise_work::DenoiseWork>,
    /// G1b: each photo's Film Grain (`lt.grain`, film_grain.rs); a photo without an entry has none.
    grain: Mutex<HashMap<u64, grain1::model::GrainParams>>,
}

/// The commands LightTable calls, plus the wrapper's own (`engine.commands`, `lt.replaceSettings`, `lt.look`,
/// `lt.importCameraProfiles`, `lt.importLutProfiles`, `lt.cameraColourDng`, `lt.grain`, `lt.stageStats`,
/// `lt.keepOriginals`).
pub const ALLOWED: &[&str] = &[
    "engine.commands",
    // HEAL-UX-i2: the size a whole-frame render at the photo's own size comes back at (`frame_size`).
    "lt.frameSize",
    // Masks step 2: where points of a mask are in the picture, and back (`mask_points`, read only).
    "lt.maskPoints",
    "lt.replaceSettings",
    "lt.look",
    "lt.importCameraProfiles",
    // PRE1b: the engine's `profile.import`, on `.cube` files in LightTable's own LUT folder only.
    "lt.importLutProfiles",
    // ND-TONE: a DNG of a photo's raw with the colour the engine opens it with, for Neural Denoise (camera_colour.rs).
    "lt.cameraColourDng",
    // MEM1: how many stage caches the wrapper holds and their bytes (read only, no session lock).
    "lt.stageStats",
    // SPEED-KEEP: how many decoded originals are kept, fewer while the Mac is short of memory.
    "lt.keepOriginals",
    "library.import",
    "library.select",
    "photo.relink",
    "develop.get",
    "develop.set",
    "develop.merge",
    "develop.profile",
    "profiles.list",
    "develop.controls",
    "develop.beginInteraction",
    "develop.endInteraction",
    "develop.cancelInteraction",
    "edit.undo",
    "edit.redo",
    "preset.import",
    "preset.apply",
    "presets.list",
    // Rotate and flip: the library commands that turn the crop frame, masks and aspect lock with the photo (exactly these four `photo.*`).
    "photo.rotateLeft",
    "photo.rotateRight",
    "photo.flipHorizontal",
    "photo.flipVertical",
    // The crop tool (docs/CROP-PLAN.md).
    "crop.set",
    "crop.drag",
    "crop.straighten",
    "crop.aspect",
    "crop.rotateAspect",
    "crop.autoStraighten",
    "crop.reset",
    // The heal engine: spots by index only. `spot.select` and the finders stay out.
    "spot.add",
    "spot.update",
    "spot.delete",
    "spot.refreshSource",
    // RE1: red eye add and delete (by index, which the engine requires). Pet eye catchlights stay out.
    "redeye.add",
    "redeye.delete",
    // The tone curve editor: point curves by channel (sorted and clamped by the engine, one undo step) and their reset.
    "develop.curve",
    "curve.reset",
    // E1: the wrapper's own export (export.rs), JPEG, PNG, TIFF and JPEG XL only, under its write guard.
    "app.export",
    // NR2: the denoise model picker reads and chooses among models already in LightTable's own folder. Getting,
    // installing, removing and running models stays out (`denoise.models.download` is refused).
    "denoise.models.list",
    "denoise.models.select",
    "denoise.status",
    // ENG1: Update to Current Process, the photo's settings moved onto the engine's newest process (its look can change).
    "develop.updateProcess",
    // DF1: AI Defringe's model and correction (defringe.rs). The switch and Amount go through `develop.merge`; none of
    // the engine's `aiDefringe.*` commands is let through.
    "lt.aiDefringe",
    // G1b: a photo's Film Grain (film_grain.rs), the wrapper's own; the engine never sees it.
    "lt.grain",
    // LB2: Lens Blur's Focus and Blur refine brushes (one undo step per stroke) and their reset. The shape goes
    // through `develop.merge`; `lensBlur.findSubject` stays out (SAM 3; LightTable finds the subject with Vision).
    "lensBlur.brushStroke",
    "lensBlur.brushReset",
    // LB3: the depth map LightTable estimates with Core ML, stored with the photo (upstream #5150, the `[patch]` in
    // Cargo.toml). `lensBlur.useDepth` and `lensBlur.focusAt` wait for LB4's UI.
    "lensBlur.setDepth",
    // DB-b: the Dodge and Burn brush masks, always named by an explicit `id` (an absent
    // mask's id makes a new one, never the active mask).
    "mask.brushStroke",
    "mask.adjust",
    "mask.delete",
    "mask.rename",
    "mask.visible",
    // Masks step 2: linear and radial masks (`mask_refusal`). The other kinds, components and
    // the `mask.*Effect` family stay out.
    "mask.add",
    "mask.update",
    "mask.invert",
    "mask.duplicate",
    "mask.move",
];

/// Never from LightTable, named so the refusal says so: downloads, Apple Photos, and anything that reads or writes a
/// sidecar or changes when the engine would.
pub const REFUSED: &[&str] = &[
    "lens.downloadDatabase",
    "denoise.models.download",
    "faces.models.download",
    "segment.model.download",
    "metadata.downloadPlaceNames",
    "export.addToPhotos",
    "photo.saveMetadataToFile",
    "photo.readMetadataFromFile",
    "library.xmpPreferences",
    "library.toggleAutoWriteXmp",
    "library.retrySidecars",
];

/// The spot commands that name an existing spot: LightTable always gives its `index`.
const SPOT_BY_INDEX: &[&str] = &["spot.update", "spot.delete", "spot.refreshSource"];

/// The mask commands that act on an existing mask: LightTable always gives its `id` (`mask_refusal`).
const MASK_BY_ID: &[&str] = &[
    "mask.adjust",
    "mask.delete",
    "mask.rename",
    "mask.visible",
    "mask.update",
    "mask.invert",
    "mask.duplicate",
    "mask.move",
];

/// The shapes `mask.add` and `mask.update` may make.
const MASK_KINDS: &[&str] = &["linear", "radial"];

/// Masks step 2: how a mask is shown (LightCraft's own default tint, over the finished picture).
const MASK_TINT: [u8; 3] = [230, 30, 40];
const MASK_TINT_OPACITY: u8 = 50;

pub const RENDER_DRAFT: u32 = 1;
pub const RENDER_NO_CROP: u32 = 2;
/// G1b: the picture without Film Grain (Swift composites first, then calls `lt_grain_apply`).
pub const RENDER_NO_GRAIN: u32 = 4;

/// A zoomed render past these is refused (Swift then draws no tile) before anything is sized from it: 64 Mpx is a
/// 1:1 frame of a 61 Mpx camera, 16 Mpx a 5K screen's window.
pub const MAX_REGION_FRAME_PIXELS: usize = 64 << 20;
pub const MAX_REGION_WINDOW_PIXELS: usize = 16 << 20;

fn ok(result: Value) -> Value {
    json!({"ok": true, "result": result})
}

fn err(kind: &str, msg: impl ToString) -> Value {
    json!({"ok": false, "kind": kind, "error": msg.to_string()})
}

fn panic_text(e: Box<dyn std::any::Any + Send>) -> String {
    e.downcast_ref::<&str>()
        .map(|s| s.to_string())
        .or_else(|| e.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "panic".into())
}

/// `{"memoryBudgetMb": 1024, "configDir": "/abs/folder", "lensDatabase": true, "denoiseModelsDir": "/abs/folder",
/// "defringeModelsDir": "/abs/folder", "originalsBudgetMb": 2048}`. Without `originalsBudgetMb` the engine keeps one
/// decoded original (`keep_originals`). Without an absolute `denoiseModelsDir` or `defringeModelsDir` the session has no
/// such models folder (never LightCraft's shared one).
pub fn new_session(config: &Value) -> LtSession {
    if let Some(dir) = config
        .get("configDir")
        .and_then(Value::as_str)
        .filter(|d| !d.is_empty())
    {
        // The engine has no other way to be given its folder, and reads this one lazily for as long as it runs
        // (`config::config_dir()` on every call: a camera's profile at its first render, the lens data here), so it
        // stays set for the whole process; LightTable's own child processes (lightcraft-cli, open) are each given
        // an environment without it (`LightCraft.childEnvironment` in Swift), so they keep LightCraft's own folder.
        // SAFETY (set_var): set once, before this session exists; LightTable creates its one session at launch,
        // before any engine thread runs.
        unsafe { std::env::set_var("LIGHTCRAFT_CONFIG_DIR", dir) };
    }
    let mb = config
        .get("memoryBudgetMb")
        .and_then(Value::as_u64)
        .unwrap_or(1024);
    lightcraft_engine::memory::set_budget((mb as usize) << 20);
    let mut s = Session::new().with_fs().with_system_clock();
    if config
        .get("lensDatabase")
        .and_then(Value::as_bool)
        .unwrap_or(true)
    {
        s = s.with_default_lens_database();
    }
    // Before anything is read in or set: opening the library replaces the catalog, the profiles and the XMP settings.
    let denoise_work = absolute_dir(config, "denoiseWorkDir")
        .and_then(|dir| denoise_work::DenoiseWork::open(&mut s, dir));
    s.xmp.auto_write = false;
    let models = config
        .get("denoiseModelsDir")
        .and_then(Value::as_str)
        .filter(|d| std::path::Path::new(d).is_absolute())
        .map(std::path::PathBuf::from);
    s.set_denoise_models_dir(models);
    let defringe_models_dir = config
        .get("defringeModelsDir")
        .and_then(Value::as_str)
        .filter(|d| std::path::Path::new(d).is_absolute())
        .map(std::path::PathBuf::from);
    s.set_aidefringe_models_dir(Some(
        defringe_models_dir
            .clone()
            .unwrap_or_else(|| defringe::NO_MODELS.into()),
    ));
    let files = camera_profile_files(config.get("cameraProfileFolders"));
    import_camera_profiles(&mut s, &files);
    let camera_profile_root = config
        .get("cameraProfileRoot")
        .and_then(Value::as_str)
        .filter(|d| std::path::Path::new(d).is_absolute())
        .map(String::from);
    let lut_profile_root = config
        .get("lutProfileRoot")
        .and_then(Value::as_str)
        .filter(|d| std::path::Path::new(d).is_absolute())
        .map(String::from);
    // Last: opening the denoise work library above gives the session a new cache of kept renders.
    let mut kept_originals = 1;
    if let Some(mb) = config
        .get("originalsBudgetMb")
        .and_then(Value::as_u64)
        .filter(|mb| *mb > 0)
    {
        keep_originals(&mut s, (mb as usize) << 20);
        kept_originals = KEPT_ORIGINALS;
    }
    LtSession {
        session: Mutex::new(s),
        kept_originals,
        stages: Mutex::new(FitStages::default()),
        region_stages: Mutex::new(HashMap::new()),
        camera_profile_root,
        lut_profile_root,
        lut_files: Mutex::new(HashSet::new()),
        defringe_models_dir,
        defringe_install_failed: Mutex::new(None),
        defringe_make_failed: Mutex::new(HashMap::new()),
        denoise_work,
        grain: Mutex::new(HashMap::new()),
    }
}

/// SPEED-KEEP: keeps the last `KEPT_ORIGINALS` decoded originals, up to `bytes` of them, instead of the engine's one. A
/// photo's stages on the GPU live only as long as its original, so with one, a neighbour rendered ahead threw away the
/// photo on screen: its next change decoded the raw again. The kept renders stay at the size they had.
fn keep_originals(s: &mut Session, bytes: usize) {
    let share = s.media.budget();
    s.media.set_full_capacity(KEPT_ORIGINALS);
    s.media.set_budget(share + bytes);
    s.media.rendered.set_mem_budget(share / 4);
}

fn absolute_dir(config: &Value, key: &str) -> Option<std::path::PathBuf> {
    config
        .get(key)
        .and_then(Value::as_str)
        .filter(|d| std::path::Path::new(d).is_absolute())
        .map(std::path::PathBuf::from)
}

/// The `.cube` files directly in `folder` (no subfolders, so every LUT lands in the engine's `Imported` group and its id
/// is `lut:imported-<title>`, as LightCraft gives a single file), sorted by name byte for byte: the engine numbers a
/// clash of titles (`-2`) in import order, so this order keeps a saved id on the same file across launches.
fn lut_files(folder: &str) -> Vec<String> {
    let Ok(entries) = std::fs::read_dir(folder) else {
        return Vec::new();
    };
    let mut files: Vec<String> = entries
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|f| {
            f.is_file()
                && f.extension()
                    .is_some_and(|x| x.eq_ignore_ascii_case("cube"))
                && !f
                    .file_name()
                    .is_some_and(|n| n.to_string_lossy().starts_with('.'))
        })
        .map(|f| f.to_string_lossy().into_owned())
        .collect();
    files.sort();
    files
}

/// The `.dcp` files under the absolute folders in `folders` (relative or missing ones are ignored), in the engine's own
/// walk order: folder by folder as given, and inside each the children sorted case-sensitively by name, a subfolder
/// walked in its place. The engine numbers a clash of ids (`-2`, `-3`) in import order, so this order is what keeps a
/// saved id pointing at the same file; never re-sort it. Walks the disk, so it is called without the session's lock.
fn camera_profile_files(folders: Option<&Value>) -> Vec<String> {
    let folders: Vec<String> = folders
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .filter(|d| std::path::Path::new(d).is_absolute() && std::path::Path::new(d).is_dir())
        .map(String::from)
        .collect();
    lightcraft_engine::cmd::dcp_profiles::dcp_files(&folders)
        .into_iter()
        .map(|f| f.to_string_lossy().into_owned())
        .collect()
}

/// Read only: with no library on disk (LightTable opens only an in-memory one, DN1) the engine copies nothing and keeps each file where
/// it is. A damaged file is left out, as the engine's own list would; one already imported is not added twice.
fn import_camera_profiles(s: &mut Session, files: &[String]) -> usize {
    if files.is_empty() {
        return 0;
    }
    lightcraft_engine::cmd::dcp_profiles::import_files(s, files)
        .map(|(imported, _)| imported.len())
        .unwrap_or(0)
}

/// The camera (DCP) profiles `develop.profile` accepts, which the engine's `profiles.list` leaves out (it lists them in
/// `profiles.menu` and `profiles.camera` only). Only the id, a plain name and the camera model cross (`cameraModel`,
/// so two profiles of one name for different bodies can be told apart): never the file's path, and a ProfileName
/// that is itself a path shows its last part.
fn camera_profiles(s: &Session) -> Vec<Value> {
    use lightcraft_engine::cmd::dcp_profiles::DCP_GROUP;
    s.dcp_profiles
        .iter()
        .filter(|d| s.media.camera_profiles.contains_key(&d.id))
        .map(|d| {
            let name = d.name.rsplit(['/', '\\']).find(|n| !n.trim().is_empty()).unwrap_or(&d.id);
            json!({"id": d.id, "name": name.trim(), "group": DCP_GROUP, "favorite": s.profile_favorites.contains(&d.id), "camera": true,
                   "cameraModel": d.camera_model.trim()})
        })
        .collect()
}

impl LtSession {
    /// DN2: a loupe render shows the photo's Denoise amount (see `denoise_work`); without a work folder it cannot.
    fn want_denoise_for_loupe(&self, s: &mut Session, id: PhotoId) {
        if let Some(work) = &self.denoise_work {
            work.want_for_loupe(s, id);
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Session> {
        self.session.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Runs one command. Always `{ok, result}` or `{ok: false, kind, error}`.
    pub fn execute(&self, id: &str, p: &Value) -> Value {
        if REFUSED.contains(&id) {
            return err("refused", format!("`{id}` is not available in LightTable"));
        }
        if !ALLOWED.contains(&id) {
            return err("notAllowed", format!("`{id}` is not one LightTable uses"));
        }
        // Import only adds the file where it is: copy and move would touch the originals.
        if id == "library.import"
            && p.get("mode")
                .and_then(Value::as_str)
                .is_some_and(|m| m != "add")
        {
            return err("refused", "LightTable opens originals where they are");
        }
        // Without `index` the engine falls back to its selected spot, one per session rather than per photo, so an edit
        // could land on another photo's spot number.
        if SPOT_BY_INDEX.contains(&id) && !p.get("index").is_some_and(Value::is_u64) {
            return err("BadParams", format!("`{id}` needs the spot's `index`"));
        }
        if let Some(refusal) = mask_refusal(id, p) {
            return refusal;
        }
        // Takes the lock itself, and not while it renders.
        if id == "app.export" {
            return self.export(p);
        }
        // `{folders: [abs]}`: the folder walk runs before the lock is taken, so renders are not held up by it. Only the
        // session's own `cameraProfileRoot` may be named: any other folder is refused, so nothing else on disk is read.
        if id == "lt.importCameraProfiles" {
            let root = self.camera_profile_root.as_deref();
            let only_root = p
                .get("folders")
                .and_then(Value::as_array)
                .is_some_and(|f| f.iter().all(|d| d.as_str().is_some() && d.as_str() == root));
            if !only_root {
                return err(
                    "refused",
                    "camera profiles are read only from LightTable's own folder",
                );
            }
            let files = camera_profile_files(p.get("folders"));
            let count = import_camera_profiles(&mut self.lock(), &files);
            return ok(json!({"imported": count}));
        }
        // `{folder: abs}`: only the session's own `lutProfileRoot`; its new `.cube` files go to the engine's own
        // `profile.import` (with no library on disk it copies nothing and writes no prefs file: the LUT is registered for this
        // process only, so LightTable asks again at every launch).
        if id == "lt.importLutProfiles" {
            let root = self.lut_profile_root.as_deref();
            let asked = p.get("folder").and_then(Value::as_str);
            let (Some(root), Some(asked)) = (root, asked) else {
                return err(
                    "refused",
                    "LUT profiles are read only from LightTable's own folder",
                );
            };
            if asked != root {
                return err(
                    "refused",
                    "LUT profiles are read only from LightTable's own folder",
                );
            }
            let fresh: Vec<String> = {
                let done = self.lut_files.lock().unwrap_or_else(|e| e.into_inner());
                lut_files(root)
                    .into_iter()
                    .filter(|f| !done.contains(f))
                    .collect()
            };
            if fresh.is_empty() {
                return ok(json!({"imported": [], "failed": []}));
            }
            let out = match self
                .lock()
                .execute("profile.import", &json!({"paths": fresh}))
            {
                Ok(v) => ok(v),
                Err(e) => err(&format!("{:?}", e.kind()), e),
            };
            self.lut_files
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .extend(fresh);
            return out;
        }
        if id == "lt.aiDefringe" {
            return self.ai_defringe(p);
        }
        if id == "lt.grain" {
            return self.set_grain(p);
        }
        if id == "lt.stageStats" {
            return ok(self.stage_stats());
        }
        // Takes the lock itself, and not while it encodes.
        if id == "lt.cameraColourDng" {
            return self.camera_colour_dng(p);
        }
        let mut s = self.lock();
        if id == "mask.update"
            && let Some(refusal) = update_refusal(&s, p)
        {
            return refusal;
        }
        let out = match id {
            "engine.commands" => ok(Value::Array(
                s.commands()
                    .into_iter()
                    .map(|c| serde_json::to_value(c).unwrap_or_default())
                    .collect(),
            )),
            "lt.replaceSettings" => match replace_settings(&mut s, p) {
                Ok(()) => ok(json!({})),
                Err(e) => err("badSettings", e),
            },
            "lt.frameSize" => frame_size(&s, p),
            "lt.maskPoints" => mask_points(&s, p),
            // `{all}`: false keeps the original used last and its stages, true as many as the session was made with.
            "lt.keepOriginals" => {
                let all = p.get("all").and_then(Value::as_bool).unwrap_or(false);
                s.media
                    .set_full_capacity(if all { self.kept_originals } else { 1 });
                if !all {
                    self.stages
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .keep_latest();
                }
                ok(json!({"kept": s.media.usage().2.count}))
            }
            "lt.look" => match look(&s, p) {
                Ok(v) => ok(v),
                Err(e) => err("badSidecar", e),
            },
            "photo.rotateLeft" | "photo.rotateRight" => rotate(&mut s, id, p),
            "profiles.list" => match s.execute(id, p) {
                Ok(Value::Array(mut list)) => {
                    list.extend(camera_profiles(&s));
                    ok(Value::Array(list))
                }
                Ok(v) => ok(v),
                Err(e) => err(&format!("{:?}", e.kind()), e),
            },
            _ => match s.execute(id, p) {
                Ok(v) => ok(v),
                Err(e) => err(&format!("{:?}", e.kind()), e),
            },
        };
        // A photo pointed at another file starts again from that file's pictures.
        if id == "photo.relink"
            && out["ok"] == true
            && let Some(photo) = p.get("id").and_then(Value::as_u64)
        {
            self.forget_stages(photo);
        }
        s.xmp.auto_write = false;
        out
    }

    /// MEM1: `{stages, regionStages}`, each `{count, bytes, gpuBytes}`: the caches held and the intermediate pictures in
    /// them (`StageCache::bytes`, and the GPU renderer's device buffers kept with them). Neither counts the decoded
    /// source each entry keeps an `Arc` of; PERF-E: `stages` adds `sourceBytesEstimate`, those sources by size (see
    /// `FitStages::sources`). Each map's lock is held only while it is summed; the session's is not taken.
    fn stage_stats(&self) -> Value {
        fn of<'a>(caches: impl Iterator<Item = &'a Arc<StageCache>>) -> Value {
            let (mut count, mut bytes, mut gpu) = (0, 0, 0);
            for c in caches {
                count += 1;
                bytes += c.bytes();
                gpu += lightcraft_engine::gpu::stage_bytes(c);
            }
            json!({"count": count, "bytes": bytes, "gpuBytes": gpu})
        }
        let fit = {
            let fit = self.stages.lock().unwrap_or_else(|e| e.into_inner());
            let mut out = of(fit.caches.values());
            out["sourceBytesEstimate"] = json!(fit.source_bytes_estimate());
            out
        };
        let region = of(self
            .region_stages
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .values());
        json!({"stages": fit, "regionStages": region})
    }

    /// Lets go of the photo's fit and zoomed stage caches (a relink, or an export done with it).
    fn forget_stages(&self, photo: u64) {
        self.stages
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&photo);
        self.region_stages
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&photo);
    }

    /// Renders photo `photo` to fit `max_w x max_h` (0 x 0: its own size). The session lock is held only to build the
    /// job and to hand the decoded source back to the cache, never while the render runs.
    pub fn render(
        &self,
        photo: u64,
        max_w: u32,
        max_h: u32,
        flags: u32,
        request_id: u64,
    ) -> Result<Rendered, String> {
        self.render_mask(photo, None, (max_w, max_h), flags, request_id)
    }

    /// Masks step 2: `render`, with `mask` (an id of the photo's, hidden or not) tinted red over the finished picture and
    /// no Film Grain. An id that names no mask of the photo, or one past the engine's 16 bits, is an error.
    pub fn render_mask(
        &self,
        photo: u64,
        mask: Option<u32>,
        max: (u32, u32),
        flags: u32,
        request_id: u64,
    ) -> Result<Rendered, String> {
        // MEM1: kept for the few most recent photos only (`FitStages`); the lock is let go before the render.
        let stages = self
            .stages
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take(photo);
        self.render_with(photo, mask, max, flags, request_id, stages)
    }

    fn render_with(
        &self,
        photo: u64,
        mask: Option<u32>,
        (max_w, max_h): (u32, u32),
        flags: u32,
        request_id: u64,
        stages: Arc<StageCache>,
    ) -> Result<Rendered, String> {
        let id = PhotoId(photo);
        let job = {
            let mut s = self.lock();
            let (w, h) = if max_w == 0 || max_h == 0 {
                let p = s.catalog.photo(id).ok_or("no such photo")?;
                let long = p.width.max(p.height) as usize;
                (long, long)
            } else {
                (max_w as usize, max_h as usize)
            };
            self.want_denoise_for_loupe(&mut s, id);
            s.loupe_job(id, w, h, flags & RENDER_NO_CROP == 0)
                .map(|job| from_the_exports_source(&mut s, job))
        };
        self.run(
            job.ok_or("no such photo")?.with_stages(stages),
            mask,
            flags,
            request_id,
            None,
        )
    }

    /// Renders only `window` (x, y, w, h) of the photo's frame drawn at `full_w x full_h` (a loupe zoomed past fit),
    /// at that scale. A window that is the whole frame, or one the engine can't render alone (what its spots or mask
    /// strokes read would take a window past 8192 px; nearer reads it renders and cuts back itself), gives the whole
    /// frame at that size instead: the caller tells which by the picture's size.
    pub fn render_region(
        &self,
        photo: u64,
        full: (u32, u32),
        window: (u32, u32, u32, u32),
        flags: u32,
        request_id: u64,
    ) -> Result<Rendered, String> {
        self.render_region_mask(photo, None, full, window, flags, request_id)
    }

    /// Masks step 2: `render_region`, with a mask shown as `render_mask` shows it.
    pub fn render_region_mask(
        &self,
        photo: u64,
        mask: Option<u32>,
        (full_w, full_h): (u32, u32),
        (x, y, w, h): (u32, u32, u32, u32),
        flags: u32,
        request_id: u64,
    ) -> Result<Rendered, String> {
        if full_w == 0 || full_h == 0 {
            return Err("no frame size".into());
        }
        let (fw, fh) = (full_w as usize, full_h as usize);
        if fw * fh > MAX_REGION_FRAME_PIXELS {
            return Err(format!("frame {fw}x{fh} is too large for a zoomed render"));
        }
        let window = PixelWindow {
            x: x as usize,
            y: y as usize,
            w: w as usize,
            h: h as usize,
        }
        .clamped(fw, fh);
        if window.w * window.h > MAX_REGION_WINDOW_PIXELS {
            return Err(format!(
                "window {}x{} is too large for a zoomed render",
                window.w, window.h
            ));
        }
        // Its own stage cache, as LightCraft's region slot has: windows and the whole frame don't evict the fit
        // picture's. Only the zoomed photo's is kept: these hold pictures at the zoomed scale (a 1:1 frame is the
        // full-resolution source) and sit outside the engine's memory budget, so one per photo zoomed grew without end.
        let stages = {
            let mut all = self.region_stages.lock().unwrap_or_else(|e| e.into_inner());
            all.retain(|&k, _| k == photo);
            all.entry(photo).or_default().clone()
        };
        if window.w == fw && window.h == fh {
            return self.render_with(photo, mask, (full_w, full_h), flags, request_id, stages);
        }
        let job = {
            let mut s = self.lock();
            if s.catalog.photo(PhotoId(photo)).is_none() {
                return Err("no such photo".into());
            }
            self.want_denoise_for_loupe(&mut s, PhotoId(photo));
            s.region_job(PhotoId(photo), fw, fh, window, flags & RENDER_NO_CROP == 0)
                .map(|job| from_the_exports_source(&mut s, job))
        };
        let at = grain1::apply::Window {
            origin_x: window.x,
            origin_y: window.y,
            full_w: fw,
            full_h: fh,
        };
        match job {
            Some(job) => self.run(
                job.with_stages(stages),
                mask,
                flags,
                request_id,
                Some((at, (window.w, window.h))),
            ),
            None => self.render_with(photo, mask, (full_w, full_h), flags, request_id, stages),
        }
    }

    /// `region`: where a window of the frame (a zoomed loupe) sits in it, and its size, for Film Grain.
    fn run(
        &self,
        mut job: RenderJob,
        mask: Option<u32>,
        flags: u32,
        request_id: u64,
        region: Option<(grain1::apply::Window, (usize, usize))>,
    ) -> Result<Rendered, String> {
        job = for_screen(job);
        if let Some(id) = mask {
            job = showing_mask(job, id)?;
        }
        let draft = flags & RENDER_DRAFT != 0;
        if draft {
            job = job.draft();
        }
        job.request_id = request_id;
        let photo = job.photo.0;
        let stages = job.stages.clone();
        let given = match &job.source {
            SourceRef::Loaded(d) => Some(decoded_bytes(d)),
            _ => None,
        };
        let result = job.run();
        // PERF-E: the source this render developed from (handed in, or loaded by it), for the fit caches' budget.
        if let (Some(stages), Some(bytes)) = (
            stages,
            given.or_else(|| result.loaded.as_ref().map(decoded_bytes)),
        ) {
            self.stages
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .note_source(photo, &stages, bytes);
        }
        self.lock().accept(&result);
        let gpu_fallback = result.gpu_fallback.is_some();
        let r = result.rendered?;
        let size = (r.image.width, r.image.height);
        let mut pixels: Vec<u8> = r.image.data.into_flattened();
        if flags & RENDER_NO_GRAIN == 0 && mask.is_none() {
            // (a window the engine can't render alone comes back as the whole frame: told by its size)
            let win = region
                .filter(|(_, asked)| *asked == size)
                .map_or(grain1::apply::Window::whole(size.0, size.1), |(at, _)| at);
            let grain = self.film_grain(photo, draft);
            film_grain::add(grain.as_ref(), &mut pixels, size, 4, win)?;
        }
        let h = &r.histogram;
        let channels = [&h.r, &h.g, &h.b, &h.luma];
        Ok(Rendered {
            width: size.0,
            height: size.1,
            gpu_fallback,
            pixels,
            histogram: channels.into_iter().flatten().copied().collect(),
            bins: channels.map(Vec::len),
        })
    }
}

/// LOUPE1: a raw the loupe shows at up to 2560 px would be developed from the engine's preview
/// source, the mosaic binned 2x2 (3x3 for X-Trans), and its clipped highlights rebuilt from those block means: a
/// saturated clipped halo then comes out paler than in the export, which develops the whole sensor. So such a job takes
/// the full source, as the export does (`Session::export_job`, under the same result key change); the engine keeps one
/// full original at a time, so the next photo's replaces it. Thumbnail-sized renders (preset tiles) keep their level.
fn from_the_exports_source(s: &mut Session, mut job: RenderJob) -> RenderJob {
    if job.level != SourceLevel::Preview {
        return job;
    }
    let Some(p) = s
        .catalog
        .photo(job.photo)
        .filter(|p| p.kind == MediaKind::Raw)
        .cloned()
    else {
        return job;
    };
    job.source = s.media.source_ref(&p, SourceLevel::Full);
    job.key ^= ((job.level as u64) << 60) ^ ((SourceLevel::Full as u64) << 60);
    job.level = SourceLevel::Full;
    job
}

/// Q1b: what the loupe's pictures need on top of the engine's loupe job.
///
/// They keep the engine's smooth (Mitchell) downscale (RIM1: the sharp Lanczos rang below black beside clipped
/// highlights). The engine's kept view render of the same edits (its view cache) is taken only at its own size (1%
/// either way): a larger one it would box-average down to the size asked for, softer than a render at that size. Then
/// this one renders, and the kept one stays as it is.
fn for_screen(mut job: RenderJob) -> RenderJob {
    let (w, h) = (job.request.max_w as f64, job.request.max_h as f64);
    let larger = job
        .view_cache
        .as_ref()
        .and_then(|(cache, key)| cache.get_at(job.cache_generation, *key))
        .is_some_and(|kept| {
            (w / kept.width.max(1) as f64).min(h / kept.height.max(1) as f64) < 0.99
        });
    if larger {
        job.view_cache = None;
    }
    job
}

/// `job` with its photo's mask `id` tinted over the picture. `with_overlay` also takes the photo's kept view render away
/// from the job, so this picture is neither read from it nor kept as it; the stage caches hold only what comes before the
/// overlay is drawn. The mask is looked for in the job's own settings, so it is the one this render draws.
fn showing_mask(job: RenderJob, id: u32) -> Result<RenderJob, String> {
    if !job.settings.masks.iter().any(|m| m.id == id) {
        return Err(format!("no mask {id}"));
    }
    let id =
        u16::try_from(id).map_err(|_| format!("mask {id} can't be shown: its id is too large"))?;
    Ok(job.with_overlay(Overlay::Mask {
        id,
        view: MaskView::Color,
        color: MASK_TINT,
        opacity: MASK_TINT_OPACITY,
    }))
}

pub struct Rendered {
    pub width: usize,
    pub height: usize,
    pub gpu_fallback: bool,
    pub pixels: Vec<u8>,
    pub histogram: Vec<u32>,
    /// Each channel's bin count (r, g, b, luma); the engine does not promise they are equal.
    pub bins: [usize; 4],
}

/// Masks step 2: why a mask command is refused before the engine sees it, if it is. Without an `id` the engine falls back
/// to its active mask, one per session, which may be another photo's or one of LightTable's own (Dodge, Burn, Lens Blur
/// Subject); an `id` that names no mask of the active photo the engine refuses itself. `mask.brushStroke` is not here: an
/// `id` it doesn't know makes a new mask, which the Dodge and Burn brushes rely on.
fn mask_refusal(id: &str, p: &Value) -> Option<Value> {
    if MASK_BY_ID.contains(&id) && !p.get("id").is_some_and(Value::is_u64) {
        return Some(err("BadParams", format!("`{id}` needs the mask's `id`")));
    }
    let kind = match id {
        "mask.add" => p.get("kind"),
        "mask.update" => p.get("shape").and_then(|s| s.get("kind")),
        _ => return None,
    };
    match kind.and_then(Value::as_str) {
        Some(k) if MASK_KINDS.contains(&k) => None,
        Some(k) => Some(err(
            "notAllowed",
            format!("a `{k}` mask is not one LightTable makes"),
        )),
        None => Some(err(
            "BadParams",
            format!("`{id}` needs the shape's `kind`, linear or radial"),
        )),
    }
}

/// Masks step 2B: `mask.update` replaces a shape whole, so over a brush component it would drop the Dodge or Burn strokes
/// in it, and over Lens Blur Subject's the subject. Only a linear or radial shape is replaced; a mask or component that is
/// not there is the engine's to refuse.
fn update_refusal(s: &Session, p: &Value) -> Option<Value> {
    let id = p.get("id").and_then(Value::as_u64)?;
    let component = p.get("component").and_then(Value::as_u64).unwrap_or(0);
    let settings = s.active().and_then(|photo| s.develop_of(photo))?;
    let mask = settings.masks.iter().find(|m| u64::from(m.id) == id)?;
    let shape = &mask.components.get(usize::try_from(component).ok()?)?.shape;
    (!matches!(shape, MaskShape::Linear { .. } | MaskShape::Radial { .. })).then(|| {
        err(
            "notAllowed",
            format!("mask {id} is not a linear or radial one, so its shape is left as it is"),
        )
    })
}

/// Masks step 2 (`mask_step2_tests`): `{id, to: "picture"|"mask", points: [[x, y], ...], crop?}` to `{points}`, each moved
/// from one frame to the other as the engine's own render maps it under the photo's current settings, or null where it has
/// no place there. Read only: nothing in the session changes.
///
/// - `mask`: the frame mask shapes are stored in. x is a fraction of the width and y of the height of the photo after its
///   quarter turns, before lens corrections, perspective, straighten, crop and flips; (0, 0) is its top left corner. (A
///   radial's `rx` and `ry` are fractions of that frame's long edge, not of its width and height.)
/// - `picture`: the picture as `lt_render` draws it. x is a fraction of its width and y of its height, (0, 0) the top left
///   corner of its top left pixel, whatever size it is drawn at. `crop` true (the default) is the cropped picture, false
///   the one `RENDER_NO_CROP` gives (flips still shown).
///
/// Points outside 0..1 are given as they are: a handle may lie outside the crop or the photo. Null is only for a point the
/// lens or perspective correction has no place for: far outside the photo, where a strong one folds over. With Remove
/// Chromatic Aberration on and no crop margin, the render tightens the crop by the fringe it measures in the pixels, which
/// this does not see (at most about 0.1% of the picture).
fn mask_points(s: &Session, p: &Value) -> Value {
    let Some(id) = p.get("id").and_then(Value::as_u64) else {
        return err("BadParams", "`id` is needed");
    };
    let to_picture = match p.get("to").and_then(Value::as_str) {
        Some("picture") => true,
        Some("mask") => false,
        _ => return err("BadParams", "`to` must be picture or mask"),
    };
    let crop = match p.get("crop") {
        None => true,
        Some(Value::Bool(b)) => *b,
        Some(_) => return err("BadParams", "`crop` must be true or false"),
    };
    let point = |v: &Value| match v.as_array()?.as_slice() {
        [x, y] => Some((x.as_f64()?, y.as_f64()?)),
        _ => None,
    };
    let Some(points) = p
        .get("points")
        .and_then(Value::as_array)
        .and_then(|a| a.iter().map(point).collect::<Option<Vec<_>>>())
    else {
        return err("BadParams", "`points` must be a list of [x, y]");
    };
    let Some(photo) = s.catalog.photo(PhotoId(id)) else {
        return err("notFound", "no such photo");
    };
    let (w, h) = (photo.width.max(1) as usize, photo.height.max(1) as usize);
    let lens = photo.embedded_lens.as_deref();
    let frame = Frame::with_lens(w, h, &photo.develop, crop, lens);
    // (every mask is on the photo: the engine moves an older one there whenever settings go in)
    let frame = frame.for_mask(true);
    // An output of 1 x 1 is the picture in fractions of its size.
    let (out_to_mask, mask_to_out) = (frame.out_to_mask(1, 1), frame.mask_to_out(1, 1));
    // A correction can fold over (a strong lens one past its turning point, a perspective past its horizon), and a point
    // there would land on the wrong side of the photo. So the way from the photo's middle to it must go only outwards.
    let to_corrected = frame.out_to_norm(1, 1);
    let folded = |in_picture| {
        const STEPS: usize = 64;
        let to = to_corrected.apply(in_picture);
        let (dx, dy) = (to.x - 0.5, to.y - 0.5);
        let along = |i: usize| {
            let mut p = to;
            let t = i as f64 / STEPS as f64;
            (p.x, p.y) = (0.5 + dx * t, 0.5 + dy * t);
            let q = frame.norm_to_mask(p);
            q.x * dx + q.y * dy
        };
        frame.mask_warp().is_some()
            // (at the middle itself, give or take the rounding, there is no way outwards to check)
            && dx.hypot(dy) > 1e-6
            && !(1..=STEPS).all(|i| along(i) > along(i - 1))
    };
    let moved: Vec<Value> = points
        .into_iter()
        .map(|(x, y)| {
            // (the engine's own point type, from a point of the frame: its crate is not one of ours)
            let mut at = frame.crop.rect.center();
            (at.x, at.y) = (x, y);
            let to = if to_picture {
                mask_to_out(at).filter(|q| !folded(*q))
            } else {
                (!folded(at)).then(|| out_to_mask.apply(at))
            };
            to.filter(|q| q.x.is_finite() && q.y.is_finite())
                .map_or(Value::Null, |q| json!([q.x, q.y]))
        })
        .collect();
    ok(json!({"points": moved}))
}

/// The engine's quarter turn of the photo turns its crop, masks and aspect lock but not its spots (v0.21.1 and v0.22.0,
/// `cmd/library/selection.rs` `rotate`), though spots live in the same oriented frame as masks. So the wrapper turns
/// them after it, as `mask_space::turn` turns a brush stroke: points through `Orientation::map(x, y, 1, 1)`, the source
/// offset as a vector, size and feather unchanged (a quarter turn keeps the long edge).
///
/// The engine also keeps the flips as they were, but it mirrors the output after orienting and cropping, so a kept
/// flip_h on a turned photo mirrors the other screen axis and the picture turns the wrong way (a square top right goes
/// top left on Rotate Right, not bottom right). Turning after a mirror is mirroring the other axis after the turn
/// (R * Fh = Fv * R for either quarter turn), so a single flip swaps axis; both or neither stay. The crop rect, masks
/// and spots live in the unflipped oriented frame and need nothing more. A photo with no spots and both or neither
/// flip is left exactly as the engine's rotate made it.
/// HEAL-UX-i2 (`frame_size_tests`): `{id, crop?}`, the size `render` at the photo's own size (0 x 0) comes back at,
/// with the crop on or (by default) off, worked out as the render fits its frame; nothing is rendered. A neural fill
/// renders only its stroke's region of that frame and records this size as its patch's basis.
fn frame_size(s: &Session, p: &Value) -> Value {
    let Some(id) = p.get("id").and_then(Value::as_u64) else {
        return err("BadParams", "`id` is needed");
    };
    let crop = match p.get("crop") {
        None => false,
        Some(Value::Bool(b)) => *b,
        Some(_) => return err("BadParams", "`crop` must be true or false"),
    };
    let Some(photo) = s.catalog.photo(PhotoId(id)) else {
        return err("notFound", "no such photo");
    };
    let (w, h) = (photo.width.max(1) as usize, photo.height.max(1) as usize);
    let long = w.max(h);
    let (fw, fh) = lightcraft_engine::pipeline::geometry::Frame::new(w, h, &photo.develop, crop)
        .fit(long, long);
    ok(json!({"width": fw, "height": fh}))
}

fn rotate(s: &mut Session, id: &str, p: &Value) -> Value {
    let cw = id == "photo.rotateRight";
    let targets = match s.targets(p) {
        Ok(t) => t,
        Err(e) => return err(&format!("{:?}", e.kind()), e),
    };
    let out = match s.execute(id, p) {
        Ok(v) => v,
        Err(e) => return err(&format!("{:?}", e.kind()), e),
    };
    let label = if cw { "Rotate Right" } else { "Rotate Left" };
    for photo in targets {
        let Some(before) = s.develop_of(photo) else {
            continue;
        };
        let one_flip = before.crop.flip_h != before.crop.flip_v;
        if before.spots.is_empty() && before.red_eye.is_empty() && !one_flip {
            continue;
        }
        let mut d = (*before).clone();
        if one_flip {
            (d.crop.flip_h, d.crop.flip_v) = (d.crop.flip_v, d.crop.flip_h);
        }
        for spot in &mut d.spots {
            for point in &mut spot.points {
                (point.x, point.y) = quarter_turn(point.x, point.y, cw);
            }
            if let Some(offset) = &mut spot.source_offset {
                (offset.x, offset.y) = if cw {
                    (-offset.y, offset.x)
                } else {
                    (offset.y, -offset.x)
                };
            }
        }
        // RE1: red eyes live in the same frame and the engine leaves them too; a quarter turn swaps an ellipse's radii.
        for eye in &mut d.red_eye {
            (eye.center.x, eye.center.y) = quarter_turn(eye.center.x, eye.center.y, cw);
            (eye.rx, eye.ry) = (eye.ry, eye.rx);
            if let Some(offset) = &mut eye.catchlight {
                (offset.x, offset.y) = if cw {
                    (-offset.y, offset.x)
                } else {
                    (offset.y, -offset.x)
                };
            }
        }
        if let Err(e) = s.set_develop(photo, d, label) {
            return err(&format!("{:?}", e.kind()), e);
        }
    }
    ok(out)
}

/// `Orientation::map` on the unit square for one quarter turn: clockwise (x, y) -> (1 - y, x), anticlockwise its inverse.
fn quarter_turn(x: f64, y: f64, cw: bool) -> (f64, f64) {
    if cw { (1.0 - y, x) } else { (y, 1.0 - x) }
}

/// `{id, settings}`: the photo's develop settings become exactly `settings` (an `lc:settings` JSON, read the way a
/// sidecar's is), so LightTable's reading of the sidecar is the source of truth, not what the engine imported.
fn replace_settings(s: &mut Session, p: &Value) -> Result<(), String> {
    let id = p
        .get("id")
        .and_then(Value::as_u64)
        .map(PhotoId)
        .ok_or("missing id")?;
    let settings = p.get("settings").ok_or("missing settings")?;
    let settings = DevelopSettings::from_untrusted_json(settings).map_err(|e| e.to_string())?;
    s.set_develop(id, settings, "LightTable")
        .map_err(|e| e.to_string())
}

/// `{id, path, sidecar?, defaultProfile?}`: the develop settings an import of `path` gives photo `id` (the engine's own reading, as
/// `library.import` does it): the photo's camera defaults, then what `sidecar` says (`lc:settings`, else its mapped
/// `crs:`), else what the raw at `path` carries in its own XMP. Read only: nothing in the session changes. Used for
/// an original LightTable reads no `lc:settings` for, so a byte-identical copy, which the engine keeps as one photo,
/// still gets its own sidecar's look. A sidecar that can't be read or parsed is an error, never the defaults.
fn look(s: &Session, p: &Value) -> Result<Value, String> {
    let id = p
        .get("id")
        .and_then(Value::as_u64)
        .map(PhotoId)
        .ok_or("missing id")?;
    let path = p
        .get("path")
        .and_then(Value::as_str)
        .ok_or("missing path")?;
    let photo = s.catalog.photo(id).ok_or("no such photo")?;
    let mut q = (**photo).clone();
    q.develop = Arc::new(q.camera_defaults());
    let target = lightcraft_engine::crs::Target::for_photo(&q);
    let (packet, data) = match p.get("sidecar").and_then(Value::as_str) {
        Some(sidecar) => {
            let text = std::fs::read_to_string(sidecar).map_err(|e| format!("{sidecar}: {e}"))?;
            let data = parse_sidecar(&text, target).map_err(|e| format!("{sidecar}: {e}"))?;
            (Some(text), Some(data))
        }
        // The raw's own XMP is not something a save writes over, so one that can't be parsed is left out.
        None => match read_packet(path, q.kind, s.sidecar_lookup(id)) {
            Some((packet, _)) => {
                let data = parse_sidecar(&packet, target).ok();
                (Some(packet), data)
            }
            None => (None, None),
        },
    };
    if let Some(data) = data {
        merge_into(&mut q, &data.with_file_orientation(path), "");
    }
    // LightTable's starting profile, only for a photo whose files say nothing about its look: neither the sidecar nor
    // the file's own XMP (asked even when a sidecar exists) holds `lc:settings` or any camera-raw property, whatever
    // prefix is bound to those namespaces (Lightroom's own default profile counts; a bare declaration does not).
    if let Some(profile) = p.get("defaultProfile").and_then(Value::as_str) {
        let in_file = in_file_xmp(path);
        if !says_a_look(packet.as_deref()) && !in_file.iter().any(|x| says_a_look(Some(x))) {
            Arc::make_mut(&mut q.develop).profile.id = profile.into();
        }
    }
    let mut v = q.develop.to_json();
    if let Some(o) = v.as_object_mut() {
        o.insert("process".into(), json!(q.develop.process));
    }
    Ok(v)
}

/// Whether an XMP packet names a look: `lc:settings`, or any property in the camera-raw namespace (read by URI, so
/// any prefix). A packet that can't be read counts as naming one, so the engine's own reading is kept.
fn says_a_look(packet: Option<&str>) -> bool {
    let Some(packet) = packet else { return false };
    let Ok(d) = lightcraft_meta::parse_xmp(packet) else {
        return true;
    };
    d.lc_settings.is_some()
        || d.properties
            .keys()
            .chain(d.values.keys())
            .any(|k| k.starts_with("crs:"))
}

/// The XMP inside the file itself (raw, DNG, TIFF, JPEG with its extended XMP), whether or not a sidecar exists.
fn in_file_xmp(path: &str) -> Vec<String> {
    let Ok(bytes) = std::fs::read(path) else {
        return Vec::new();
    };
    let e = lightcraft_meta::embedded(&bytes);
    e.xmp.into_iter().chain(e.xmp_extended).collect()
}

/// What `lt_render` hands to Swift: the buffers' own lengths travel with them, so `lt_image_free` never recomputes one.
fn image_of(r: Rendered, request_id: u64) -> *mut LtImage {
    let (Ok(width), Ok(height), Some(stride)) = (
        u32::try_from(r.width),
        u32::try_from(r.height),
        r.width.checked_mul(4).and_then(|s| u32::try_from(s).ok()),
    ) else {
        return image_error(request_id, "the picture is too large");
    };
    if r.height.checked_mul(stride as usize) != Some(r.pixels.len()) {
        return image_error(request_id, "the engine's picture is not the size it says");
    }
    let [r_bins, g_bins, b_bins, luma_bins] = r.bins.map(|n| u32::try_from(n).unwrap_or(0));
    let pixels_len = r.pixels.len();
    let histogram_len = r.histogram.len();
    Box::into_raw(Box::new(LtImage {
        width,
        height,
        stride,
        request_id,
        gpu_fallback: r.gpu_fallback,
        pixels: Box::into_raw(r.pixels.into_boxed_slice()) as *mut u8,
        pixels_len,
        histogram: Box::into_raw(r.histogram.into_boxed_slice()) as *mut u32,
        histogram_len,
        histogram_bins: [r_bins, g_bins, b_bins, luma_bins],
        error: std::ptr::null_mut(),
    }))
}

// ---------------------------------------------------------------- C ABI

#[repr(C)]
pub struct LtImage {
    pub width: u32,
    pub height: u32,
    pub stride: u32,
    pub request_id: u64,
    pub gpu_fallback: bool,
    /// RGBA8, sRGB display-encoded, `pixels_len` bytes (`stride * height`); null on error.
    pub pixels: *mut u8,
    pub pixels_len: usize,
    /// `histogram_len` counts: r, g, b, then luma, each `histogram_bins[channel]` long.
    pub histogram: *mut u32,
    pub histogram_len: usize,
    pub histogram_bins: [u32; 4],
    /// Null on success, else a C string freed with the image.
    pub error: *mut c_char,
}

fn text_of(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    // SAFETY: Swift passes a NUL-terminated string that outlives the call.
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

fn json_of(p: *const c_char) -> Result<Value, Value> {
    let s = text_of(p);
    if s.trim().is_empty() {
        return Ok(json!({}));
    }
    serde_json::from_str(&s).map_err(|e| err("badJson", e))
}

fn to_c(v: &Value) -> *mut c_char {
    // JSON text never holds a NUL byte (serde_json escapes it).
    CString::new(v.to_string()).unwrap_or_default().into_raw()
}

fn image_error(request_id: u64, msg: &str) -> *mut LtImage {
    Box::into_raw(Box::new(LtImage {
        width: 0,
        height: 0,
        stride: 0,
        request_id,
        gpu_fallback: false,
        pixels: std::ptr::null_mut(),
        pixels_len: 0,
        histogram: std::ptr::null_mut(),
        histogram_len: 0,
        histogram_bins: [0; 4],
        error: CString::new(msg.replace('\0', " "))
            .unwrap_or_default()
            .into_raw(),
    }))
}

// # Safety, for every `unsafe extern "C"` function below: each `*const c_char` is null or a NUL-terminated string
// that lives for the call; each handle and image pointer is null or one this crate returned and not yet freed;
// a `*_free` function is called once per pointer.

/// Null on failure. Free with `lt_session_free`.
///
/// # Safety
/// See the note above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_session_new(config_json: *const c_char) -> *mut LtSession {
    catch_unwind(|| {
        let config = json_of(config_json).unwrap_or_else(|_| json!({}));
        Box::into_raw(Box::new(new_session(&config)))
    })
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_session_free(h: *mut LtSession) {
    if !h.is_null() {
        // SAFETY: `h` came from `lt_session_new` and Swift frees it once.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(h) })));
    }
}

/// Starts creating the GPU device and compiling its kernels on a background thread (once per process).
#[unsafe(no_mangle)]
pub extern "C" fn lt_gpu_warm_up() {
    let _ = catch_unwind(lightcraft_engine::gpu::warm_up);
}

/// Free with `lt_string_free`.
///
/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_execute(
    h: *mut LtSession,
    command: *const c_char,
    params_json: *const c_char,
) -> *mut c_char {
    let v = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `h` is null or a live handle from `lt_session_new`; Swift keeps it alive across the call.
        let Some(h) = (unsafe { h.as_ref() }) else {
            return err("badHandle", "no engine");
        };
        match json_of(params_json) {
            Ok(p) => h.execute(&text_of(command), &p),
            Err(e) => e,
        }
    }))
    .unwrap_or_else(|e| err("panic", panic_text(e)));
    to_c(&v)
}

/// LL-a: `progress(ctx, done, total)` after each frame is read into the stack; false cancels.
pub type LtStackProgress = Option<unsafe extern "C" fn(*mut std::ffi::c_void, u32, u32) -> bool>;

/// LL-a (stack.rs): a Lighten or Average stack of `params_json` `{sources, mode, target, colourFrom?}`, written as a
/// new 16-bit linear DNG. Needs no session. Free with `lt_string_free`.
///
/// # Safety
/// See the note above `lt_session_new`; `progress` is null or a function that may be called with `ctx` from this
/// thread until the call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_stack(
    params_json: *const c_char,
    progress: LtStackProgress,
    ctx: *mut std::ffi::c_void,
) -> *mut c_char {
    let v = catch_unwind(AssertUnwindSafe(|| match json_of(params_json) {
        Ok(p) => stack::stack(&p, &mut |done, total| match progress {
            // SAFETY: the caller's function, with the context it gave, on this thread during the call.
            Some(f) => unsafe { f(ctx, done, total) },
            None => true,
        }),
        Err(e) => e,
    }))
    .unwrap_or_else(|e| err("panic", panic_text(e)));
    to_c(&v)
}

/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_string_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: `s` came from `CString::into_raw` in this crate and is freed once.
        drop(unsafe { CString::from_raw(s) });
    }
}

/// Free with `lt_image_free`. `max_w` or `max_h` 0: the photo's own size.
///
/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_render(
    h: *mut LtSession,
    photo_id: u64,
    max_w: u32,
    max_h: u32,
    flags: u32,
    request_id: u64,
) -> *mut LtImage {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: as in `lt_execute`.
        let Some(h) = (unsafe { h.as_ref() }) else {
            return image_error(request_id, "no engine");
        };
        match h.render(photo_id, max_w, max_h, flags, request_id) {
            Err(e) => image_error(request_id, &e),
            Ok(r) => image_of(r, request_id),
        }
    }))
    .unwrap_or_else(|e| image_error(request_id, &panic_text(e)))
}

/// Only the window `x, y, w, h` of the frame drawn at `full_w x full_h`; the whole frame at that size when the window
/// is all of it or can't be rendered alone. Free with `lt_image_free`.
///
/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn lt_render_region(
    h: *mut LtSession,
    photo_id: u64,
    full_w: u32,
    full_h: u32,
    x: u32,
    y: u32,
    w: u32,
    height: u32,
    flags: u32,
    request_id: u64,
) -> *mut LtImage {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: as in `lt_execute`.
        let Some(s) = (unsafe { h.as_ref() }) else {
            return image_error(request_id, "no engine");
        };
        match s.render_region(
            photo_id,
            (full_w, full_h),
            (x, y, w, height),
            flags,
            request_id,
        ) {
            Err(e) => image_error(request_id, &e),
            Ok(r) => image_of(r, request_id),
        }
    }))
    .unwrap_or_else(|e| image_error(request_id, &panic_text(e)))
}

/// Masks step 2: `lt_render` with mask `mask_id` of the photo's shown (`LtSession::render_mask`). Free with
/// `lt_image_free`.
///
/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_render_mask(
    h: *mut LtSession,
    photo_id: u64,
    mask_id: u32,
    max_w: u32,
    max_h: u32,
    flags: u32,
    request_id: u64,
) -> *mut LtImage {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: as in `lt_execute`.
        let Some(s) = (unsafe { h.as_ref() }) else {
            return image_error(request_id, "no engine");
        };
        match s.render_mask(photo_id, Some(mask_id), (max_w, max_h), flags, request_id) {
            Err(e) => image_error(request_id, &e),
            Ok(r) => image_of(r, request_id),
        }
    }))
    .unwrap_or_else(|e| image_error(request_id, &panic_text(e)))
}

/// Masks step 2: `lt_render_region` with mask `mask_id` of the photo's shown. Free with `lt_image_free`.
///
/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn lt_render_region_mask(
    h: *mut LtSession,
    photo_id: u64,
    mask_id: u32,
    full_w: u32,
    full_h: u32,
    x: u32,
    y: u32,
    w: u32,
    height: u32,
    flags: u32,
    request_id: u64,
) -> *mut LtImage {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: as in `lt_execute`.
        let Some(s) = (unsafe { h.as_ref() }) else {
            return image_error(request_id, "no engine");
        };
        match s.render_region_mask(
            photo_id,
            Some(mask_id),
            (full_w, full_h),
            (x, y, w, height),
            flags,
            request_id,
        ) {
            Err(e) => image_error(request_id, &e),
            Ok(r) => image_of(r, request_id),
        }
    }))
    .unwrap_or_else(|e| image_error(request_id, &panic_text(e)))
}

pub const GRAIN_OK: i32 = 0;
pub const GRAIN_NO_ENGINE: i32 = -1;
pub const GRAIN_BAD_BUFFER: i32 = -2;
pub const GRAIN_PANIC: i32 = -3;

/// G1b: adds photo `photo_id`'s Film Grain, in place, to `buf`: `h` rows of `w` pixels of `channels` (3, or 4 with
/// alpha left alone) display-encoded samples of `bits` (8, or 16 native-endian), rows `stride` bytes apart, which is
/// the window at `origin_x, origin_y` of an output frame `full_w x full_h`. The same grain the engine's render and
/// export add (film_grain.rs). `GRAIN_OK` also when the photo has none.
///
/// # Safety
/// See the note above `lt_session_new`; and `buf` is null or holds at least `(h - 1) * stride + w * channels * bits / 8`
/// bytes (16-bit: aligned to 2) that nothing else touches during the call.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn lt_grain_apply(
    h: *mut LtSession,
    photo_id: u64,
    buf: *mut std::ffi::c_void,
    w: u32,
    height: u32,
    stride: u32,
    bits: u32,
    channels: u32,
    origin_x: u32,
    origin_y: u32,
    full_w: u32,
    full_h: u32,
) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: as in `lt_execute`.
        let Some(s) = (unsafe { h.as_ref() }) else {
            return GRAIN_NO_ENGINE;
        };
        let (w, rows, stride, channels) = (
            w as usize,
            height as usize,
            stride as usize,
            channels as usize,
        );
        let bytes = match bits {
            8 => 1,
            16 => 2,
            _ => return GRAIN_BAD_BUFFER,
        };
        let len = rows.checked_sub(1).map_or(Some(0), |last| {
            last.checked_mul(stride)?
                .checked_add(w.checked_mul(channels)?.checked_mul(bytes)?)
        });
        let (Some(len), false) = (len, buf.is_null()) else {
            return GRAIN_BAD_BUFFER;
        };
        if !stride.is_multiple_of(bytes) || !(buf as usize).is_multiple_of(bytes) {
            return GRAIN_BAD_BUFFER;
        }
        let win = grain1::apply::Window {
            origin_x: origin_x as usize,
            origin_y: origin_y as usize,
            full_w: full_w as usize,
            full_h: full_h as usize,
        };
        let Some(grain) = s.film_grain(photo_id, false) else {
            return GRAIN_OK;
        };
        let done = if bytes == 1 {
            // SAFETY: the caller gives `len` bytes at `buf`, untouched by anything else during the call.
            let buf = unsafe { std::slice::from_raw_parts_mut(buf as *mut u8, len) };
            grain1::apply::apply(&grain, buf, w, rows, stride, channels, win)
        } else {
            // SAFETY: as above, and `buf` is aligned for u16 (checked); `len` is even as `stride` and the row are.
            let buf = unsafe { std::slice::from_raw_parts_mut(buf as *mut u16, len / 2) };
            grain1::apply::apply(&grain, buf, w, rows, stride / 2, channels, win)
        };
        if done.is_ok() {
            GRAIN_OK
        } else {
            GRAIN_BAD_BUFFER
        }
    }))
    .unwrap_or(GRAIN_PANIC)
}

/// # Safety
/// See the note above `lt_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lt_image_free(img: *mut LtImage) {
    if img.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `img` and its buffers came from `image_of` or `image_error` (boxed slices of exactly the stored
        // lengths), freed once.
        let img = unsafe { Box::from_raw(img) };
        unsafe {
            if !img.pixels.is_null() {
                drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(
                    img.pixels,
                    img.pixels_len,
                )));
            }
            if !img.histogram.is_null() {
                drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(
                    img.histogram,
                    img.histogram_len,
                )));
            }
            lt_string_free(img.error);
        }
    }));
}
