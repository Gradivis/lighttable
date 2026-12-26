//! DF1: AI Defringe with a model the user put in LightTable's own folder.
//!
//! LightTable never gets a model: The user drops an `.onnx` (with or without the engine's `defringe-model.json` beside it)
//! into the folder the session was given (`defringeModelsDir`). The first ask after that installs it through the engine's
//! own `aidefringe::install`, which checks the file and runs it once, and writes only inside that folder's `installed/`.
//! None of the engine's `aiDefringe.*` commands is let through: `lt.aiDefringe` is the one way in.

use std::path::{Path, PathBuf};
use std::time::SystemTime;

use lightcraft_engine::aidefringe::{self, PhotoState};
use serde_json::{Value, json};

use crate::{LtSession, ok};

/// The models folder of a session given none: an absolute folder that never holds a model, so the engine never falls
/// back to LightCraft's own (`$LIGHTCRAFT_DEFRINGE_MODELS` or its config folder).
pub(crate) const NO_MODELS: &str = "/var/empty/lighttable-no-defringe-models";

/// A dropped file that could not be installed, so it is not tried again on every ask until it changes.
pub(crate) type FailedInstall = Option<((PathBuf, u64, Option<SystemTime>), String)>;

/// The `.onnx` files directly in `dir` (not hidden), by name.
fn dropped_models(dir: &Path) -> Vec<PathBuf> {
    let mut files: Vec<PathBuf> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|f| {
            f.is_file()
                && f.extension()
                    .is_some_and(|x| x.eq_ignore_ascii_case("onnx"))
                && !f
                    .file_name()
                    .is_some_and(|n| n.to_string_lossy().starts_with('.'))
        })
        .collect();
    files.sort();
    files
}

impl LtSession {
    /// Installs the first dropped model when none is installed. True when one was installed now.
    fn install_dropped_defringe_model(&self) -> bool {
        let Some(dir) = &self.defringe_models_dir else {
            return false;
        };
        if aidefringe::installed(dir).is_some() {
            return false;
        }
        let mut failed = self
            .defringe_install_failed
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let Some(file) = dropped_models(dir).into_iter().next() else {
            *failed = None;
            return false;
        };
        let meta = std::fs::metadata(&file).ok();
        let stamp = (
            file.clone(),
            meta.as_ref().map_or(0, |m| m.len()),
            meta.and_then(|m| m.modified().ok()),
        );
        if failed.as_ref().is_some_and(|(s, _)| *s == stamp) {
            return false;
        }
        // Licensing is not asked about (a personal app, the decision): what the engine's inspect says is accepted.
        match aidefringe::inspect(&file).and_then(|m| aidefringe::install(&file, dir, &m)) {
            Ok(_) => {
                *failed = None;
                true
            }
            Err(e) => {
                *failed = Some((stamp, e));
                false
            }
        }
    }

    /// `{make?: bool}` → `{runtime, model: {name, version, file} | null, dir: abs | null, error: text | null,
    /// photo?: {state: off | noModel | ready | running | failed | waiting, …}}` for the active photo. With `make`, a
    /// missing correction of the active photo is made now, on this thread, holding the session (the editor's first
    /// picture of a photo with AI Defringe on waits for it; it stays in memory after).
    pub(crate) fn ai_defringe(&self, p: &Value) -> Value {
        let installed_now = self.install_dropped_defringe_model();
        let mut s = self.lock();
        if installed_now {
            s.set_aidefringe_models_dir(Some(self.models_dir_or_none()));
            self.defringe_make_failed
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clear();
        }
        let model = s
            .aidefringe_model()
            .map(|m| json!({"name": m.name, "version": m.version, "file": m.file}));
        let error = self
            .defringe_install_failed
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .map(|f| f.1.clone());
        let mut out = json!({
            "runtime": aidefringe::runtime_available(),
            "model": model,
            "dir": self.defringe_models_dir.as_ref().map(|d| d.display().to_string()),
            "error": error,
        });
        let Some(id) = s.active() else { return ok(out) };
        let mut made = self
            .defringe_make_failed
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if p.get("make").and_then(Value::as_bool) == Some(true)
            && s.aidefringe_state(id) == PhotoState::Waiting
            && !made.contains_key(&id.0)
            && let Err(e) = s.aidefringe_make_now(id)
        {
            made.insert(id.0, e);
        }
        let mut photo = serde_json::to_value(s.aidefringe_state(id)).unwrap_or(Value::Null);
        // The engine records only a background job's failure: a correction made here that failed says so too.
        if photo["state"] == "waiting"
            && let Some(e) = made.get(&id.0)
        {
            photo = json!({"state": "failed", "error": e});
        }
        out["photo"] = photo;
        ok(out)
    }

    pub(crate) fn models_dir_or_none(&self) -> PathBuf {
        self.defringe_models_dir
            .clone()
            .unwrap_or_else(|| PathBuf::from(NO_MODELS))
    }
}
