//! Strip export: the strips tile the frame, and a strip export's pixels
//! against the whole render's, preset by preset and edit by edit. The 24 MP comparison and the peak memory run are
//! measurements, ignored by default; run them on their own, release:
//!
//! `rustup run stable cargo test --release --manifest-path engine/Cargo.toml strips_tests -- --ignored --nocapture --test-threads 1`
//!
//! `LT_STRIP_PRESETS=/abs/file.lcpreset` imports that file's presets (a copy, read only) for both, and
//! `LT_STRIP_PRESET_NAMES='One name|Another'` says which presets to measure, by their exact names.

use super::size_survey::{fixture, write_png16};
use super::strips::{ALIGN, plan};
use super::tests::{export, folder};
use super::{Render, parse, strip_halo};
use crate::LtSession;
use crate::tests::session;
use serde_json::{Value, json};
use std::path::Path;

#[test]
fn strips_tile_the_frame_with_their_context() {
    for (h, rows, halo, grown) in [
        (4000, 1000, 660, 0),
        (4001, 700, 300, 193),
        (300, 64, 1000, 0),
        (2048, 512, 0, 37),
    ] {
        let strips = plan(h, rows, halo, grown);
        let mut next = 0;
        for s in &strips {
            assert_eq!(s.y, next, "{h} {rows} {halo}: {strips:?}");
            assert!(s.rows <= rows && s.rows > 0);
            // the window the engine works on (grown by `grown` rows, clamped to the frame) starts on a cell
            assert_eq!(s.wy.saturating_sub(grown) % ALIGN, 0, "{s:?}");
            assert!(s.wy <= s.y.saturating_sub(halo), "{s:?}");
            let end = s.wy + s.wh;
            assert!(end == h || end % ALIGN == 0, "{s:?}");
            assert!(end >= (s.y + s.rows + halo).min(h), "{s:?}");
            next = s.y + s.rows;
        }
        assert_eq!(next, h);
    }
}

/// A `w x h` photo-like 16-bit PNG source in the tests' folder (or `LT_STRIP_SOURCES`, the parent's folder that
/// `peak` hands its children so they reuse its picture), imported; its id.
pub(crate) fn source(h: &LtSession, (w, ht): (usize, usize)) -> u64 {
    let dir = std::env::var_os("LT_STRIP_SOURCES")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| folder("strip-sources"));
    let path = dir.join(format!("source-{w}x{ht}.png"));
    if !path.exists() {
        write_png16(&path, (w, ht), &fixture(w, ht, 2.5));
    }
    let report = h.execute(
        "library.import",
        &json!({"paths": [path.to_string_lossy()], "mode": "add"}),
    );
    let id = report["result"]["imported"][0]
        .as_u64()
        .or_else(|| {
            let s = h.lock();
            s.catalog
                .photos()
                .find(|p| matches!(&p.source, lightcraft_engine::catalog::Source::File { path: p2 } if Path::new(p2) == path))
                .map(|p| p.id.0)
        })
        .unwrap_or_else(|| panic!("imported {}: {report}", path.display()));
    let r = h.execute("library.select", &json!({"ids": [id], "active": id}));
    assert_eq!(r["ok"], true, "{r}");
    id
}

