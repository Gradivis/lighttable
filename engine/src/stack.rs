//! LL-a: Lighten and Average stacks of photos taken from a tripod.
//!
//! Each source is read as the engine's merge does (`lightcraft_merge::load_frame_with`: scene-linear camera RGB, before
//! white balance and develop), and folded into one accumulator as it arrives: Lighten keeps the per-channel maximum
//! (Photoshop's Lighten), Average the sum, divided at the end. So only the accumulator and one frame are ever in memory.
//! The result is a 16-bit linear DNG (`DngSamples::U16`) with the first source's colour, orientation, metadata and lens
//! corrections, an editable original. No alignment: frames that differ in size, camera or orientation are refused.
//!
//! A RAW without colour matrices of its own (CR2, RAF) opens in the engine with a colour fitted to its embedded JPEG;
//! `colourFrom` names the engine's own DNG of the first source (`lt.cameraColourDng`), whose colour tags every frame
//! takes, so the stack develops as its first source does.

use std::path::{Path, PathBuf};
use std::time::Instant;

use lightcraft_merge::{DngSamples, Frame, load_frame_with, write_linear_dng};
use serde_json::{Value, json};

use crate::{err, ok};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Mode {
    Lighten,
    Average,
}

/// `{sources: [abs], mode: "lighten"|"average", target: abs .dng, colourFrom?: abs .dng}`. `target` is the name wanted;
/// a taken one becomes `<stem>-2.dng`, `<stem>-3.dng`… (never replaced). `progress(done, total)` is called after each
/// frame is folded in; false cancels. Answers `{path, width, height, frames, mode, ms}`.
pub(crate) fn stack(p: &Value, progress: &mut dyn FnMut(u32, u32) -> bool) -> Value {
    let sources: Vec<PathBuf> = p
        .get("sources")
        .and_then(Value::as_array)
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .map(PathBuf::from)
                .collect()
        })
        .unwrap_or_default();
    if sources.len() < 2 {
        return err("refused", "A stack needs at least two photos.");
    }
    if sources.iter().any(|s| !s.is_absolute()) {
        return err("BadParams", "`sources` must be absolute paths");
    }
    let mode = match p.get("mode").and_then(Value::as_str).unwrap_or("lighten") {
        "lighten" => Mode::Lighten,
        "average" => Mode::Average,
        other => return err("BadParams", format!("unknown stack mode `{other}`")),
    };
    let Some(target) = p.get("target").and_then(Value::as_str).map(PathBuf::from) else {
        return err("BadParams", "a stack needs a `target`");
    };
    let named = target.is_absolute()
        && target
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("dng"));
    if !named || !target.parent().is_some_and(Path::is_dir) {
        return err(
            "refused",
            "`target` must be an absolute path to a .dng in a folder that exists",
        );
    }
    let colour = match p.get("colourFrom").and_then(Value::as_str) {
        None => None,
        Some(path) => match std::fs::read(path)
            .map_err(|e| e.to_string())
            .and_then(|b| lightcraft_raw::decode(&b).map_err(|e| e.to_string()))
        {
            Ok(raw) => Some(raw.color),
            Err(e) => return err("failed", format!("could not read the colour DNG: {e}")),
        },
    };
    let started = Instant::now();
    let made = match fold(&sources, mode, colour.as_ref(), progress) {
        Ok(m) => m,
        Err(Problem::Cancelled) => return err("cancelled", "The stack was cancelled."),
        Err(Problem::Refused(e)) => return err("refused", e),
        Err(Problem::Failed(e)) => return err("failed", e),
    };
    let (width, height) = (made.image.width, made.image.height);
    let mut metadata = made.metadata.clone();
    metadata.software = Some("LightTable".into());
    let word = if mode == Mode::Lighten {
        "Lighten"
    } else {
        "Average"
    };
    metadata.caption = Some(format!("{word} stack of {} photos", sources.len()));
    let dng = match write_linear_dng(
        &made.image,
        &made.color,
        made.orientation,
        &metadata,
        made.baseline_exposure,
        DngSamples::U16,
        &made.lens,
    ) {
        Ok(d) => d,
        Err(e) => return err("failed", e.to_string()),
    };
    drop(made);
    let written =
        lightcraft_engine::catalog::safe_file::write_new_unique(&mut names(&target), &dng);
    match written {
        Ok(path) => ok(json!({
            "path": path.to_string_lossy(),
            "width": width,
            "height": height,
            "frames": sources.len(),
            "mode": word.to_lowercase(),
            "ms": started.elapsed().as_millis() as u64,
        })),
        Err(e) => err("failed", format!("{}: {e}", target.display())),
    }
}

enum Problem {
    Cancelled,
    Refused(String),
    Failed(String),
}

