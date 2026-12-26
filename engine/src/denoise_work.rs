//! DN1: an export of a photo with Denoise on.
//!
//! The engine keeps the denoised picture an export is made from only in a library on disk (`<library>/denoise/`), and
//! LightTable never opens one. So the session gets an in-memory library at creation (nothing of it is written), and
//! while an export is set up that library's folder is lent as LightTable's own work folder (`denoiseWorkDir`). The job
//! keeps the picture's path it was given; the folder is taken back before the lock is let go, so nothing else (profile
//! imports, the loupe) ever sees a library on disk. The folder keeps the pictures of the last photo exported only, so
//! its low-res copy right after reuses them; it is emptied at start and when another photo is exported.
//!
//! DN2: the loupe shows Classic Denoise too. A render of a photo with a Denoise amount whose
//! denoised picture is not in the engine's index yet asks for it as an export would (the folder lent the same way), and
//! the render makes it when it runs. The folder still keeps one photo's pictures: the last one exported or looked at.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use lightcraft_engine::Session;
use lightcraft_engine::catalog::{MemStore, PhotoId, Source};
use lightcraft_engine::library::LibraryStores;
use lightcraft_engine::media::{MakeProduct, SourceRef};
use lightcraft_engine::pipeline::{OutputDepth, OutputSpace};

/// What `library.info` would show as the in-memory library's place.
const IN_MEMORY: &str = "(LightTable, in memory)";

/// The engine's folders inside a library that an export can fill: denoised pictures, and AI Defringe corrections it
/// makes (`aidefringe.rs` `DIR`, private there). Only these are emptied, never the work folder itself.
const MADE: [&str; 2] = [lightcraft_engine::denoise::DIR, "ai-defringe"];

pub(crate) struct DenoiseWork {
    dir: PathBuf,
    /// The original whose pictures the folder holds.
    last: Mutex<Option<String>>,
    /// DN2: photos whose denoised picture a loupe render could not make; they are shown without it from then on.
    loupe_failed: Arc<Mutex<HashSet<u64>>>,
}

impl DenoiseWork {
    /// Opens the in-memory library in `s`, a session nothing has been read into yet (opening one replaces the catalog
    /// and the profiles read), and empties what an earlier run left in `dir`.
    pub(crate) fn open(s: &mut Session, dir: PathBuf) -> Option<Self> {
        let stores = LibraryStores {
            dir: IN_MEMORY.into(),
            catalog: Box::new(MemStore::new()),
            files: Box::new(MemStore::new()),
            on_disk: false,
        };
        s.open_library_in(stores, false).ok()?;
        empty(&dir);
        Some(Self {
            dir,
            last: Mutex::new(None),
            loupe_failed: Arc::default(),
        })
    }

    /// DN2: before a loupe render of photo `id` is set up, under the session's lock. With a Denoise amount above 0 and
    /// no denoised picture in the index, the export's way of asking for one is used and the result put in the index, so
    /// the render makes the picture (once: the engine serialises makes of one picture and skips one already made) and
    /// mixes it in. A make that fails renders the photo plain, as before, and is not tried again for that photo.
    pub(crate) fn want_for_loupe(&self, s: &mut Session, id: PhotoId) {
        let failed = self
            .loupe_failed
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .contains(&id.0);
        if failed {
            if s.media.denoise.remove(id) {
                s.media.forget(id);
            }
            return;
        }
        let Some(photo) = s.catalog.photo(id) else {
            return;
        };
        if photo.develop.denoise_amount() <= 0.0 || s.media.denoise.spec(id).is_some() {
            return;
        }
        let original = match &photo.source {
            Source::File { path } => Some(path.clone()),
            _ => None,
        };
        // A 1 x 1 export job: only its source is wanted, nothing is rendered here.
        let job = self.lend(s, original.as_deref(), |s| {
            s.export_job(id, 1, 1, OutputSpace::Srgb, OutputDepth::U8)
        });
        let Ok(job) = job else { return };
        let SourceRef::File {
            denoise: Some((mut spec, _)),
            ..
        } = job.source
        else {
            return;
        };
        if let Some(make) = spec.make.take() {
            let failed = self.loupe_failed.clone();
            let tolerant: MakeProduct = Arc::new(move || {
                make().or_else(|_| {
                    failed
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .insert(id.0);
                    Ok(false)
                })
            });
            spec.make = Some(tolerant);
        }
        s.media.denoise.set(id, spec);
        s.media.forget(id);
    }

    /// Runs `setup` (which prepares the export of the photo whose original is `original`) with the work folder lent as
    /// the library's folder on disk.
    pub(crate) fn lend<T>(
        &self,
        s: &mut Session,
        original: Option<&str>,
        setup: impl FnOnce(&mut Session) -> T,
    ) -> T {
        {
            let mut last = self.last.lock().unwrap_or_else(|e| e.into_inner());
            if last.as_deref() != original {
                empty(&self.dir);
                *last = original.map(String::from);
            }
        }
        place(s, true, self.dir.clone());
        let out = setup(s);
        place(s, false, IN_MEMORY.into());
        out
    }
}

fn place(s: &mut Session, on_disk: bool, dir: PathBuf) {
    if let Some(library) = s.library.as_mut() {
        library.on_disk = on_disk;
        library.dir = dir;
    }
}

fn empty(dir: &Path) {
    for made in MADE {
        let _ = std::fs::remove_dir_all(dir.join(made));
    }
}