/// `LT_STRIP_GPU=1`: renders on the GPU, as the app does (it warms the device up at launch); otherwise the tests
/// render on the CPU, as the engine does before the device exists.
pub(super) fn gpu_if_asked() -> bool {
    if std::env::var_os("LT_STRIP_GPU").is_none() {
        return false;
    }
    lightcraft_engine::gpu::warm_up();
    let started = std::time::Instant::now();
    while !lightcraft_engine::gpu::ready() && started.elapsed().as_secs() < 60 {
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    assert!(lightcraft_engine::gpu::ready(), "no GPU device");
    true
}

/// An edit to compare under: a preset by name, develop values, or a crop with a straighten angle.
#[derive(Clone, Debug)]
pub(crate) enum Edit {
    Preset(String),
    Values(Value),
    Straighten(f64, [f64; 4]),
}

fn ok(h: &LtSession, id: &str, p: Value) -> Value {
    let r = h.execute(id, &p);
    assert_eq!(r["ok"], true, "{id} {p}: {r}");
    r["result"].clone()
}

pub(crate) fn apply(h: &LtSession, photo: u64, start: &Value, edits: &[Edit]) {
    ok(
        h,
        "lt.replaceSettings",
        json!({"id": photo, "settings": start}),
    );
    for e in edits {
        match e {
            Edit::Preset(name) => {
                let list = ok(h, "presets.list", json!({}));
                let id = list
                    .as_array()
                    .and_then(|l| l.iter().find(|p| p["name"] == name.as_str()))
                    .and_then(|p| p["id"].as_str())
                    .unwrap_or_else(|| panic!("no preset {name:?}"))
                    .to_string();
                ok(h, "preset.apply", json!({"id": id}));
            }
            Edit::Values(v) => {
                ok(h, "develop.set", json!({"values": v}));
            }
            Edit::Straighten(angle, rect) => {
                ok(h, "crop.straighten", json!({"angle": angle}));
                ok(h, "crop.set", json!({"rect": rect}));
            }
        }
    }
}

/// Exports the active photo `photo` as a PNG (`depth` bits) rendered `how`; its decoded samples and size.
pub(super) fn export_png(
    h: &LtSession,
    photo: u64,
    depth: u8,
    how: Render,
    name: &str,
) -> (Vec<u16>, u64, u64) {
    // Made in memory and never written: the target only has to pass the guard.
    let target = folder("strip-exports").join(format!("{name}.png"));
    let p = json!({"id": photo, "target": target.to_string_lossy(), "format": "png", "bitDepth": depth});
    let mut r = parse(&p).expect("options");
    r.render = how;
    let (made, _) = h.make(&r).unwrap_or_else(|e| panic!("{name}: {e}"));
    (
        decode_png(&made.bytes),
        made.width as u64,
        made.height as u64,
    )
}

/// A PNG's samples (8 or 16 bits) from its bytes.
pub(super) fn decode_png(bytes: &[u8]) -> Vec<u16> {
    let mut r = png::Decoder::new(std::io::Cursor::new(bytes))
        .read_info()
        .expect("a PNG");
    let mut buf = vec![0; r.output_buffer_size().expect("size")];
    let info = r.next_frame(&mut buf).expect("pixels");
    buf.truncate(info.buffer_size());
    match info.bit_depth {
        png::BitDepth::Sixteen => buf
            .as_chunks::<2>()
            .0
            .iter()
            .map(|b| u16::from_be_bytes(*b))
            .collect(),
        _ => buf.into_iter().map(u16::from).collect(),
    }
}

/// Largest difference between two sample lists, how many samples differ, and the first and last row that does.
pub(super) fn diff(a: &[u16], b: &[u16], w: usize) -> (u16, usize, Option<(usize, usize)>) {
    assert_eq!(a.len(), b.len());
    let mut max = 0;
    let mut n = 0;
    let mut rows: Option<(usize, usize)> = None;
    for (i, (x, y)) in a.iter().zip(b).enumerate() {
        let d = x.abs_diff(*y);
        if d > 0 {
            n += 1;
            max = max.max(d);
            let row = i / 3 / w;
            rows = Some(rows.map_or((row, row), |(f, _)| (f, row)));
        }
    }
    (max, n, rows)
}

/// The edits the comparisons run: one neighbourhood operation each, then everything at once, then a crop.
pub(crate) fn single_edits() -> Vec<(&'static str, Vec<Edit>)> {
    let v = |j: Value| vec![Edit::Values(j)];
    vec![
        ("none", vec![]),
        (
            "exposure+contrast",
            v(json!({"light.exposure": 0.4, "light.contrast": 25.0})),
        ),
        (
            "highlights/shadows",
            v(json!({"light.highlights": -80.0, "light.shadows": 70.0})),
        ),
        ("clarity", v(json!({"effects.clarity": 60.0}))),
        ("texture", v(json!({"effects.texture": 50.0}))),
        ("dehaze", v(json!({"effects.dehaze": 40.0}))),
        ("sharpen", v(json!({"detail.sharpenAmount": 90.0}))),
        (
            "nr",
            v(json!({"detail.nrLuminance": 50.0, "detail.nrColor": 50.0})),
        ),
        (
            "vignette+grain",
            v(json!({"vignette.amount": -40.0, "grain.amount": 40.0})),
        ),
        ("distortion", v(json!({"optics.distortion": 30.0}))),
        (
            "heavy",
            v(
                json!({"light.highlights": -80.0, "light.shadows": 70.0, "effects.clarity": 60.0,
                     "effects.texture": 50.0, "effects.dehaze": 40.0, "detail.sharpenAmount": 90.0,
                     "detail.nrLuminance": 50.0, "detail.nrColor": 50.0}),
            ),
        ),
        (
            "crop+straighten",
            vec![Edit::Straighten(3.5, [0.04, 0.06, 0.93, 0.91])],
        ),
    ]
}

/// Compares the whole render with strips for each of `edits` on a `w x h` source, at 8 and 16 bits; prints a table
/// and returns the rows `(name, depth, max diff, samples differing)`.
pub(super) fn compare(
    size: (usize, usize),
    edits: &[(String, Vec<Edit>)],
    rows: usize,
    halo: Option<usize>,
) -> Vec<(String, u8, u16, usize)> {
    let h = session();
    if let Ok(file) = std::env::var("LT_STRIP_PRESETS") {
        ok(&h, "preset.import", json!({"paths": [file]}));
    }
    println!("GPU: {}", gpu_if_asked());
    let photo = source(&h, size);
    let start = ok(&h, "develop.get", json!({}));
    let mut out = Vec::new();
    println!("edit | bits | size | strips | halo | max diff | samples differing | rows differing");
    for (name, e) in edits {
        apply(&h, photo, &start, e);
        for depth in [8u8, 16] {
            let tag = format!(
                "{}-{depth}-{}x{}",
                name.replace(['/', ' ', '(', ')'], "_"),
                size.0,
                size.1
            );
            let (whole, w, ht) =
                export_png(&h, photo, depth, Render::Whole, &format!("{tag}-whole"));
            let (auto, grown) = strip_halo(
                &h.lock(),
                lightcraft_engine::catalog::PhotoId(photo),
                w as usize,
            )
            .expect("photo");
            let halo = halo.unwrap_or(auto);
            let how = Render::Strips { rows, halo };
            let (tiled, tw, th) = export_png(&h, photo, depth, how, &format!("{tag}-strips"));
            assert_eq!((tw, th), (w, ht), "{name}");
            let strips = plan(ht as usize, rows, halo, grown).len();
            let (max, n, at) = diff(&whole, &tiled, w as usize);
            println!("{name} | {depth} | {w}x{ht} | {strips} | {halo} | {max} | {n} | {at:?}");
            out.push((name.clone(), depth, max, n));
        }
    }
    out
}

fn owned(v: Vec<(&'static str, Vec<Edit>)>) -> Vec<(String, Vec<Edit>)> {
    v.into_iter().map(|(n, e)| (n.to_string(), e)).collect()
}

/// The largest difference allowed against the whole render, at 8 and at 16 bits (`strips` module notes): none for
/// the edits a window renders exactly, and the measured bound for those it can't.
fn allowed(name: &str) -> (u16, u16) {
    match name {
        "dehaze" => (1, 160),
        _ if [
            "none",
            "exposure+contrast",
            "texture",
            "sharpen",
            "distortion",
        ]
        .contains(&name) =>
        {
            (0, 0)
        }
        // 16-bit identical; at 8 bits about 100 to 180 of some 4.7 million samples round to the next level (seen since
        // S1). The user accepted 1 level at 8 bits for these three (2026-12-03).
        _ if ["nr", "vignette+grain", "crop+straighten"].contains(&name) => (1, 0),
        // the fast guided filter's planes (highlights and shadows, clarity), and presets or mixes that use them: 2
        // levels in 8 bits at 24 MP, 3 on a frame whose height is no multiple of the filter's shrink step
        _ => (3, 3 * 257),
    }
}

fn check(results: &[(String, u8, u16, usize)]) {
    for (name, depth, max, n) in results {
        let (at8, at16) = allowed(name);
        let bound = if *depth == 8 { at8 } else { at16 };
        assert!(
            *max <= bound,
            "{name} at {depth} bits: {n} samples differ, by up to {max} (allowed {bound})"
        );
    }
}

#[test]
fn an_export_renders_whole_unless_it_asks_for_strips() {
    let h = session();
    let photo = source(&h, (3600, 2600));
    let target = folder("strip-exports").join("default.jpg");
    let base = json!({"id": photo, "target": target.to_string_lossy(), "format": "jpeg"});
    let size = (3600, 2600);
    assert!(size.0 * size.1 > super::STRIP_MIN_PIXELS);
    let plan = |p: &Value| {
        let r = parse(p).expect("options");
        (
            r.render,
            super::strip_plan(&mut h.lock(), &r, size).map(|p| p.len()),
        )
    };
    // With no `strips` (the Mac app's call) the export is the whole-frame render, as before strips existed.
    assert_eq!(plan(&base), (Render::Whole, None));
    let mut off = base.clone();
    off["strips"] = json!(false);
    assert_eq!(plan(&off), (Render::Whole, None));
    let mut on = base.clone();
    on["strips"] = json!(true);
    let (render, strips) = plan(&on);
    assert_eq!(render, Render::Auto);
    assert!(strips.is_some_and(|n| n > 1), "{strips:?}");
    let mut bad = base.clone();
    bad["strips"] = json!("yes");
    assert!(parse(&bad).is_err());
    // and written whole, end to end
    let r = export(&h, base);
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!(
        (
            r["result"]["width"].as_u64(),
            r["result"]["height"].as_u64()
        ),
        (Some(3600), Some(2600))
    );
}

#[test]
fn strips_match_the_whole_render() {
    let mut edits = owned(single_edits());
    let h = session();
    let names: Vec<String> = ok(&h, "presets.list", json!({}))
        .as_array()
        .expect("presets")
        .iter()
        .filter_map(|p| p["name"].as_str().map(String::from))
        .take(4)
        .collect();
    assert_eq!(names.len(), 4, "the engine's own presets");
    drop(h);
    edits.extend(
        names
            .into_iter()
            .map(|n| (n.clone(), vec![Edit::Preset(n)])),
    );
    check(&compare((1536, 1024), &edits, 256, None));
}

#[test]
#[ignore = "a measurement: renders 6000 x 4000 photos twice per edit, run on its own with --release"]
fn strips_against_whole_24mp() {
    let mut edits = owned(single_edits());
    edits.extend(
        preset_names()
            .into_iter()
            .map(|n| (n.clone(), vec![Edit::Preset(n)])),
    );
    if let Ok(only) = std::env::var("LT_STRIP_ONLY") {
        edits.retain(|(n, _)| only.split('|').any(|o| o == n));
    }
    let rows = std::env::var("LT_STRIP_ROWS")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(512);
    let halo = std::env::var("LT_STRIP_HALO")
        .ok()
        .and_then(|v| v.parse().ok());
    check(&compare((6000, 4000), &edits, rows, halo));
}

/// This process's peak physical footprint (what iOS's memory limit counts, GPU buffers included) and peak resident
/// size, in bytes.
pub(crate) fn peaks() -> (u64, u64) {
    // SAFETY (zeroed): plain C structs of integers, for which all zeroes is a valid value.
    let mut info: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
    // SAFETY: the buffer is a zeroed rusage_info_v4, the flavour asked for, and lives for the call.
    let rc = unsafe {
        libc::proc_pid_rusage(
            std::process::id() as i32,
            libc::RUSAGE_INFO_V4,
            (&mut info as *mut libc::rusage_info_v4).cast(),
        )
    };
    assert_eq!(rc, 0, "proc_pid_rusage");
    let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
    // SAFETY: a zeroed rusage for getrusage to fill, living for the call.
    assert_eq!(unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut usage) }, 0);
    (info.ri_lifetime_max_phys_footprint, usage.ru_maxrss as u64)
}