/// `target`, then `<stem>-2.dng`, `<stem>-3.dng`… beside it.
fn names(target: &Path) -> impl Iterator<Item = PathBuf> {
    let dir = target.parent().unwrap_or(Path::new("")).to_path_buf();
    let stem = target
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "stack".into());
    (1u32..10_000).map(move |n| {
        if n == 1 {
            dir.join(format!("{stem}.dng"))
        } else {
            dir.join(format!("{stem}-{n}.dng"))
        }
    })
}

/// The camera a frame says it came from, for the "same camera" check.
fn camera(f: &Frame) -> (Option<String>, Option<String>, bool) {
    (
        f.metadata.make.clone().map(|s| s.trim().to_string()),
        f.metadata.model.clone().map(|s| s.trim().to_string()),
        f.raw,
    )
}

/// Every source folded into the first one's frame (its pixels the accumulator).
fn fold(
    sources: &[PathBuf],
    mode: Mode,
    colour: Option<&lightcraft_raw::ColorData>,
    progress: &mut dyn FnMut(u32, u32) -> bool,
) -> Result<Frame, Problem> {
    let total = sources.len() as u32;
    let starting = |_: &mut lightcraft_raw::RawImage, _: &[u8]| colour.cloned();
    let mut acc: Option<Frame> = None;
    for (i, path) in sources.iter().enumerate() {
        let name = path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default();
        let bytes = std::fs::read(path).map_err(|e| Problem::Failed(format!("{name}: {e}")))?;
        let frame = load_frame_with(&bytes, None, false, &starting)
            .map_err(|e| Problem::Failed(format!("{name}: {e}")))?;
        drop(bytes);
        match acc.as_mut() {
            None => acc = Some(frame),
            Some(a) => {
                if (frame.width(), frame.height()) != (a.width(), a.height()) {
                    return Err(Problem::Refused(format!(
                        "{name} is a different size from the first photo, so they can't be stacked."
                    )));
                }
                if camera(&frame) != camera(a) {
                    return Err(Problem::Refused(format!(
                        "{name} is from a different camera from the first photo, so they can't be stacked."
                    )));
                }
                if frame.orientation != a.orientation {
                    return Err(Problem::Refused(format!(
                        "{name} is turned differently from the first photo, so they can't be stacked."
                    )));
                }
                combine(mode, &mut a.image.data, &frame.image.data);
            }
        }
        if !progress(i as u32 + 1, total) {
            return Err(Problem::Cancelled);
        }
    }
    let mut acc = acc.ok_or_else(|| Problem::Failed("no photos".into()))?;
    if mode == Mode::Average {
        finish_average(&mut acc.image.data, total);
    }
    Ok(acc)
}

/// Folds `frame` into `acc`: the per-channel maximum (Lighten) or the running sum (Average).
fn combine(mode: Mode, acc: &mut [[f32; 3]], frame: &[[f32; 3]]) {
    let into = acc.iter_mut().zip(frame.iter());
    match mode {
        Mode::Lighten => {
            into.for_each(|(a, f)| *a = [a[0].max(f[0]), a[1].max(f[1]), a[2].max(f[2])])
        }
        Mode::Average => into.for_each(|(a, f)| *a = [a[0] + f[0], a[1] + f[1], a[2] + f[2]]),
    }
}

