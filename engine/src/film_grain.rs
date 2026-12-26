//! G1b: Film Grain (GRAIN1, `grain1`) wired into the wrapper.
//!
//! Each photo's settings live here, in the session, set by `lt.grain {id, grain|null}` (Swift sends them with
//! `lt.replaceSettings`; the engine never sees them, and `lc:settings` never holds them). Grain is the last pixel step:
//! `lt_render` and `lt_render_region` add it to their picture unless asked not to (`RENDER_NO_GRAIN`), after the
//! engine's histogram; an export adds it to each strip at its rows of the output frame, or to the whole picture before
//! it is encoded; a held export renders without it (Swift composites first, then calls `lt_grain_apply`), and the
//! `pixels` re-encode adds it before it encodes.

use serde_json::{Value, json};

use crate::grain1::apply::{ApplyError, Sample, Window, apply};
use crate::grain1::model::{Grain1, GrainParams};
use crate::{LtSession, err, ok};

/// `{amount, size, roughness, colour, tone, iso, seed}`, each optional (the model's defaults), other keys ignored;
/// `null`: no Film Grain.
pub(crate) fn params_of(v: &Value) -> Result<Option<GrainParams>, String> {
    if v.is_null() {
        return Ok(None);
    }
    let Some(o) = v.as_object() else {
        return Err("`grain` must be an object or null".into());
    };
    let mut p = GrainParams::default();
    for (key, slot) in [
        ("amount", &mut p.amount),
        ("size", &mut p.size),
        ("roughness", &mut p.roughness),
        ("colour", &mut p.colour),
        ("tone", &mut p.tone),
    ] {
        if let Some(n) = o.get(key) {
            *slot = n
                .as_f64()
                .ok_or_else(|| format!("`grain.{key}` must be a number"))?;
        }
    }
    for (key, slot) in [("iso", &mut p.iso), ("seed", &mut p.seed)] {
        if let Some(n) = o.get(key) {
            *slot = n
                .as_u64()
                .and_then(|n| u32::try_from(n).ok())
                .ok_or_else(|| format!("`grain.{key}` must be a whole number below 2^32"))?;
        }
    }
    Ok(Some(p))
}

impl LtSession {
    /// `lt.grain {id, grain}`: photo `id`'s Film Grain becomes `grain` (`null` removes it).
    pub(crate) fn set_grain(&self, p: &Value) -> Value {
        let Some(id) = p.get("id").and_then(Value::as_u64) else {
            return err("BadParams", "missing id");
        };
        let grain = match params_of(p.get("grain").unwrap_or(&Value::Null)) {
            Ok(g) => g,
            Err(e) => return err("BadParams", e),
        };
        if self
            .lock()
            .catalog
            .photo(lightcraft_engine::catalog::PhotoId(id))
            .is_none()
        {
            return err("NotFound", "no such photo");
        }
        let mut all = self.grain.lock().unwrap_or_else(|e| e.into_inner());
        match grain {
            Some(g) => all.insert(id, g),
            None => all.remove(&id),
        };
        ok(json!({}))
    }

    /// Photo `photo`'s Film Grain ready to apply, or `None` when it adds nothing. `draft`: Colour 0, the cheaper mono
    /// fields (a 2048 px drag at Colour 50 is 15 ms against an 8 ms budget).
    pub(crate) fn film_grain(&self, photo: u64, draft: bool) -> Option<Grain1> {
        let mut p = *self
            .grain
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&photo)?;
        if draft {
            p.colour = 0.0;
        }
        Grain1::new(&p)
    }
}

/// Adds `grain` (if any) to `buf`, `h` rows of `w` pixels of `channels` samples packed tight, at `win`.
pub(crate) fn add<T: Sample>(
    grain: Option<&Grain1>,
    buf: &mut [T],
    (w, h): (usize, usize),
    channels: usize,
    win: Window,
) -> Result<(), String> {
    let Some(g) = grain else { return Ok(()) };
    apply(g, buf, w, h, w * channels, channels, win).map_err(|e| why(&e))
}

pub(crate) fn why(e: &ApplyError) -> String {
    format!("Film Grain could not be added: {e:?}")
}