/// The names in `LT_STRIP_PRESET_NAMES`, separated by `|`; none when it is not set.
fn preset_names() -> Vec<String> {
    std::env::var("LT_STRIP_PRESET_NAMES")
        .map(|names| names.split('|').map(String::from).collect())
        .unwrap_or_default()
}

/// The edits `peak` measures, by name: the single edits, then each preset of `LT_STRIP_PRESET_NAMES` alone and with the
/// heavy edit, and the first of them with the heavy edit and a crop.
fn peak_edits() -> Vec<(String, Vec<Edit>)> {
    let single = |name: &str| {
        single_edits()
            .into_iter()
            .find(|(n, _)| *n == name)
            .map(|(_, e)| e)
            .unwrap_or_default()
    };
    let mut all = owned(single_edits());
    let names = preset_names();
    for name in &names {
        all.push((name.clone(), vec![Edit::Preset(name.clone())]));
        let mut heavy = vec![Edit::Preset(name.clone())];
        heavy.extend(single("heavy"));
        all.push((format!("{name} + heavy"), heavy));
    }
    if let Some(name) = names.first() {
        let mut both = vec![Edit::Preset(name.clone())];
        both.extend(single("heavy"));
        both.extend(single("crop+straighten"));
        all.push((format!("{name} + heavy + crop"), both));
    }
    all
}