fn finish_average(sum: &mut [[f32; 3]], frames: u32) {
    let n = frames as f32;
    sum.iter_mut().for_each(|p| *p = p.map(|v| v / n));
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use serde_json::json;

    use super::stack;
    use crate::tests::scratch;

    /// Three public raw.pixls.us samples from one camera (LT_STACK_SAMPLES, a folder); `None` skips the test.
    fn samples() -> Option<Vec<PathBuf>> {
        let dir = std::env::var_os("LT_STACK_SAMPLES")
            .map(PathBuf::from)
            .unwrap_or_else(|| crate::tests::samples_dir().join("lt-camcheck/samples"));
        let files: Vec<PathBuf> = [
            "canon-r6m2-img_0346-raw-normal-full.cr3",
            "canon-r6m2-img_0351-raw-dual-full.cr3",
            "canon-r6m2-img_0361-craw-normal-full.cr3",
        ]
        .iter()
        .map(|n| dir.join(n))
        .collect();
        files
            .into_iter()
            .map(|f| crate::tests::real_file(f, "LT_STACK_SAMPLES"))
            .collect()
    }

    fn peak_rss_mb() -> f64 {
        // SAFETY: `rusage` is plain integers, for which all zeroes is a valid value.
        let mut u: libc::rusage = unsafe { std::mem::zeroed() };
        // SAFETY: getrusage fills the struct it is given and nothing else.
        unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut u) };
        u.ru_maxrss as f64 / 1_048_576.0
    }

    #[test]
    fn three_raws_stack_to_a_linear_dng_that_is_never_overwritten() {
        let Some(files) = samples() else {
            return;
        };
        let dir = scratch().join("stack");
        std::fs::create_dir_all(&dir).expect("folder");
        let target = dir.join("first-Lighten.dng");
        let sources: Vec<String> = files.iter().map(|f| f.to_string_lossy().into()).collect();
        let before = peak_rss_mb();
        let mut calls = Vec::new();
        let r = stack(
            &json!({"sources": sources, "mode": "lighten", "target": target.to_string_lossy()}),
            &mut |d, t| {
                calls.push((d, t));
                true
            },
        );
        assert_eq!(r["ok"], true, "{r}");
        let ms = r["result"]["ms"].as_u64().expect("ms");
        eprintln!(
            "LL-a lighten: {} x {}, {} ms for 3 frames ({} ms a frame), peak RSS {:.0} MB (before {:.0} MB)",
            r["result"]["width"],
            r["result"]["height"],
            ms,
            ms / 3,
            peak_rss_mb(),
            before
        );
        assert_eq!(calls, vec![(1, 3), (2, 3), (3, 3)]);
        assert_eq!(r["result"]["path"], target.to_string_lossy().as_ref());
        let bytes = std::fs::read(&target).expect("written");
        let dng = lightcraft_raw::decode(&bytes).expect("a DNG");
        assert_eq!(dng.cpp, 3);
        assert_eq!(dng.bits, 16);
        assert_eq!(
            (dng.width as u64, dng.height as u64),
            (
                r["result"]["width"].as_u64().unwrap(),
                r["result"]["height"].as_u64().unwrap()
            )
        );

        let again = stack(
            &json!({"sources": sources, "mode": "average", "target": target.to_string_lossy()}),
            &mut |_, _| true,
        );
        assert_eq!(again["ok"], true, "{again}");
        assert_eq!(
            again["result"]["path"],
            dir.join("first-Lighten-2.dng").to_string_lossy().as_ref()
        );
        assert_eq!(std::fs::read(&target).expect("kept"), bytes);
        let ms = again["result"]["ms"].as_u64().expect("ms");
        eprintln!(
            "LL-g average: {ms} ms for 3 frames, peak RSS {:.0} MB",
            peak_rss_mb()
        );

        let cancelled = stack(
            &json!({"sources": sources, "target": dir.join("c.dng").to_string_lossy()}),
            &mut |d, _| d < 2,
        );
        assert_eq!(cancelled["kind"], "cancelled", "{cancelled}");
        assert!(!dir.join("c.dng").exists());
    }

    #[test]
    fn frames_from_another_camera_are_refused_in_one_sentence() {
        let dir = crate::tests::samples_dir().join("lt-camcheck/samples");
        let real = |name: &str| crate::tests::real_file(dir.join(name), "LT_SAMPLES");
        let (Some(a), Some(b)) = (
            real("canon-r6m2-img_0346-raw-normal-full.cr3"),
            real("6DII-RAW.CR2"),
        ) else {
            return;
        };
        let out = scratch().join("stack-mismatch");
        std::fs::create_dir_all(&out).expect("folder");
        let target = out.join("x.dng");
        let r = stack(
            &json!({"sources": [a.to_string_lossy(), b.to_string_lossy()], "target": target.to_string_lossy()}),
            &mut |_, _| true,
        );
        assert_eq!(r["kind"], "refused", "{r}");
        assert!(r["error"].as_str().unwrap().ends_with("can't be stacked."));
        assert!(!target.exists());
    }

    #[test]
    fn bad_requests_are_refused() {
        let one = stack(
            &json!({"sources": ["/a.CR2"], "target": "/tmp/x.dng"}),
            &mut |_, _| true,
        );
        assert_eq!(one["kind"], "refused");
        let relative = stack(
            &json!({"sources": ["/a.CR2", "/b.CR2"], "target": "x.dng"}),
            &mut |_, _| true,
        );
        assert_eq!(relative["kind"], "refused");
        let mode = stack(
            &json!({"sources": ["/a.CR2", "/b.CR2"], "target": "/tmp/x.dng", "mode": "max"}),
            &mut |_, _| true,
        );
        assert_eq!(mode["kind"], "BadParams");
    }

    #[test]
    fn lighten_keeps_each_channels_maximum_and_average_its_mean() {
        use super::{Mode, combine, finish_average};
        let (a, b) = ([0.1f32, 0.8, 0.3], [0.5f32, 0.2, 0.3]);
        let mut lighten = vec![a];
        combine(Mode::Lighten, &mut lighten, &[b]);
        assert_eq!(lighten, vec![[0.5, 0.8, 0.3]]);
        let mut sum = vec![a];
        combine(Mode::Average, &mut sum, &[b]);
        finish_average(&mut sum, 2);
        assert!((sum[0][0] - 0.3).abs() < 1e-6 && (sum[0][1] - 0.5).abs() < 1e-6);
    }
}