#[test]
#[ignore = "run by `peak` in a child process of its own"]
fn peak_child() {
    let Ok(edit) = std::env::var("LT_PEAK_EDIT") else {
        return;
    };
    let render = match std::env::var("LT_PEAK_RENDER").as_deref() {
        Ok("whole") => Render::Whole,
        // `strips:rows:halo`
        Ok(v) if v.starts_with("strips:") => {
            let n: Vec<usize> = v
                .split(':')
                .skip(1)
                .map(|n| n.parse().expect("number"))
                .collect();
            Render::Strips {
                rows: n[0],
                halo: n[1],
            }
        }
        _ => Render::Auto,
    };
    let format = std::env::var("LT_PEAK_FORMAT").unwrap_or_else(|_| "jpeg".into());
    gpu_if_asked();
    let h = session();
    if let Ok(file) = std::env::var("LT_STRIP_PRESETS") {
        ok(&h, "preset.import", json!({"paths": [file]}));
    }
    let photo = source(&h, (6000, 4000));
    let start = ok(&h, "develop.get", json!({}));
    let edits = peak_edits()
        .into_iter()
        .find(|(n, _)| *n == edit)
        .expect("edit")
        .1;
    apply(&h, photo, &start, &edits);
    let before = peaks();
    let (ext, extra) = match format.as_str() {
        "png16" => ("png", json!({"format": "png", "bitDepth": 16})),
        "tiff16" => ("tif", json!({"format": "tiff", "bitDepth": 16})),
        _ => ("jpg", json!({"format": "jpeg", "quality": 90})),
    };
    let target = folder("strip-exports").join(format!("peak.{ext}"));
    let mut p = json!({"id": photo, "target": target.to_string_lossy()});
    for (k, v) in extra.as_object().expect("object") {
        p[k] = v.clone();
    }
    let mut r = parse(&p).expect("options");
    r.render = render;
    let started = std::time::Instant::now();
    let (made, _) = h.make(&r).unwrap_or_else(|e| panic!("{edit}: {e}"));
    let seconds = started.elapsed().as_secs_f64();
    let (foot, rss) = peaks();
    println!(
        "PEAK {foot} {rss} {} {seconds:.1} {} {}",
        before.0,
        made.width * made.height,
        made.gpu_fallback.is_some()
    );
}

#[test]
#[ignore = "a measurement: one 24 MP export per child process, run on its own with --release"]
fn peak() {
    let h = session();
    source(&h, (6000, 4000));
    drop(h);
    let gb = |b: u64| format!("{:.2}", b as f64 / (1u64 << 30) as f64);
    let formats: Vec<String> = std::env::var("LT_PEAK_FORMATS")
        .map(|f| f.split(',').map(String::from).collect())
        .unwrap_or_else(|_| vec!["jpeg".into()]);
    let only: Option<Vec<String>> = std::env::var("LT_PEAK_ONLY")
        .ok()
        .map(|f| f.split('|').map(String::from).collect());
    println!(
        "edit | format | render | peak footprint GB | peak RSS GB | footprint before export GB | seconds | GPU fell back"
    );
    for (edit, _) in peak_edits() {
        if only.as_ref().is_some_and(|o| !o.contains(&edit)) {
            continue;
        }
        for format in &formats {
            for render in ["whole", "auto"] {
                let out = std::process::Command::new(std::env::current_exe().expect("exe"))
                    .args([
                        "--ignored",
                        "--exact",
                        "export::strips_tests::peak_child",
                        "--nocapture",
                        "--test-threads",
                        "1",
                    ])
                    .env("LT_PEAK_EDIT", &edit)
                    .env("LT_PEAK_RENDER", render)
                    .env("LT_PEAK_FORMAT", format)
                    .env("LT_STRIP_SOURCES", folder("strip-sources"))
                    .env(crate::tests::PARENT_RUN_ROOT, crate::tests::scratch())
                    .output()
                    .expect("child");
                let text = String::from_utf8_lossy(&out.stdout);
                let line = text
                    .lines()
                    .find_map(|l| l.split_once("PEAK ").map(|(_, v)| v))
                    .unwrap_or_else(|| {
                        panic!(
                            "{edit} {render}: {text}\n{}",
                            String::from_utf8_lossy(&out.stderr)
                        )
                    });
                let v: Vec<&str> = line.split(' ').collect();
                let n = |i: usize| v[i].parse::<u64>().expect("number");
                println!(
                    "{edit} | {format} | {render} | {} | {} | {} | {} | {}",
                    gb(n(0)),
                    gb(n(1)),
                    gb(n(2)),
                    v[3],
                    v[5]
                );
            }
        }
    }
}
