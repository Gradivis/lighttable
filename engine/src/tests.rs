//! Contract tests for the frozen engine (report section 8: tests 1, 2, 3, 6 and 11) and the wrapper's own rules.
//! Run before LightTable moves its pin: `rustup run stable cargo test --release --manifest-path engine/Cargo.toml`.
//! They use the engine's procedural demo photos; their files go in this run's own folder (`scratch`), which is removed
//! when the test process exits (TH2).

use super::*;
use std::path::PathBuf;
use std::sync::{Once, OnceLock};

/// Names the parent's run folder in a `peak` child process, which then works in a `child-<pid>` folder inside it.
pub(crate) const PARENT_RUN_ROOT: &str = "LT_ENGINE_TEST_ROOT";
const RUN_ROOT_PREFIX: &str = "lighttable-engine-tests-";
static OWNED_RUN_ROOT: OnceLock<PathBuf> = OnceLock::new();

/// This test run's folder: `lighttable-engine-tests-<pid>` in the temporary folder, removed when the process exits
/// (the Swift side's LightTestRunRoot rule: only that folder). A child given `LT_ENGINE_TEST_ROOT` works inside its
/// parent's, so the parent's exit removes the child's files too.
pub(crate) fn scratch() -> PathBuf {
    static ROOT: OnceLock<PathBuf> = OnceLock::new();
    ROOT.get_or_init(|| {
        if let Some(parent) = std::env::var_os(PARENT_RUN_ROOT) {
            return PathBuf::from(parent).join(format!("child-{}", std::process::id()));
        }
        remove_abandoned_run_roots(&std::env::temp_dir());
        let root = std::env::temp_dir().join(format!("{RUN_ROOT_PREFIX}{}", std::process::id()));
        std::fs::create_dir_all(&root).expect("run folder");
        OWNED_RUN_ROOT.set(root.clone()).expect("set once");
        // SAFETY: registers a plain `extern "C"` function with no arguments; libtest ends through `exit`, which runs it.
        assert_eq!(unsafe { libc::atexit(remove_run_root) }, 0, "atexit");
        root
    })
    .clone()
}

extern "C" fn remove_run_root() {
    if let Some(root) = OWNED_RUN_ROOT.get()
        && root.parent() == Some(std::env::temp_dir().as_path())
        && root
            .file_name()
            .is_some_and(|n| n.to_string_lossy().starts_with(RUN_ROOT_PREFIX))
    {
        let _ = std::fs::remove_dir_all(root);
    }
}

/// Removes the run folders of test processes that were killed (no `atexit` ran for them): only
/// `lighttable-engine-tests-<pid>` folders directly in `dir` whose process no longer exists.
fn remove_abandoned_run_roots(dir: &std::path::Path) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let pid = entry
            .file_name()
            .to_str()
            .and_then(|n| n.strip_prefix(RUN_ROOT_PREFIX))
            .and_then(|p| p.parse::<i32>().ok());
        let Some(pid) = pid.filter(|&p| p > 0) else {
            continue;
        };
        if pid as u32 != std::process::id() && !process_exists(pid) {
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }
}

fn process_exists(pid: i32) -> bool {
    // SAFETY: signal 0 sends nothing; it only asks whether the process exists.
    let alive = unsafe { libc::kill(pid, 0) } == 0;
    alive || std::io::Error::last_os_error().raw_os_error() != Some(libc::ESRCH)
}

#[test]
fn only_the_run_folders_of_processes_that_are_gone_are_swept_away() {
    let dir = scratch().join("sweep");
    let mut ended = std::process::Command::new("/usr/bin/true")
        .spawn()
        .expect("spawn");
    ended.wait().expect("wait");
    let folder = |suffix: String| {
        let path = dir.join(suffix);
        std::fs::create_dir_all(&path).expect("folder");
        path
    };
    let gone = folder(format!("{RUN_ROOT_PREFIX}{}", ended.id()));
    let kept = [
        folder(format!("{RUN_ROOT_PREFIX}{}", std::process::id())),
        folder(format!("{RUN_ROOT_PREFIX}1")),
        folder(format!("{RUN_ROOT_PREFIX}-5")),
        folder(format!("{RUN_ROOT_PREFIX}x")),
        folder(format!("other-{}", ended.id())),
    ];
    remove_abandoned_run_roots(&dir);
    assert!(!gone.exists(), "its process has ended");
    for path in kept {
        assert!(path.exists(), "{}", path.display());
    }
}

pub(crate) fn session() -> LtSession {
    static CONFIG: Once = Once::new();
    let mut config = json!({"lensDatabase": false});
    CONFIG.call_once(|| {
        config["configDir"] = json!(scratch().to_string_lossy());
    });
    let h = new_session(&config);
    lightcraft_engine::demo::load(&mut h.lock());
    h
}

/// The first demo photo, selected and active.
pub(crate) fn photo(h: &LtSession) -> u64 {
    let id = h.lock().catalog.photos().next().expect("demo photos").id.0;
    let r = h.execute("library.select", &json!({"ids": [id], "active": id}));
    assert_eq!(r["ok"], true, "{r}");
    id
}

fn result(h: &LtSession, id: &str, p: Value) -> Value {
    let r = h.execute(id, &p);
    assert_eq!(r["ok"], true, "{id}: {r}");
    r["result"].clone()
}

fn exposure(h: &LtSession) -> f64 {
    result(h, "develop.get", json!({}))["light"]["exposure"]
        .as_f64()
        .expect("exposure")
}

// 1. Command presence: every id LightTable calls exists, and the ones a photo enables are enabled with one selected.
#[test]
fn commands_lighttable_calls_are_present() {
    let h = session();
    photo(&h);
    let listed = result(&h, "engine.commands", json!({}));
    let listed = listed.as_array().expect("list");
    let find = |id: &str| listed.iter().find(|c| c["id"] == id);
    for id in ALLOWED.iter().filter(|id| {
        ![
            "engine.commands",
            "lt.replaceSettings",
            "lt.look",
            "lt.importCameraProfiles",
            "lt.importLutProfiles",
            "lt.cameraColourDng",
            "lt.aiDefringe",
            "lt.grain",
            "lt.stageStats",
            "lt.keepOriginals",
            "lt.frameSize",
            "lt.maskPoints",
            "app.export",
        ]
        .contains(id)
    }) {
        assert!(find(id).is_some(), "{id} is missing from the engine");
    }
    // edit.undo/redo and the interaction ends are enabled only by what came before, so only their presence is checked.
    for id in [
        "library.import",
        "library.select",
        "develop.get",
        "develop.set",
        "develop.merge",
        "develop.profile",
        "profiles.list",
        "develop.controls",
        "photo.relink",
        "develop.beginInteraction",
        "preset.import",
        "preset.apply",
        "presets.list",
    ] {
        let c = find(id).expect(id);
        assert_eq!(
            c["enabled"], true,
            "{id} is disabled with a photo selected: {}",
            c["disabled_reason"]
        );
    }
    for id in REFUSED {
        assert!(
            find(id).is_some(),
            "{id} is gone upstream: drop it from REFUSED"
        );
    }
}

// 2. Controls snapshot: the 126 controls of LightTable's own fixture keep their range, default, step and
// decimals. Additions are only reported.
#[test]
fn controls_match_lighttables_snapshot() {
    let fixture: Value = serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json"
    )))
    .expect("fixture");
    let fixture = fixture.as_array().expect("fixture list");
    assert_eq!(fixture.len(), 126);
    let h = session();
    photo(&h);
    let live = result(&h, "develop.controls", json!({}));
    let live = live.as_array().expect("controls");
    let mut changed = Vec::new();
    for want in fixture {
        let id = want["id"].as_str().expect("id");
        match live.iter().find(|c| c["id"] == id) {
            None => changed.push(format!("{id}: missing")),
            Some(now) => {
                for key in ["min", "max", "default", "step", "decimals", "section"] {
                    if now[key] != want[key] {
                        changed.push(format!("{id}.{key}: {} -> {}", want[key], now[key]));
                    }
                }
            }
        }
    }
    assert!(changed.is_empty(), "controls changed: {changed:?}");
    let added: Vec<_> = live
        .iter()
        .filter(|c| !fixture.iter().any(|f| f["id"] == c["id"]))
        .map(|c| c["id"].clone())
        .collect();
    if !added.is_empty() {
        eprintln!("controls added upstream (not in LightTable's snapshot): {added:?}");
    }
}

// 3. Schema and process: version 1, process 1007 today (SEP1, the fork's V1007; 1006 is RIM1, 1005 is NDCOL, 1004 is CP2, 1003 is TONE2, 1001 is DET1, all above upstream v0.23.0's V19; 17 at upstream 6b3b7ea, 14 at v0.22.0, 8 at v0.21.1); an older process is kept and renders on it; a future number
// loads, is kept and renders with the newest process this build has.
#[test]
fn schema_and_process_versions() {
    let h = session();
    let id = photo(&h);
    let now = result(&h, "develop.get", json!({}));
    assert_eq!(now["version"], 1);
    assert_eq!(now["process"], 1007);
    for process in [2, 2000] {
        let mut settings = now.clone();
        settings["process"] = json!(process);
        result(
            &h,
            "lt.replaceSettings",
            json!({"id": id, "settings": settings}),
        );
        assert_eq!(result(&h, "develop.get", json!({}))["process"], process);
        let r = h.render(id, 256, 256, 0, 1).expect("renders");
        assert!(r.width > 0 && r.height > 0);
    }
}

// 6. Interaction undo: begin, several sets, end, and one undo restores the start.
#[test]
fn interaction_is_one_undo_step() {
    let h = session();
    photo(&h);
    let start = exposure(&h);
    result(&h, "develop.beginInteraction", json!({}));
    for v in [0.3, 0.6, 0.9] {
        result(
            &h,
            "develop.set",
            json!({"control": "light.exposure", "value": v}),
        );
    }
    result(&h, "develop.endInteraction", json!({}));
    assert_eq!(exposure(&h), 0.9);
    result(&h, "edit.undo", json!({}));
    assert_eq!(exposure(&h), start);
}

// 11. Send: the compile-time check at the top of lib.rs; this adds that the handle itself can be shared.
#[test]
fn handle_is_send_and_sync() {
    fn shared<T: Send + Sync>() {}
    shared::<LtSession>();
}

// The wrapper's own rules.

#[test]
fn refused_and_unlisted_commands_do_nothing() {
    let h = session();
    photo(&h);
    for id in REFUSED {
        assert_eq!(h.execute(id, &json!({}))["kind"], "refused", "{id}");
    }
    assert_eq!(
        h.execute("library.delete", &json!({}))["kind"],
        "notAllowed"
    );
    let copy = h.execute(
        "library.import",
        &json!({"paths": ["/nowhere.CR2"], "mode": "copy"}),
    );
    assert_eq!(copy["kind"], "refused");
}

#[test]
fn auto_write_stays_off() {
    let h = session();
    photo(&h);
    result(
        &h,
        "develop.set",
        json!({"control": "light.exposure", "value": 0.4}),
    );
    assert!(!h.lock().xmp.auto_write);
}

#[test]
fn replace_settings_is_exact() {
    let h = session();
    let id = photo(&h);
    let start = result(&h, "develop.get", json!({}));
    result(
        &h,
        "develop.set",
        json!({"values": {"light.exposure": 1.2, "color.vibrance": 30.0}}),
    );
    result(
        &h,
        "lt.replaceSettings",
        json!({"id": id, "settings": start}),
    );
    assert_eq!(result(&h, "develop.get", json!({})), start);
    assert_eq!(
        h.execute("lt.replaceSettings", &json!({"id": id, "settings": "nope"}))["kind"],
        "badSettings"
    );
}

#[test]
fn renders_fit_draft_and_own_size() {
    let h = session();
    let id = photo(&h);
    let full = h.render(id, 512, 512, 0, 7).expect("full");
    assert!(
        full.width.max(full.height) <= 512 && full.width.max(full.height) >= 500,
        "{}x{}",
        full.width,
        full.height
    );
    assert_eq!(full.pixels.len(), full.width * full.height * 4);
    assert_eq!(full.histogram.len(), full.bins.iter().sum::<usize>());
    let draft = h.render(id, 512, 512, RENDER_DRAFT, 8).expect("draft");
    assert!(draft.width > 0);
    let own = h.render(id, 0, 0, 0, 9).expect("own size");
    let p = h
        .lock()
        .catalog
        .photo(PhotoId(id))
        .map(|p| p.width.max(p.height))
        .expect("photo");
    assert_eq!(own.width.max(own.height), p as usize);
    assert!(h.render(987_654, 64, 64, 0, 10).is_err());
}

// S3b-2: a loupe zoomed past fit renders only its window, at the zoomed scale; the whole frame when the window is all
// of it; the draft flag goes through; a missing photo or frame size is an error, never a panic.
#[test]
fn region_renders_the_window_or_the_whole_frame() {
    let h = session();
    let id = photo(&h);
    let p = h.lock().catalog.photo(PhotoId(id)).cloned().expect("photo");
    let (w, hh) = (p.width, p.height);
    let win = h
        .render_region(id, (w, hh), (w / 3, hh / 3, 300, 200), 0, 11)
        .expect("window at 1:1");
    assert_eq!((win.width, win.height), (300, 200));
    assert_eq!(win.pixels.len(), 300 * 200 * 4);
    let twice = h
        .render_region(
            id,
            (w * 3 / 2, hh * 3 / 2),
            (w, hh, 256, 128),
            RENDER_DRAFT,
            12,
        )
        .expect("draft window at 3:2 (2:1 of this 24 Mpx photo is past the frame cap)");
    assert_eq!((twice.width, twice.height), (256, 128));
    // A window past the frame's edge is clamped inside it.
    let edge = h
        .render_region(id, (w, hh), (w - 50, hh - 40, 300, 200), 0, 13)
        .expect("edge window");
    assert_eq!((edge.width, edge.height), (50, 40));
    let whole = h
        .render_region(id, (1024, 1024), (0, 0, 1024, 1024), 0, 14)
        .expect("whole frame");
    assert_eq!(whole.width.max(whole.height), 1024);
    assert!(h.render_region(id, (0, 0), (0, 0, 10, 10), 0, 15).is_err());
    assert!(
        h.render_region(987_654, (512, 512), (0, 0, 64, 64), 0, 16)
            .is_err()
    );
    // Through the C ABI, with its request id and lengths.
    // SAFETY (test): a live handle; the image is freed once.
    unsafe {
        let img = lt_render_region(&h as *const _ as *mut _, id, w, hh, 10, 10, 64, 32, 0, 17);
        let r = &*img;
        assert!(r.error.is_null());
        assert_eq!((r.width, r.height, r.request_id), (64, 32, 17));
        assert_eq!(r.pixels_len, 64 * 32 * 4);
        lt_image_free(img);
        let none = lt_render_region(std::ptr::null_mut(), id, w, hh, 0, 0, 8, 8, 0, 18);
        assert!(!(*none).error.is_null());
        lt_image_free(none);
    }
}

// A2: zooming one photo, then another, keeps only the second one's region stages (the first's pictures at the
// zoomed scale go), including through the whole-frame path; a frame or window past the caps is refused up front.
#[test]
fn region_stages_keep_only_the_zoomed_photo_and_sizes_are_capped() {
    let h = session();
    let ids: Vec<u64> = h.lock().catalog.photos().map(|p| p.id.0).take(2).collect();
    assert_eq!(ids.len(), 2, "two demo photos");
    let kept = |h: &LtSession| {
        let mut k: Vec<u64> = h.region_stages.lock().unwrap().keys().copied().collect();
        k.sort();
        k
    };
    h.render_region(ids[0], (1024, 768), (100, 100, 200, 100), 0, 1)
        .expect("first photo's window");
    assert_eq!(kept(&h), vec![ids[0]]);
    h.render_region(ids[1], (1024, 768), (100, 100, 200, 100), 0, 2)
        .expect("second photo's window");
    assert_eq!(kept(&h), vec![ids[1]]);
    h.render_region(ids[0], (512, 384), (0, 0, 512, 384), 0, 3)
        .expect("first photo's whole frame");
    assert_eq!(kept(&h), vec![ids[0]]);
    let frame = h.render_region(ids[0], (9000, 8000), (0, 0, 100, 100), 0, 4);
    assert!(frame.is_err_and(|e| e.contains("frame")));
    let window = h.render_region(ids[0], (6000, 6000), (0, 0, 5000, 4000), 0, 5);
    assert!(window.is_err_and(|e| e.contains("window")));
    let whole = h.render_region(ids[0], (8200, 8200), (0, 0, 8200, 8200), 0, 6);
    assert!(whole.is_err(), "the whole-frame path has the same cap");
}

// MEM1: `lt.stageStats` counts the fit and zoomed stage caches and the bytes in them, and changes nothing.
#[test]
fn stage_stats_count_the_fit_and_region_caches() {
    let h = session();
    let stats = |h: &LtSession| result(h, "lt.stageStats", json!({}));
    let empty = stats(&h);
    assert_eq!(empty["stages"]["count"], 0, "{empty}");
    assert_eq!(empty["stages"]["bytes"], 0);
    assert_eq!(empty["regionStages"]["count"], 0);
    let ids: Vec<u64> = h.lock().catalog.photos().map(|p| p.id.0).take(2).collect();
    h.render(ids[0], 256, 256, 0, 1).expect("first");
    h.render(ids[1], 256, 256, 0, 2).expect("second");
    h.render_region(ids[0], (1024, 768), (100, 100, 200, 100), 0, 3)
        .expect("window");
    let after = stats(&h);
    assert_eq!(after["stages"]["count"], 2, "{after}");
    // A render on the GPU keeps its pictures there and none on the CPU (and the other way round without a GPU).
    let held = after["stages"]["bytes"].as_u64().expect("bytes")
        + after["stages"]["gpuBytes"].as_u64().expect("gpuBytes");
    assert!(held > 0, "{after}");
    assert_eq!(after["regionStages"]["count"], 1);
    assert!(after["regionStages"]["bytes"].is_u64());
    assert_eq!(stats(&h), after, "reading changes nothing");
}

// PERF-E: each fit render notes the size of the decoded source its cache keeps; a zoomed render notes nothing, and
// lt.stageStats reports the sum as `sourceBytesEstimate`.
#[test]
fn fit_renders_estimate_the_sources_their_caches_keep() {
    let h = session();
    let stats = |h: &LtSession| result(h, "lt.stageStats", json!({}));
    assert_eq!(stats(&h)["stages"]["sourceBytesEstimate"], 0);
    let ids = demo_ids(&h, 2);
    h.render(ids[0], 256, 256, 0, 1).expect("first");
    let one = stats(&h)["stages"]["sourceBytesEstimate"]
        .as_u64()
        .expect("estimate");
    assert!(one >= 256 * 3 * 4, "at least a row of RGB f32: {one}");
    assert_eq!(one % 12, 0, "whole RGB f32 pixels: {one}");
    h.render(ids[1], 256, 256, 0, 2).expect("second");
    let two = stats(&h)["stages"]["sourceBytesEstimate"]
        .as_u64()
        .expect("estimate");
    assert!(two > one, "{one} then {two}");
    h.render_region(ids[0], (1024, 768), (100, 100, 200, 100), 0, 3)
        .expect("window");
    assert_eq!(
        stats(&h)["stages"]["sourceBytesEstimate"],
        two,
        "a zoomed render pins nothing in the fit caches"
    );
    assert!(
        stats(&h)["regionStages"]
            .get("sourceBytesEstimate")
            .is_none()
    );
    h.forget_stages(ids[1]);
    assert_eq!(stats(&h)["stages"]["sourceBytesEstimate"], one);
}

// PERF-E: the budget counts the source estimate: two photos whose caches hold nothing still evict on their sources,
// an eviction or a removal drops a photo's estimate, and a cache that is not the photo's kept one notes nothing.
#[test]
fn the_fit_budget_counts_the_source_estimate() {
    let mut fit = FitStages {
        budget_bytes: 1_000,
        ..FitStages::default()
    };
    let first = fit.take(1);
    fit.note_source(1, &first, 600);
    fit.note_source(1, &Arc::new(StageCache::default()), 5_000);
    assert_eq!(
        fit.source_bytes_estimate(),
        600,
        "a foreign cache is ignored"
    );
    let second = fit.take(2);
    assert_eq!(fit.photos(), vec![1, 2], "600 alone is within the budget");
    fit.note_source(2, &second, 600);
    fit.take(3);
    assert_eq!(fit.photos(), vec![2, 3], "1 200 is over: the oldest goes");
    assert_eq!(fit.source_bytes_estimate(), 600, "its estimate with it");
    fit.remove(&2);
    assert_eq!(fit.source_bytes_estimate(), 0);
    fit.note_source(1, &first, 600);
    assert_eq!(
        fit.source_bytes_estimate(),
        0,
        "an evicted cache notes nothing"
    );
}

// SPEED-KEEP: with a budget for them, the photo on screen and the neighbour rendered ahead on either side of it stay
// decoded (its next change does not decode it again); without one the engine keeps one original, as before.
#[test]
fn the_originals_of_the_photo_and_its_neighbours_are_kept() {
    let held = |h: &LtSession| h.lock().media.usage().2.count;
    let plain = session();
    let h = new_session(&json!({"lensDatabase": false, "originalsBudgetMb": 2048}));
    lightcraft_engine::demo::load(&mut h.lock());
    let ids = demo_ids(&h, KEPT_ORIGINALS + 1);
    let full = |h: &LtSession, id: u64| {
        let mut s = h.lock();
        let p = s.catalog.photo(PhotoId(id)).expect("photo").clone();
        let source = s.media.source_ref(&p, SourceLevel::Full);
        let loaded = matches!(source, SourceRef::Loaded(_));
        if let Ok(d) = source.load_source() {
            s.media.insert(PhotoId(id), SourceLevel::Full, d.image);
        }
        loaded
    };
    for &id in &ids[..KEPT_ORIGINALS] {
        assert!(!full(&h, id), "decoded the first time");
    }
    assert_eq!(held(&h), KEPT_ORIGINALS);
    assert!(full(&h, ids[0]), "still there after both neighbours");
    full(&h, ids[KEPT_ORIGINALS]);
    assert_eq!(held(&h), KEPT_ORIGINALS, "never more");
    assert!(!full(&h, ids[1]), "the least recently used went");
    full(&plain, ids[0]);
    full(&plain, ids[1]);
    assert_eq!(held(&plain), 1);

    // Short of memory: only the one used last, and its stages, until memory is not short. A session that keeps one
    // still keeps one after.
    for &id in &ids[..2] {
        h.render(id, 64, 64, 0, 1).expect("fit");
    }
    full(&h, ids[1]);
    let r = result(&h, "lt.keepOriginals", json!({"all": false}));
    assert_eq!(r["kept"], 1);
    assert_eq!(fit_photos(&h), [ids[1]]);
    assert!(full(&h, ids[1]), "the one used last");
    full(&h, ids[0]);
    assert_eq!(held(&h), 1);
    result(&h, "lt.keepOriginals", json!({"all": true}));
    result(&plain, "lt.keepOriginals", json!({"all": true}));
    for &id in &ids[..2] {
        full(&h, id);
        full(&plain, id);
    }
    assert_eq!((held(&h), held(&plain)), (2, 1));
}

fn demo_ids(h: &LtSession, n: usize) -> Vec<u64> {
    let ids: Vec<u64> = h.lock().catalog.photos().map(|p| p.id.0).take(n).collect();
    assert_eq!(ids.len(), n, "{n} demo photos");
    ids
}

fn fit_photos(h: &LtSession) -> Vec<u64> {
    h.stages.lock().expect("stages").photos()
}

// MEM1: rendering photo after photo keeps at most `MAX_FIT_STAGE_PHOTOS` fit caches, the most recent ones, and the
// photo just rendered is always among them.
#[test]
fn many_photos_keep_the_fit_stages_bounded() {
    let h = session();
    let ids = demo_ids(&h, MAX_FIT_STAGE_PHOTOS + 3);
    for (i, &id) in ids.iter().enumerate() {
        h.render(id, 96, 96, 0, i as u64).expect("renders");
        let kept = fit_photos(&h);
        assert!(kept.len() <= MAX_FIT_STAGE_PHOTOS, "{kept:?}");
        assert_eq!(kept.last(), Some(&id), "the photo rendered is kept");
        let stats = result(&h, "lt.stageStats", json!({}));
        assert_eq!(stats["stages"]["count"], kept.len(), "{stats}");
    }
    assert_eq!(fit_photos(&h), ids[ids.len() - MAX_FIT_STAGE_PHOTOS..]);
    assert_eq!(MAX_FIT_STAGE_PHOTOS, 4);
    assert_eq!(FIT_STAGE_BUDGET_BYTES, 3 << 30);
}

// MEM1: the photo cap evicts the least recently rendered, not the first rendered: a photo rendered again moves up.
#[test]
fn the_photo_cap_evicts_the_least_recently_rendered() {
    let h = session();
    let ids = demo_ids(&h, MAX_FIT_STAGE_PHOTOS + 1);
    for (i, &id) in ids[..MAX_FIT_STAGE_PHOTOS].iter().enumerate() {
        h.render(id, 64, 64, 0, i as u64).expect("renders");
    }
    h.render(ids[0], 64, 64, 0, 10).expect("first again");
    h.render(ids[MAX_FIT_STAGE_PHOTOS], 64, 64, 0, 11)
        .expect("one more");
    let kept = fit_photos(&h);
    assert_eq!(kept.len(), MAX_FIT_STAGE_PHOTOS);
    assert!(kept.contains(&ids[0]), "rendered again, so kept: {kept:?}");
    assert!(!kept.contains(&ids[1]), "least recent goes: {kept:?}");
}

// MEM1: the byte budget binds on its own (well under four photos), and never evicts the photo being rendered even
// when that one alone is over it.
#[test]
fn the_byte_budget_binds_and_never_evicts_the_current_photo() {
    let h = session();
    let ids = demo_ids(&h, 3);
    h.render(ids[0], 128, 128, 0, 1).expect("first");
    let one = h.stages.lock().expect("stages").bytes();
    assert!(one > 0, "a fit render keeps pictures");
    // Room for about one and a half photos' pictures: the second fits beside the first only until the third comes.
    h.stages.lock().expect("stages").budget_bytes = one + one / 2;
    h.render(ids[1], 128, 128, 0, 2).expect("second");
    h.render(ids[2], 128, 128, 0, 3).expect("third");
    let kept = fit_photos(&h);
    assert!(
        kept.len() < 3,
        "the budget bound before the photo cap: {kept:?}"
    );
    assert_eq!(kept.last(), Some(&ids[2]));
    h.stages.lock().expect("stages").budget_bytes = 1;
    h.render(ids[0], 128, 128, 0, 4).expect("over budget alone");
    h.render(ids[0], 128, 128, 0, 5).expect("and again");
    assert_eq!(fit_photos(&h), vec![ids[0]], "kept although over budget");
}

// MEM1: a render that took a cache which is evicted meanwhile still completes with it (its `Arc` keeps it alive), and
// the map does not take it back.
#[test]
fn a_render_holding_an_evicted_cache_completes() {
    let h = session();
    let ids = demo_ids(&h, MAX_FIT_STAGE_PHOTOS + 1);
    let held = h.stages.lock().expect("stages").take(ids[0]);
    for (i, &id) in ids[1..].iter().enumerate() {
        h.render(id, 64, 64, 0, i as u64).expect("others");
    }
    assert!(!h.stages.lock().expect("stages").contains_key(&ids[0]));
    let r = h
        .render_with(ids[0], None, (96, 96), 0, 20, held.clone())
        .expect("completes");
    assert!(r.width > 0);
    assert!(!h.stages.lock().expect("stages").contains_key(&ids[0]));
    // And with the eviction happening while the render runs on another thread.
    std::thread::scope(|scope| {
        let busy = scope.spawn(|| h.render(ids[0], 1024, 1024, 0, 30));
        for (i, &id) in ids[1..].iter().enumerate() {
            h.render(id, 64, 64, 0, 40 + i as u64).expect("others");
        }
        busy.join().expect("no panic").expect("completes");
    });
}

#[test]
fn the_engine_reads_lighttables_own_config_folder() {
    let _h = session();
    assert_eq!(
        lightcraft_engine::config::config_dir(),
        Some(scratch()),
        "set by the first session of the process"
    );
}

fn sidecar(name: &str, body: &[u8]) -> String {
    let dir = scratch().join("sidecars");
    std::fs::create_dir_all(&dir).expect("folder");
    let path = dir.join(name);
    std::fs::write(&path, body).expect("sidecar");
    path.to_string_lossy().into_owned()
}

const LIGHTROOM: &str = r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/">
<crs:ProcessVersion>15.4</crs:ProcessVersion><crs:Exposure2012>+1.00</crs:Exposure2012>
</rdf:Description></rdf:RDF></x:xmpmeta>"#;

#[test]
fn look_reads_a_sidecar_without_changing_the_photo() {
    let h = session();
    let id = photo(&h);
    result(
        &h,
        "develop.set",
        json!({"values": {"light.exposure": -2.0, "color.vibrance": 30.0}}),
    );
    let before = result(&h, "develop.get", json!({}));
    let path = sidecar("look.xmp", LIGHTROOM.as_bytes());
    let look = result(
        &h,
        "lt.look",
        json!({"id": id, "path": "/nowhere/IMG.CR2", "sidecar": path}),
    );
    assert_eq!(look["light"]["exposure"], 1.0, "the sidecar's crs: look");
    assert_eq!(
        look["color"]["vibrance"], 0.0,
        "from the camera's defaults, not the photo's edits"
    );
    assert_eq!(
        look["process"], 1007,
        "a look the engine reads starts on the current process"
    );
    assert_eq!(
        result(&h, "develop.get", json!({})),
        before,
        "the photo is untouched"
    );
    let none = result(&h, "lt.look", json!({"id": id, "path": "/nowhere/IMG.CR2"}));
    assert_eq!(
        none["light"]["exposure"], 0.0,
        "no sidecar: the camera's defaults"
    );
}

#[test]
fn look_starts_from_the_default_profile_only_when_the_files_say_nothing() {
    let h = session();
    let id = photo(&h);
    let profile = |p: Value| result(&h, "lt.look", p)["profile"]["id"].clone();
    let raw = "/nowhere/IMG.CR2";
    assert_eq!(
        profile(json!({"id": id, "path": raw})),
        "lc.color",
        "not asked: the engine's own"
    );
    assert_eq!(
        profile(json!({"id": id, "path": raw, "defaultProfile": "lc.vivid"})),
        "lc.vivid",
        "no sidecar, no XMP of its own"
    );
    let bare = sidecar(
        "bare.xmp",
        br#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/></rdf:RDF></x:xmpmeta>"#,
    );
    assert_eq!(
        profile(json!({"id": id, "path": raw, "sidecar": bare, "defaultProfile": "lc.vivid"})),
        "lc.vivid",
        "a sidecar with a rating only"
    );
    let lightroom = sidecar("lightroom.xmp", LIGHTROOM.as_bytes());
    assert_eq!(
        profile(json!({"id": id, "path": raw, "sidecar": lightroom, "defaultProfile": "lc.vivid"})),
        "lc.color",
        "Lightroom's sidecar keeps the engine's reading"
    );
    let named = LIGHTROOM.replace(
        "<crs:Exposure2012>+1.00</crs:Exposure2012>",
        "<crs:CameraProfile>Adobe Color</crs:CameraProfile>",
    );
    let named = sidecar("named.xmp", named.as_bytes());
    assert_eq!(
        profile(json!({"id": id, "path": raw, "sidecar": named, "defaultProfile": "lc.vivid"})),
        "lc.color",
        "a profile Lightroom named, with no other adjustment, is not replaced"
    );
}

fn packet(namespaces: &str, body: &str) -> String {
    format!(
        r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" {namespaces}>{body}</rdf:Description></rdf:RDF></x:xmpmeta>"#
    )
}

/// A minimal JPEG whose only segment is an XMP APP1 holding `xmp`.
fn jpeg_with(name: &str, xmp: &str) -> String {
    let mut payload = b"http://ns.adobe.com/xap/1.0/\0".to_vec();
    payload.extend_from_slice(xmp.as_bytes());
    let len = u16::try_from(payload.len() + 2).expect("small packet");
    let mut bytes = vec![0xFF, 0xD8, 0xFF, 0xE1];
    bytes.extend_from_slice(&len.to_be_bytes());
    bytes.extend_from_slice(&payload);
    bytes.extend_from_slice(&[0xFF, 0xD9]);
    sidecar(name, &bytes)
}

const CRS_URI: &str = "http://ns.adobe.com/camera-raw-settings/1.0/";

// The file's own XMP counts even when a sidecar exists, and namespaces are read by URI.
#[test]
fn look_default_profile_reads_the_files_own_xmp_and_any_prefix() {
    let h = session();
    let id = photo(&h);
    let profile = |path: &str, sidecar: &str| {
        result(
            &h,
            "lt.look",
            json!({"id": id, "path": path, "sidecar": sidecar, "defaultProfile": "lc.vivid"}),
        )["profile"]["id"]
            .clone()
    };
    let rating = sidecar(
        "rating-only.xmp",
        packet("", "<xmp:Rating>3</xmp:Rating>").as_bytes(),
    );
    let lightroom_inside = jpeg_with(
        "lightroom-inside.jpg",
        &packet(
            &format!(r#"xmlns:CRS="{CRS_URI}""#),
            "<CRS:Exposure2012>+0.50</CRS:Exposure2012>",
        ),
    );
    assert_eq!(
        profile(&lightroom_inside, &rating),
        "lc.color",
        "Lightroom inside the file, a rating-only sidecar beside it"
    );
    let plain = jpeg_with("plain.jpg", &packet("", "<xmp:Rating>1</xmp:Rating>"));
    assert_eq!(profile(&plain, &rating), "lc.vivid", "nothing names a look");
    let other_prefix = sidecar(
        "other-prefix.xmp",
        packet(
            &format!(r#"xmlns:ps="{CRS_URI}""#),
            "<ps:CameraProfile>Adobe Color</ps:CameraProfile>",
        )
        .as_bytes(),
    );
    assert_eq!(
        profile(&plain, &other_prefix),
        "lc.color",
        "another prefix for the camera-raw namespace"
    );
    let lc_other_prefix = sidecar(
        "lc-other-prefix.xmp",
        packet(
            r#"xmlns:mine="http://ns.lightcraft.app/lc/1.0/""#,
            r#"<mine:settings>{"version":1,"process":8,"profile":{"id":"lc.mono","amount":100.0}}</mine:settings>"#,
        )
        .as_bytes(),
    );
    assert_eq!(
        profile(&plain, &lc_other_prefix),
        "lc.mono",
        "lc:settings under another prefix"
    );
    let bare = sidecar(
        "bare-declaration.xmp",
        packet(
            &format!(r#"xmlns:crs="{CRS_URI}""#),
            "<xmp:Rating>2</xmp:Rating>",
        )
        .as_bytes(),
    );
    assert_eq!(
        profile(&plain, &bare),
        "lc.vivid",
        "a bare declaration names nothing"
    );
}

#[test]
fn look_refuses_a_sidecar_it_cannot_read() {
    let h = session();
    let id = photo(&h);
    let utf16: Vec<u8> = [0xFF, 0xFE]
        .into_iter()
        .chain(LIGHTROOM.encode_utf16().flat_map(u16::to_le_bytes))
        .collect();
    for path in [
        sidecar("utf16.xmp", &utf16),
        sidecar("garbage.xmp", b"\x00 not xml <<<"),
        scratch()
            .join("sidecars/absent.xmp")
            .to_string_lossy()
            .into_owned(),
    ] {
        let r = h.execute(
            "lt.look",
            &json!({"id": id, "path": "/nowhere/IMG.CR2", "sidecar": path}),
        );
        assert_eq!(r["kind"], "badSidecar", "{path}: {r}");
    }
}

// The image hands Swift the buffers' real lengths, and the histogram's channels need not be the same length.
#[test]
fn image_buffers_keep_their_own_lengths() {
    let rendered = Rendered {
        width: 3,
        height: 5,
        gpu_fallback: false,
        pixels: vec![7; 3 * 5 * 4],
        histogram: vec![1; 256 + 256 + 128 + 64],
        bins: [256, 256, 128, 64],
    };
    let img = image_of(rendered, 42);
    // SAFETY: `img` came from `image_of` just now and is freed once below.
    let i = unsafe { &*img };
    assert!(i.error.is_null());
    assert_eq!((i.width, i.height, i.stride, i.request_id), (3, 5, 12, 42));
    assert_eq!(i.pixels_len, 60);
    assert_eq!(i.histogram_len, 704);
    assert_eq!(i.histogram_bins, [256, 256, 128, 64]);
    // SAFETY: as above.
    unsafe { lt_image_free(img) };

    let short = Rendered {
        width: 4,
        height: 4,
        gpu_fallback: false,
        pixels: vec![0; 10],
        histogram: Vec::new(),
        bins: [0; 4],
    };
    let img = image_of(short, 1);
    // SAFETY: as above.
    let i = unsafe { &*img };
    assert!(!i.error.is_null() && i.pixels.is_null() && i.pixels_len == 0);
    // SAFETY: as above.
    unsafe { lt_image_free(img) };
}

// The profile picker: exactly these two names are let through, an unknown id is refused by the engine, and the
// refusal list is unchanged.
#[test]
fn profile_commands_are_allowed_and_work() {
    assert!(ALLOWED.contains(&"develop.profile") && ALLOWED.contains(&"profiles.list"));
    assert_eq!(REFUSED.len(), 11);
    let h = session();
    photo(&h);
    let list = result(&h, "profiles.list", json!({}));
    let list = list.as_array().expect("list");
    assert!(
        list.iter()
            .any(|p| p["id"] == "lc.color" && p["group"].is_string())
    );
    let other = list.iter().find(|p| p["id"] == "lc.mono").expect("lc.mono")["id"].clone();
    result(&h, "develop.profile", json!({"id": other, "amount": 80}));
    let got = result(&h, "develop.get", json!({}));
    assert_eq!(got["profile"]["id"], other);
    assert_eq!(got["profile"]["amount"].as_f64(), Some(80.0));
    let bad = h.execute("develop.profile", &json!({"id": "lc.nonsense"}));
    assert_eq!(bad["ok"], false);
}

// S-D: camera (DCP) profiles from the folders the session is given are listed in their own group, by name only,
// and only when their file reads; develop.profile still refuses an id nobody listed. The folder is never written.
#[test]
fn camera_profiles_from_given_folders_are_listed_by_name_and_nothing_is_written() {
    use lightcraft_raw::dcp::{DcpProfile, write_dcp};
    use lightcraft_raw::{ColorData, Mat3};
    let dir = scratch().join(format!("dcp-{}", line!()));
    std::fs::create_dir_all(&dir).expect("folder");
    let profile = |name: &str| DcpProfile {
        name: name.into(),
        camera_model: "LightTable Test Camera".into(),
        color: ColorData {
            illuminant: [21, 0],
            color_matrix: [
                Some(Mat3([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]])),
                None,
            ],
            ..Default::default()
        },
    };
    let write = |file: &str, bytes: &[u8]| std::fs::write(dir.join(file), bytes).expect("fixture");
    write(
        "Body.dcp",
        &write_dcp(&profile("Studio Body")).expect("dcp"),
    );
    write(
        "Pathy.dcp",
        &write_dcp(&profile("/Volumes/Someone/Private/Pathy Look")).expect("dcp"),
    );
    write("Broken.dcp", b"IIRC not a profile");
    write("notes.txt", b"not a profile");
    let before: Vec<_> = std::fs::read_dir(&dir)
        .expect("ls")
        .map(|e| e.expect("entry").path())
        .collect();

    let plain = session();
    let plain_list = result(&plain, "profiles.list", json!({}));
    assert!(
        !plain_list.to_string().contains("dcp:"),
        "no folders given: no camera profiles"
    );

    let h = new_session(
        &json!({"lensDatabase": false, "cameraProfileFolders": [dir.to_string_lossy(), "relative/folder"]}),
    );
    lightcraft_engine::demo::load(&mut h.lock());
    photo(&h);
    let list = result(&h, "profiles.list", json!({}));
    let list = list.as_array().expect("list");
    assert_eq!(
        list[0]["id"], plain_list[0]["id"],
        "the engine's own come first"
    );
    let camera: Vec<&Value> = list
        .iter()
        .filter(|p| p["group"] == "Camera Profiles")
        .collect();
    let mut names: Vec<&str> = camera.iter().filter_map(|p| p["name"].as_str()).collect();
    names.sort();
    assert_eq!(
        names,
        ["Pathy Look", "Studio Body"],
        "the damaged file is not offered"
    );
    assert!(
        camera
            .iter()
            .all(|p| p["id"].as_str().is_some_and(|id| id.starts_with("dcp:")))
    );
    let text = Value::Array(list.clone()).to_string();
    assert!(
        !text.contains(&*dir.to_string_lossy()) && !text.contains("/Volumes"),
        "no paths: {text}"
    );

    result(&h, "develop.profile", json!({"id": camera[0]["id"]}));
    assert_eq!(
        result(&h, "develop.get", json!({}))["profile"]["id"],
        camera[0]["id"]
    );
    let invented = h.execute(
        "develop.profile",
        &json!({"id": "dcp:lighttable-test-camera-nobody"}),
    );
    assert_eq!(invented["ok"], false, "{invented}");

    let after: Vec<_> = std::fs::read_dir(&dir)
        .expect("ls")
        .map(|e| e.expect("entry").path())
        .collect();
    assert_eq!(before.len(), after.len(), "nothing written into the folder");
}

fn dcp_bytes(name: &str, camera: &str) -> Vec<u8> {
    use lightcraft_raw::dcp::{DcpProfile, write_dcp};
    use lightcraft_raw::{ColorData, Mat3};
    write_dcp(&DcpProfile {
        name: name.into(),
        camera_model: camera.into(),
        color: ColorData {
            illuminant: [21, 0],
            color_matrix: [
                Some(Mat3([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]])),
                None,
            ],
            ..Default::default()
        },
    })
    .expect("dcp")
}

fn camera_entries(h: &LtSession) -> Vec<Value> {
    result(h, "profiles.list", json!({}))
        .as_array()
        .expect("list")
        .iter()
        .filter(|p| p["group"] == "Camera Profiles")
        .cloned()
        .collect()
}

// Two profiles of one name for different bodies cross with their camera model, under different ids.
#[test]
fn camera_profiles_of_one_name_carry_their_camera_model() {
    let dir = scratch().join(format!("dcp-{}", line!()));
    std::fs::create_dir_all(&dir).expect("folder");
    std::fs::write(dir.join("A.dcp"), dcp_bytes("Adobe Standard", "Body One")).expect("fixture");
    std::fs::write(dir.join("B.dcp"), dcp_bytes("Adobe Standard", "Body Two")).expect("fixture");
    let h = new_session(
        &json!({"lensDatabase": false, "cameraProfileFolders": [dir.to_string_lossy()]}),
    );
    let camera = camera_entries(&h);
    assert_eq!(camera.len(), 2, "{camera:?}");
    assert!(
        camera
            .iter()
            .all(|p| p["name"] == "Adobe Standard" && p["camera"] == true)
    );
    let mut models: Vec<&str> = camera
        .iter()
        .filter_map(|p| p["cameraModel"].as_str())
        .collect();
    models.sort();
    assert_eq!(models, ["Body One", "Body Two"]);
    assert_ne!(camera[0]["id"], camera[1]["id"]);
}

// The app imports its folder after the session exists (off its main thread); a second import adds nothing twice.
#[test]
fn camera_profiles_can_be_imported_after_the_session_starts() {
    let dir = scratch().join(format!("dcp-{}", line!()));
    std::fs::create_dir_all(&dir).expect("folder");
    std::fs::write(dir.join("A.dcp"), dcp_bytes("Later", "Body One")).expect("fixture");
    let h =
        new_session(&json!({"lensDatabase": false, "cameraProfileRoot": dir.to_string_lossy()}));
    assert!(camera_entries(&h).is_empty());
    let folders = json!({"folders": [dir.to_string_lossy()]});
    assert_eq!(
        result(&h, "lt.importCameraProfiles", folders.clone())["imported"],
        1
    );
    result(&h, "lt.importCameraProfiles", folders);
    let camera = camera_entries(&h);
    assert_eq!(camera.len(), 1, "{camera:?}");
    assert_eq!(camera[0]["name"], "Later");
}

// Two files of one camera and file name in different subfolders clash on their id; the clash is numbered in the engine's
// own walk order (children sorted by name, case-sensitively), so it never depends on the order the disk lists them in. A
// linked subfolder counts by its link's name.
#[test]
fn camera_profile_id_clashes_are_numbered_by_path() {
    let root = scratch().join(format!("dcp-{}", line!()));
    let outside = scratch().join(format!("dcp-{}-outside", line!()));
    // Made in the reverse of the expected order, so a listing in creation order would number them the other way.
    for (sub, name) in [("b", "From B"), ("A", "From A")] {
        std::fs::create_dir_all(root.join(sub)).expect("folder");
        std::fs::write(root.join(sub).join("Same.dcp"), dcp_bytes(name, "Body One"))
            .expect("fixture");
    }
    std::fs::create_dir_all(&outside).expect("folder");
    std::fs::write(outside.join("Same.dcp"), dcp_bytes("From C", "Body One")).expect("fixture");
    std::os::unix::fs::symlink(&outside, root.join("c")).expect("link");

    let files = camera_profile_files(Some(&json!([root.to_string_lossy()])));
    let below: Vec<String> = files
        .iter()
        .map(|f| f.trim_start_matches(&*root.to_string_lossy()).to_string())
        .collect();
    assert_eq!(below, ["/A/Same.dcp", "/b/Same.dcp", "/c/Same.dcp"]);

    let h = new_session(
        &json!({"lensDatabase": false, "cameraProfileFolders": [root.to_string_lossy()]}),
    );
    let camera = camera_entries(&h);
    let id = |name: &str| {
        camera
            .iter()
            .find(|p| p["name"] == name)
            .and_then(|p| p["id"].as_str())
            .map(String::from)
            .expect(name)
    };
    let first = id("From A");
    assert_eq!(id("From B"), format!("{first}-2"));
    assert_eq!(id("From C"), format!("{first}-3"));
}

// F1 (2026-11-22): `lt.importCameraProfiles` reads only the session's own `cameraProfileRoot`. Another absolute folder
// (here a real one holding a profile), a relative one, a non-string, a missing list, or any folder with no root
// configured is refused, and nothing is imported.
#[test]
fn camera_profile_import_refuses_any_folder_but_the_sessions_own() {
    let root = scratch().join(format!("dcp-{}", line!()));
    let other = scratch().join(format!("dcp-{}-other", line!()));
    for dir in [&root, &other] {
        std::fs::create_dir_all(dir).expect("folder");
    }
    std::fs::write(other.join("Other.dcp"), dcp_bytes("Other", "Body One")).expect("fixture");
    let h =
        new_session(&json!({"lensDatabase": false, "cameraProfileRoot": root.to_string_lossy()}));
    for asked in [
        json!({"folders": [other.to_string_lossy()]}),
        json!({"folders": [root.to_string_lossy(), other.to_string_lossy()]}),
        json!({"folders": ["relative/folder"]}),
        json!({"folders": [7]}),
        json!({}),
    ] {
        let r = h.execute("lt.importCameraProfiles", &asked);
        assert_eq!(r["ok"], false, "{asked}: {r}");
        assert_eq!(r["kind"], "refused", "{asked}: {r}");
    }
    assert!(camera_entries(&h).is_empty(), "nothing was read");
    assert_eq!(
        result(
            &h,
            "lt.importCameraProfiles",
            json!({"folders": [root.to_string_lossy()]})
        )["imported"],
        0
    );

    let unrooted = new_session(&json!({"lensDatabase": false}));
    let r = unrooted.execute(
        "lt.importCameraProfiles",
        &json!({"folders": [other.to_string_lossy()]}),
    );
    assert_eq!(r["kind"], "refused", "{r}");
    assert!(camera_entries(&unrooted).is_empty());
}

// F3 (2026-11-22): the ids keep the engine's original order, where a lower-cased path order would differ: `Backup/`
// before `adobe/` (upper case sorts first), and `Body/Body.dcp` before `Body.dcp` (a folder sorts by its own name).
// A re-sort would silently re-point a saved sidecar or favourite to another file.
#[test]
fn camera_profile_clash_ids_keep_the_engines_original_order() {
    let root = scratch().join(format!("dcp-{}", line!()));
    for (sub, name) in [("adobe", "From adobe"), ("Backup", "From Backup")] {
        std::fs::create_dir_all(root.join(sub)).expect("folder");
        std::fs::write(root.join(sub).join("Same.dcp"), dcp_bytes(name, "Body One"))
            .expect("fixture");
    }
    std::fs::create_dir_all(root.join("Body")).expect("folder");
    std::fs::write(root.join("Body.dcp"), dcp_bytes("Loose Body", "Body Two")).expect("fixture");
    std::fs::write(
        root.join("Body").join("Body.dcp"),
        dcp_bytes("Inner Body", "Body Two"),
    )
    .expect("fixture");

    let files = camera_profile_files(Some(&json!([root.to_string_lossy()])));
    let below: Vec<String> = files
        .iter()
        .map(|f| f.trim_start_matches(&*root.to_string_lossy()).to_string())
        .collect();
    assert_eq!(
        below,
        [
            "/Backup/Same.dcp",
            "/Body/Body.dcp",
            "/Body.dcp",
            "/adobe/Same.dcp"
        ]
    );

    let h = new_session(
        &json!({"lensDatabase": false, "cameraProfileFolders": [root.to_string_lossy()]}),
    );
    let camera = camera_entries(&h);
    let id = |name: &str| {
        camera
            .iter()
            .find(|p| p["name"] == name)
            .and_then(|p| p["id"].as_str())
            .map(String::from)
            .expect(name)
    };
    let backup = id("From Backup");
    assert!(!backup.ends_with("-2"), "Backup is first: {backup}");
    assert_eq!(id("From adobe"), format!("{backup}-2"));
    let inner = id("Inner Body");
    assert!(!inner.ends_with("-2"), "Body/Body.dcp is first: {inner}");
    assert_eq!(id("Loose Body"), format!("{inner}-2"));
}

// Crop slice (a), step 2: exactly the seven crop ids are let through (docs/CROP-PLAN.md); flips, rotates and
// everything else stay out.
const CROP_IDS: [&str; 7] = [
    "crop.set",
    "crop.drag",
    "crop.straighten",
    "crop.aspect",
    "crop.rotateAspect",
    "crop.autoStraighten",
    "crop.reset",
];

fn crop(h: &LtSession) -> Value {
    result(h, "develop.get", json!({}))["crop"].clone()
}

fn rect(h: &LtSession) -> [f64; 4] {
    let c = crop(h);
    let r = &c["geometry"]["rect"];
    ["x0", "y0", "x1", "y1"].map(|k| {
        r[k].as_f64()
            .unwrap_or(if k.ends_with('1') { 1.0 } else { 0.0 })
    })
}

fn angle(h: &LtSession) -> f64 {
    crop(h)["geometry"]["angle"].as_f64().unwrap_or(0.0)
}

fn close(a: [f64; 4], b: [f64; 4]) -> bool {
    a.iter().zip(b).all(|(x, y)| (x - y).abs() < 1e-6)
}

#[test]
fn allowed_is_the_old_list_plus_the_crop_spot_and_turn_ids_and_app_export() {
    let before = [
        "engine.commands",
        "lt.replaceSettings",
        "lt.look",
        "lt.importCameraProfiles",
        // PRE1b: `profile.import` on LightTable's own LUT folder only.
        "lt.importLutProfiles",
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
    ];
    let mut want: Vec<&str> = before
        .into_iter()
        .chain(CROP_IDS)
        .chain(SPOT_IDS)
        .chain(RED_EYE_IDS)
        .chain(TURN_IDS)
        .chain(["develop.curve", "curve.reset"])
        .chain(["app.export"])
        .chain(DENOISE_PICKER_IDS)
        .chain(["develop.updateProcess"])
        .chain(["lt.aiDefringe"])
        .chain(["lt.cameraColourDng"])
        .chain(["lt.grain"])
        .chain(["lensBlur.brushStroke", "lensBlur.brushReset"])
        .chain(["lensBlur.setDepth"])
        .chain(["lt.stageStats"])
        .chain(["lt.keepOriginals"])
        .chain(["lt.frameSize"])
        .chain(["lt.maskPoints"])
        .chain(crate::dodge_burn_tests::MASK_IDS)
        .chain(crate::mask_step2_tests::MASK_IDS)
        .collect();
    let mut got = ALLOWED.to_vec();
    want.sort_unstable();
    got.sort_unstable();
    assert_eq!(got, want);
    assert_eq!(REFUSED.len(), 11);
}

const DENOISE_PICKER_IDS: [&str; 3] = [
    "denoise.models.list",
    "denoise.models.select",
    "denoise.status",
];

/// ENG1: Update to Current Process moves a photo on an older process to the current one and changes nothing else, except
/// that one on V5 to V1006 with no highlight choice has Vivid lights named, keeping its look; on a photo already current
/// it is refused and changes nothing.
#[test]
fn update_process_moves_the_process_and_keeps_vivid_lights() {
    let h = session();
    let id = photo(&h);
    result(
        &h,
        "develop.set",
        json!({"values": {"light.exposure": 0.7}}),
    );
    let mut old = result(&h, "develop.get", json!({}));
    old["process"] = json!(8);
    result(&h, "lt.replaceSettings", json!({"id": id, "settings": old}));
    assert_eq!(result(&h, "develop.get", json!({})), old);

    let moved = result(&h, "develop.updateProcess", json!({}));
    assert_eq!(moved, json!({"changed": 1, "process": 1007}));
    let mut want = old.clone();
    want["process"] = json!(1007);
    want["profile"]["highlights"] = json!("vivid_lights");
    assert_eq!(result(&h, "develop.get", json!({})), want);

    let again = h.execute("develop.updateProcess", &json!({}));
    assert_eq!(again["ok"], false, "{again}");
    assert_eq!(result(&h, "develop.get", json!({})), want);
}

/// DF1: the engine's own `aiDefringe.*` commands stay out; `lt.aiDefringe` is the one way in.
#[test]
fn ai_defringe_engine_commands_are_not_allowed() {
    let h = session();
    photo(&h);
    for id in [
        "aiDefringe.models.install",
        "aiDefringe.models.inspect",
        "aiDefringe.models.remove",
        "aiDefringe.toggle",
        "aiDefringe.make",
        "aiDefringe.status",
        "aiDefringe.pump",
        "aiDefringe.retry",
        "aiDefringe.clear",
    ] {
        assert_eq!(h.execute(id, &json!({}))["kind"], "notAllowed", "{id}");
    }
}

/// A fresh folder of its own under the test scratch folder.
fn defringe_folder(tag: &str) -> std::path::PathBuf {
    let dir = scratch().join(format!("defringe-{tag}"));
    std::fs::create_dir_all(&dir).expect("models folder");
    dir
}

/// The engine's synthetic defringe network, which asks for the same change everywhere (its guards keep it near edges).
fn synthetic_defringe_model() -> Vec<u8> {
    lightcraft_denoise::synthetic::defringe_onnx([0.3, -0.3, 4.0])
}

/// A canonical folder for exports (the write guard compares real paths).
fn defringe_export_folder(tag: &str) -> std::path::PathBuf {
    let dir = defringe_folder(&format!("{tag}-out"));
    std::fs::canonicalize(&dir).expect("canonical")
}

fn defringe_export(id: u64, target: &std::path::Path) -> Value {
    json!({"id": id, "target": target.to_string_lossy(), "format": "jpeg", "quality": 90, "longEdge": 64})
}

fn defringe_session(dir: &std::path::Path) -> LtSession {
    let h =
        new_session(&json!({"lensDatabase": false, "defringeModelsDir": dir.to_string_lossy()}));
    lightcraft_engine::demo::load(&mut h.lock());
    h
}

/// DF1: without a folder, or with an empty one, there is no model, and the answer says where it would go.
#[test]
fn ai_defringe_has_no_model_until_one_is_dropped_in_lighttables_folder() {
    let none = new_session(&json!({"lensDatabase": false, "defringeModelsDir": "relative"}));
    let status = result(&none, "lt.aiDefringe", json!({}));
    assert_eq!(
        status["runtime"], true,
        "the engine is built with its model runtime"
    );
    assert_eq!(status["model"], Value::Null);
    assert_eq!(status["dir"], Value::Null);

    let dir = defringe_folder("empty");
    let h = defringe_session(&dir);
    let status = result(&h, "lt.aiDefringe", json!({}));
    assert_eq!(status["model"], Value::Null);
    assert_eq!(status["error"], Value::Null);
    assert_eq!(status["dir"], dir.display().to_string());
}

/// DF1: an `.onnx` dropped in the folder is installed by the engine's own checks at the next ask; the dropped file is
/// left where it is.
#[test]
fn ai_defringe_installs_a_dropped_model() {
    let dir = defringe_folder("dropped");
    let bytes = synthetic_defringe_model();
    std::fs::write(dir.join("My Defringe.onnx"), &bytes).expect("model");
    let h = defringe_session(&dir);
    let status = result(&h, "lt.aiDefringe", json!({}));
    assert_eq!(status["model"]["name"], "My Defringe", "{status}");
    assert_eq!(status["error"], Value::Null);
    assert_eq!(
        std::fs::read(dir.join("My Defringe.onnx")).expect("kept"),
        bytes
    );
    assert!(
        dir.join("installed").is_dir(),
        "the engine's own folder inside it"
    );
    // Asked again, nothing is installed twice.
    assert_eq!(
        result(&h, "lt.aiDefringe", json!({}))["model"]["name"],
        "My Defringe"
    );
}

/// DF1: a file that is not a defringe model is refused with the engine's reason, nothing is installed, and it is not
/// tried again on every ask.
#[test]
fn ai_defringe_refuses_a_file_that_is_no_model() {
    let dir = defringe_folder("broken");
    std::fs::write(dir.join("broken.onnx"), b"not a network").expect("file");
    let h = defringe_session(&dir);
    let status = result(&h, "lt.aiDefringe", json!({}));
    assert_eq!(status["model"], Value::Null);
    assert!(
        status["error"].as_str().is_some_and(|e| !e.is_empty()),
        "{status}"
    );
    assert!(!dir.join("installed").join("model").exists());
    assert_eq!(
        result(&h, "lt.aiDefringe", json!({}))["error"],
        status["error"]
    );
}

/// DF1: the switch and Amount are the photo's own settings (`develop.merge`); with a model, `make` makes the active
/// photo's correction, and an export of it comes out corrected.
#[test]
fn ai_defringe_makes_the_correction_and_exports_with_it() {
    let dir = defringe_folder("make");
    std::fs::write(dir.join("defringe.onnx"), synthetic_defringe_model()).expect("model");
    let h = defringe_session(&dir);
    let id = photo(&h);
    let off = result(&h, "lt.aiDefringe", json!({"make": true}));
    assert_eq!(off["photo"]["state"], "off", "{off}");

    result(
        &h,
        "develop.merge",
        json!({"settings": {"optics": {"ai_defringe_on": true, "ai_defringe": 100}}}),
    );
    let got = result(&h, "develop.get", json!({}));
    assert_eq!(got["optics"]["ai_defringe_on"], true);
    assert_eq!(got["optics"]["ai_defringe"], 100.0);
    let waiting = result(&h, "lt.aiDefringe", json!({}));
    assert_eq!(waiting["photo"]["state"], "waiting", "{waiting}");
    let made = result(&h, "lt.aiDefringe", json!({"make": true}));
    assert_eq!(made["photo"]["state"], "ready", "{made}");
    let out = defringe_export_folder("make");
    let r = h.execute("app.export", &defringe_export(id, &out.join("on.jpg")));
    assert_eq!(r["ok"], true, "{r}");
    assert!(out.join("on.jpg").is_file());

    // Off again: the switch is kept as off, the Amount stays.
    result(
        &h,
        "develop.merge",
        json!({"settings": {"optics": {"ai_defringe_on": false}}}),
    );
    let got = result(&h, "develop.get", json!({}));
    assert_eq!(got["optics"]["ai_defringe_on"], false);
    assert_eq!(got["optics"]["ai_defringe"], 100.0);
    assert_eq!(
        result(&h, "lt.aiDefringe", json!({}))["photo"]["state"],
        "off"
    );
}

/// DF1: with AI Defringe on and the model taken away, an export fails with the engine's message rather than coming out
/// without the correction it was asked for.
#[test]
fn ai_defringe_export_without_a_model_fails() {
    let dir = defringe_folder("gone");
    let h = defringe_session(&dir);
    let id = photo(&h);
    result(
        &h,
        "develop.merge",
        json!({"settings": {"optics": {"ai_defringe_on": true, "ai_defringe": 60}}}),
    );
    assert_eq!(
        result(&h, "lt.aiDefringe", json!({"make": true}))["photo"]["state"],
        "noModel"
    );
    let out = defringe_export_folder("gone");
    let r = h.execute("app.export", &defringe_export(id, &out.join("gone.jpg")));
    assert_eq!(r["ok"], false, "{r}");
    assert!(
        r["error"].as_str().unwrap_or("").contains("AI Defringe"),
        "{r}"
    );
    assert!(!out.join("gone.jpg").exists());
}

/// NR2: the picker lists and chooses models in the folder LightTable gives; nothing gets, installs or runs one.
#[test]
fn denoise_picker_reads_and_chooses_only_in_lighttables_folder() {
    let dir = scratch().join("denoise-models");
    std::fs::create_dir_all(&dir).expect("models folder");
    let h = new_session(&json!({"lensDatabase": false, "denoiseModelsDir": dir.to_string_lossy()}));
    let list = result(&h, "denoise.models.list", json!({}));
    assert_eq!(list["dir"], dir.display().to_string());
    assert!(list["models"].is_array());
    assert_eq!(
        result(&h, "denoise.models.select", json!({"id": null}))["model"],
        Value::Null
    );
    assert_eq!(
        result(&h, "denoise.models.list", json!({}))["model"],
        Value::Null
    );
    assert_eq!(
        h.execute("denoise.models.select", &json!({"id": "nowhere"}))["ok"],
        false
    );
    assert_eq!(
        h.execute(
            "denoise.models.download",
            &json!({"id": "rawnind-bayer", "acknowledged": true})
        )["kind"],
        "refused"
    );
    for id in [
        "denoise.models.install",
        "denoise.models.inspect",
        "denoise.models.remove",
        "denoise.models.test",
        "denoise.models.downloads",
        "denoise.models.downloadCancel",
        "denoise.settings",
        "denoise.queue",
        "denoise.pump",
        "denoise.cancel",
        "denoise.clear",
    ] {
        assert_eq!(h.execute(id, &json!({}))["kind"], "notAllowed", "{id}");
    }
    // A relative folder is no folder: the engine then has nowhere to keep a choice.
    let none = new_session(&json!({"lensDatabase": false, "denoiseModelsDir": "denoise-models"}));
    assert_eq!(
        result(&none, "denoise.models.list", json!({}))["dir"],
        Value::Null
    );
    assert_eq!(
        none.execute("denoise.models.select", &json!({"id": null}))["ok"],
        false
    );
}

const TURN_IDS: [&str; 4] = [
    "photo.rotateLeft",
    "photo.rotateRight",
    "photo.flipHorizontal",
    "photo.flipVertical",
];

#[test]
fn each_turn_runs_once_and_turns_the_crop_with_a_rotate_but_not_with_a_flip() {
    let h = session();
    photo(&h);
    result(&h, "crop.set", json!({"rect": [0.1, 0.2, 0.6, 0.9]}));
    result(&h, "crop.aspect", json!({"aspect": [400, 500]}));
    let start = crop(&h);
    let at_start = rect(&h);
    let lock = start["aspect"].clone();
    result(&h, "photo.rotateRight", json!({}));
    assert_eq!(
        result(&h, "develop.get", json!({}))["orientation"],
        "Rotate90"
    );
    assert_ne!(rect(&h), at_start, "a rotate turns the rect");
    assert_eq!(
        crop(&h)["aspect"],
        json!([lock[1], lock[0]]),
        "and the lock"
    );
    result(&h, "photo.rotateLeft", json!({}));
    assert!(close(rect(&h), at_start), "{:?}", rect(&h));
    assert_eq!(crop(&h)["aspect"], lock, "right then left is the start");
    result(&h, "photo.flipHorizontal", json!({}));
    assert_eq!(crop(&h)["flip_h"], true);
    assert!(close(rect(&h), at_start), "a flip leaves the rect");
    result(&h, "photo.flipHorizontal", json!({}));
    result(&h, "photo.flipVertical", json!({}));
    assert_eq!(crop(&h)["flip_v"], true);
    result(&h, "photo.flipVertical", json!({}));
    assert_eq!(crop(&h)["flip_v"], false);
    assert_eq!(crop(&h)["flip_h"], false);
    assert!(close(rect(&h), at_start));
}

#[test]
fn a_quarter_turn_swaps_a_single_flip_and_keeps_both_or_neither() {
    let h = session();
    photo(&h);
    let flips = |h: &LtSession| {
        let c = crop(h);
        (c["flip_h"] == true, c["flip_v"] == true)
    };
    result(&h, "photo.rotateRight", json!({}));
    assert_eq!(flips(&h), (false, false), "neither stays neither");
    result(&h, "photo.rotateLeft", json!({}));
    result(&h, "photo.flipHorizontal", json!({}));
    result(&h, "photo.rotateRight", json!({}));
    assert_eq!(
        flips(&h),
        (false, true),
        "a mirror then a turn is the other mirror"
    );
    result(&h, "photo.rotateRight", json!({}));
    assert_eq!(flips(&h), (true, false));
    result(&h, "photo.rotateLeft", json!({}));
    assert_eq!(flips(&h), (false, true), "a left turn swaps too");
    result(&h, "photo.flipHorizontal", json!({}));
    result(&h, "photo.rotateLeft", json!({}));
    assert_eq!(flips(&h), (true, true), "both stay both");
}

#[test]
fn other_photo_commands_are_still_not_allowed() {
    let h = session();
    photo(&h);
    let start = result(&h, "develop.get", json!({}));
    for id in [
        "photo.rotate180",
        "photo.delete",
        "crop.lockAspect",
        "crop.flip",
    ] {
        assert_eq!(h.execute(id, &json!({}))["kind"], "notAllowed", "{id}");
    }
    assert_eq!(result(&h, "develop.get", json!({})), start);
}

#[test]
fn crop_set_stores_a_rect_or_an_angle_and_refuses_a_tiny_one() {
    let h = session();
    photo(&h);
    result(&h, "crop.set", json!({"rect": [0.9, 0.8, 0.1, 0.2]}));
    assert!(
        close(rect(&h), [0.1, 0.2, 0.9, 0.8]),
        "corners sorted: {:?}",
        rect(&h)
    );
    result(&h, "crop.set", json!({"angle": 4.0}));
    assert_eq!(angle(&h), 4.0);
    let before = crop(&h);
    let tiny = h.execute("crop.set", &json!({"rect": [0.5, 0.5, 0.501, 0.501]}));
    assert_eq!(tiny["ok"], false, "{tiny}");
    assert_eq!(crop(&h), before, "a refused rect changes nothing");
}

#[test]
fn crop_drag_is_a_pure_function_of_its_start() {
    let h = session();
    photo(&h);
    let p = json!({"handle": "topLeft", "from": [0.0, 0.0], "to": [0.2, 0.1], "start": [0.0, 0.0, 1.0, 1.0]});
    result(&h, "crop.drag", p.clone());
    let once = rect(&h);
    assert!(close(once, [0.2, 0.1, 1.0, 1.0]), "{once:?}");
    result(&h, "crop.drag", p);
    assert!(
        close(rect(&h), once),
        "the same drag from the same start does not accumulate"
    );
    assert_eq!(
        h.execute(
            "crop.drag",
            &json!({"handle": "nowhere", "from": [0, 0], "to": [1, 1]})
        )["ok"],
        false
    );
}

#[test]
fn crop_straighten_turns_and_shrinks_the_rect_to_fit() {
    let h = session();
    photo(&h);
    result(&h, "crop.straighten", json!({"angle": 3.0}));
    assert_eq!(angle(&h), 3.0);
    let r = rect(&h);
    assert!(
        r[0] > 0.0 && r[2] < 1.0,
        "shrunk to fit the turned photo: {r:?}"
    );
    result(&h, "crop.straighten", json!({"angle": 90.0}));
    assert_eq!(angle(&h), 45.0, "clamped");
}

#[test]
fn crop_aspect_locks_and_rotate_aspect_swaps_the_lock() {
    let h = session();
    photo(&h);
    result(&h, "crop.aspect", json!({"aspect": [4, 5]}));
    let lock = crop(&h)["aspect"].clone();
    let pair = lock
        .as_array()
        .expect("a lock")
        .iter()
        .map(|v| v.as_u64().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(pair.len(), 2);
    let r = rect(&h);
    result(&h, "crop.rotateAspect", json!({}));
    let swapped = crop(&h)["aspect"]
        .as_array()
        .expect("a lock")
        .iter()
        .map(|v| v.as_u64().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(swapped, vec![pair[1], pair[0]]);
    assert!(!close(rect(&h), r), "refitted to the swapped shape");
    result(&h, "crop.aspect", json!({"aspect": "free"}));
    assert!(
        crop(&h)["aspect"].is_null(),
        "free clears the lock: {}",
        crop(&h)
    );
}

#[test]
fn crop_auto_straighten_answers() {
    let h = session();
    photo(&h);
    let r = result(&h, "crop.autoStraighten", json!({}));
    assert!(r["changed"].is_boolean(), "{r}");
    if r["changed"] == true {
        assert!(r["angle"].is_number());
    }
}

// Read for step 2b: what `crop.reset` clears, run on a document with a crop, an angle, a lock, both flips and a turn.
#[test]
fn crop_reset_clears_the_crop_angle_lock_and_both_flips_but_not_the_orientation() {
    let h = session();
    let id = photo(&h);
    let mut settings = result(&h, "develop.get", json!({}));
    settings["orientation"] = json!("Rotate90");
    settings["light"]["exposure"] = json!(0.7);
    result(
        &h,
        "lt.replaceSettings",
        json!({"id": id, "settings": settings}),
    );
    result(
        &h,
        "crop.set",
        json!({"rect": [0.1, 0.1, 0.8, 0.9], "angle": 5.0}),
    );
    result(&h, "crop.aspect", json!({"aspect": "current"}));
    result(
        &h,
        "develop.merge",
        json!({"settings": {"crop": {"flip_h": true, "flip_v": true}}}),
    );
    let before = result(&h, "develop.get", json!({}));
    assert_eq!(before["crop"]["flip_h"], true, "{before}");
    assert_eq!(before["crop"]["flip_v"], true);
    assert!(before["crop"]["aspect"].is_array());
    result(&h, "crop.reset", json!({}));
    let after = result(&h, "develop.get", json!({}));
    eprintln!(
        "crop before reset: {}\ncrop after reset: {}",
        before["crop"], after["crop"]
    );
    assert!(close(rect(&h), [0.0, 0.0, 1.0, 1.0]));
    assert_eq!(angle(&h), 0.0);
    assert!(after["crop"]["aspect"].is_null());
    assert_ne!(after["crop"]["flip_h"], true, "crop.reset clears flip_h");
    assert_ne!(after["crop"]["flip_v"], true, "crop.reset clears flip_v");
    assert_eq!(
        after["orientation"], "Rotate90",
        "the orientation is not part of the crop"
    );
    assert_eq!(after["light"]["exposure"], 0.7);
    let mut rest = after.clone();
    let mut kept = before.clone();
    rest.as_object_mut().unwrap().remove("crop");
    kept.as_object_mut().unwrap().remove("crop");
    assert_eq!(rest, kept, "nothing but the crop changes");
}

// Heal engine: exactly these four spot ids, each naming its spot by index.
const SPOT_IDS: [&str; 4] = [
    "spot.add",
    "spot.update",
    "spot.delete",
    "spot.refreshSource",
];

fn spots(h: &LtSession) -> Vec<Value> {
    result(h, "develop.get", json!({}))["spots"]
        .as_array()
        .expect("spots is always written")
        .clone()
}

fn xy(v: &Value) -> (f64, f64) {
    (v["x"].as_f64().unwrap(), v["y"].as_f64().unwrap())
}

// RE1: red eye add and delete only; the pet eye catchlight stays out.
const RED_EYE_IDS: [&str; 2] = ["redeye.add", "redeye.delete"];

fn without_red_eye(mut doc: Value) -> Value {
    doc.as_object_mut().unwrap().remove("red_eye");
    doc
}

#[test]
fn red_eye_add_and_delete_change_the_red_eyes_and_nothing_else() {
    let h = session();
    photo(&h);
    let start = result(&h, "develop.get", json!({}));
    assert_eq!(start["red_eye"], json!([]));

    let r = result(
        &h,
        "redeye.add",
        json!({"center": [0.3, 0.4], "rx": 0.02, "ry": 0.02, "pupilSize": 70, "darken": 80}),
    );
    assert_eq!(r["index"], 0);
    result(
        &h,
        "redeye.add",
        json!({"center": [0.6, 0.4], "rx": 9.0, "ry": 0.03}),
    );
    let d = result(&h, "develop.get", json!({}));
    let eyes = d["red_eye"].as_array().unwrap();
    assert_eq!(eyes.len(), 2);
    assert_eq!(xy(&eyes[0]["center"]), (0.3, 0.4));
    assert_eq!(eyes[0]["pupil_size"], 70.0);
    assert_eq!(eyes[0]["darken"], 80.0);
    assert_eq!(eyes[0]["pet"], false);
    assert_eq!(
        eyes[1]["rx"], 0.5,
        "the engine clamps a radius to half the long edge"
    );
    assert_eq!(without_red_eye(d.clone()), without_red_eye(start.clone()));

    result(&h, "redeye.delete", json!({"index": 0}));
    let d = result(&h, "develop.get", json!({}));
    let eyes = d["red_eye"].as_array().unwrap();
    assert_eq!(eyes.len(), 1);
    assert_eq!(
        xy(&eyes[0]["center"]),
        (0.6, 0.4),
        "later eyes move down one index"
    );

    let before = result(&h, "develop.get", json!({}));
    for p in [json!({}), json!({"index": 5})] {
        assert_eq!(h.execute("redeye.delete", &p)["ok"], false, "{p}");
    }
    assert_eq!(
        h.execute("redeye.add", &json!({}))["ok"],
        false,
        "no centre"
    );
    assert_eq!(result(&h, "develop.get", json!({})), before);
}

#[test]
fn a_rotate_turns_red_eyes_as_the_engine_turns_masks() {
    let h = session();
    let id = photo(&h);
    let mut doc = result(&h, "develop.get", json!({}));
    doc["red_eye"] = json!([{"center": {"x": 0.2, "y": 0.3}, "rx": 0.03, "ry": 0.01, "pupil_size": 60.0,
        "darken": 40.0, "pet": false, "catchlight": null}]);
    doc["masks"] = json!([{"id": 1, "on_photo": true, "components": [{"shape": {"kind": "brush", "strokes": [
        {"points": [{"x": 0.2, "y": 0.3}, {"x": 0.3, "y": 0.25}]}]}}]}]);
    result(&h, "lt.replaceSettings", json!({"id": id, "settings": doc}));
    let start = result(&h, "develop.get", json!({}))["red_eye"][0].clone();
    let near =
        |a: (f64, f64), b: (f64, f64)| (a.0 - b.0).abs() < 1e-12 && (a.1 - b.1).abs() < 1e-12;
    for (n, turn) in ["photo.rotateRight", "photo.rotateLeft", "photo.rotateLeft"]
        .into_iter()
        .enumerate()
    {
        result(&h, turn, json!({}));
        let d = result(&h, "develop.get", json!({}));
        let eye = &d["red_eye"][0];
        let brush = &d["masks"][0]["components"][0]["shape"]["strokes"][0]["points"][0];
        assert!(
            near(xy(&eye["center"]), xy(brush)),
            "{turn} {n}: {eye} against {brush}"
        );
        let swapped = n != 1;
        let (rx, ry) = if swapped { ("ry", "rx") } else { ("rx", "ry") };
        assert_eq!(eye["rx"], start[rx], "{turn} {n}");
        assert_eq!(eye["ry"], start[ry], "{turn} {n}");
        for k in ["pupil_size", "darken", "pet"] {
            assert_eq!(eye[k], start[k], "{turn} {n}: {k}");
        }
    }
}

#[test]
fn each_spot_id_changes_the_spots_and_nothing_else() {
    let h = session();
    photo(&h);
    let start = result(&h, "develop.get", json!({}));
    assert_eq!(spots(&h), Vec::<Value>::new());

    let r = result(
        &h,
        "spot.add",
        json!({"mode": "heal", "points": [[0.4, 0.5]], "size": 0.03, "feather": 20, "opacity": 90, "source": [0.1, 0.0]}),
    );
    assert_eq!(r["index"], 0);
    let s = spots(&h);
    assert_eq!(s.len(), 1);
    assert_eq!(s[0]["mode"], "heal");
    assert_eq!(xy(&s[0]["points"][0]), (0.4, 0.5));
    assert_eq!(s[0]["size"], 0.03);
    assert_eq!(s[0]["feather"], 20.0);
    assert_eq!(s[0]["opacity"], 90.0);
    assert_eq!(xy(&s[0]["source_offset"]), (0.1, 0.0));

    // Clone with no source given: the engine picks one now and stores it, so it stays put at every size.
    result(
        &h,
        "spot.add",
        json!({"mode": "clone", "points": [[0.7, 0.3]]}),
    );
    let s = spots(&h);
    assert_eq!(s[1]["mode"], "clone");
    assert!(
        s[1]["source_offset"].is_object(),
        "an automatic source is resolved at add: {}",
        s[1]
    );
    assert_eq!(s[1]["size"], 0.02, "the engine's default size");

    let before = spots(&h);
    result(
        &h,
        "spot.update",
        json!({"index": 0, "move": [0.05, -0.1], "size": 0.05}),
    );
    let s = spots(&h);
    let (x, y) = xy(&s[0]["points"][0]);
    assert!(
        (x - 0.45).abs() < 1e-12 && (y - 0.4).abs() < 1e-12,
        "{x} {y}"
    );
    assert_eq!(s[0]["size"], 0.05);
    assert_eq!(
        s[0]["source_offset"], before[0]["source_offset"],
        "the source moves with the target"
    );
    assert_eq!(s[1], before[1], "only the spot named");

    result(
        &h,
        "spot.update",
        json!({"index": 0, "size": 9.0, "feather": -5, "opacity": 500, "mode": "clone", "source": [0.0, 0.2]}),
    );
    let s = spots(&h);
    assert_eq!(s[0]["size"], 0.25, "clamped");
    assert_eq!(s[0]["feather"], 0.0);
    assert_eq!(s[0]["opacity"], 100.0);
    assert_eq!(s[0]["mode"], "clone");
    assert_eq!(xy(&s[0]["source_offset"]), (0.0, 0.2));

    let before = spots(&h);
    let r = result(&h, "spot.refreshSource", json!({"index": 1}));
    assert!(r["source"].is_array(), "{r}");
    let s = spots(&h);
    assert_ne!(s[1]["source_offset"], before[1]["source_offset"]);
    assert_eq!(s[0], before[0]);

    result(&h, "spot.delete", json!({"index": 0}));
    let s = spots(&h);
    assert_eq!(s.len(), 1);
    assert_eq!(s[0]["mode"], "clone");
    assert_eq!(
        xy(&s[0]["points"][0]),
        (0.7, 0.3),
        "the other spot is now index 0"
    );

    let mut rest = result(&h, "develop.get", json!({}));
    let mut kept = start.clone();
    rest.as_object_mut().unwrap().remove("spots");
    kept.as_object_mut().unwrap().remove("spots");
    assert_eq!(rest, kept, "nothing but the spots changes");
}

#[test]
fn spot_edits_must_name_their_spot_and_bad_ones_change_nothing() {
    let h = session();
    photo(&h);
    result(&h, "spot.add", json!({"points": [[0.5, 0.5]]}));
    let start = result(&h, "develop.get", json!({}));
    for (id, p) in [
        ("spot.update", json!({"size": 0.1})),
        ("spot.update", json!({"index": "0", "size": 0.1})),
        ("spot.update", json!({"index": -1, "size": 0.1})),
        ("spot.delete", json!({})),
        ("spot.refreshSource", json!({})),
    ] {
        let r = h.execute(id, &p);
        assert_eq!(r["kind"], "BadParams", "{id} {p}: {r}");
    }
    for (id, p) in [
        ("spot.update", json!({"index": 3, "size": 0.1})),
        ("spot.delete", json!({"index": 1})),
        ("spot.add", json!({"points": []})),
        (
            "spot.add",
            json!({"mode": "smudge", "points": [[0.5, 0.5]]}),
        ),
    ] {
        let r = h.execute(id, &p);
        assert_eq!(r["ok"], false, "{id} {p}: {r}");
    }
    assert_eq!(result(&h, "develop.get", json!({})), start);
}

#[test]
fn spot_neighbours_are_still_not_allowed() {
    let h = session();
    photo(&h);
    let start = result(&h, "develop.get", json!({}));
    for id in [
        "spot.select",
        "spot.findDust",
        "spot.findBlemishes",
        "redeye.catchlight",
    ] {
        assert_eq!(
            h.execute(id, &json!({"index": 0}))["kind"],
            "notAllowed",
            "{id}"
        );
    }
    assert_eq!(result(&h, "develop.get", json!({})), start);
}

#[test]
fn spots_survive_replace_settings_as_written() {
    let h = session();
    let id = photo(&h);
    result(
        &h,
        "spot.add",
        json!({"mode": "heal", "points": [[0.2, 0.3]], "source": [0.05, 0.05]}),
    );
    let doc = result(&h, "develop.get", json!({}));
    result(&h, "spot.delete", json!({"index": 0}));
    assert!(spots(&h).is_empty());
    result(&h, "lt.replaceSettings", json!({"id": id, "settings": doc}));
    assert_eq!(result(&h, "develop.get", json!({})), doc);
}

/// A spot's point, its source and an automatic spot's point sit exactly on a brush stroke's three points, so after any
/// turn they must sit where the engine's own mask turn puts those points.
#[test]
fn a_rotate_turns_spots_exactly_as_the_engine_turns_masks_and_a_flip_moves_neither() {
    let h = session();
    let id = photo(&h);
    let mut doc = result(&h, "develop.get", json!({}));
    doc["spots"] = json!([
        {"mode": "heal", "points": [{"x": 0.2, "y": 0.3}], "size": 0.03, "feather": 40.0, "opacity": 100.0,
         "source_offset": {"x": 0.1, "y": -0.05}},
        {"mode": "remove", "points": [{"x": 0.7, "y": 0.6}], "size": 0.02, "feather": 50.0, "opacity": 80.0,
         "source_offset": null},
    ]);
    doc["masks"] = json!([{"id": 1, "on_photo": true, "components": [{"shape": {"kind": "brush", "strokes": [
        {"points": [{"x": 0.2, "y": 0.3}, {"x": 0.3, "y": 0.25}, {"x": 0.7, "y": 0.6}]}]}}]}]);
    result(&h, "lt.replaceSettings", json!({"id": id, "settings": doc}));
    let start = result(&h, "develop.get", json!({}));
    let xy = |v: &Value| (v["x"].as_f64().unwrap(), v["y"].as_f64().unwrap());
    let near =
        |a: (f64, f64), b: (f64, f64)| (a.0 - b.0).abs() < 1e-12 && (a.1 - b.1).abs() < 1e-12;
    let check = |label: &str| {
        let d = result(&h, "develop.get", json!({}));
        let brush = &d["masks"][0]["components"][0]["shape"]["strokes"][0]["points"];
        let (spot, auto) = (&d["spots"][0], &d["spots"][1]);
        let centre = xy(&spot["points"][0]);
        let offset = xy(&spot["source_offset"]);
        assert!(
            near(centre, xy(&brush[0])),
            "{label}: spot {centre:?} against {}",
            brush[0]
        );
        assert!(
            near((centre.0 + offset.0, centre.1 + offset.1), xy(&brush[1])),
            "{label}: source {offset:?}"
        );
        assert!(
            near(xy(&auto["points"][0]), xy(&brush[2])),
            "{label}: automatic spot"
        );
        assert!(
            auto["source_offset"].is_null(),
            "{label}: an automatic source stays automatic"
        );
        for (i, s) in [spot, auto].into_iter().enumerate() {
            for k in ["size", "feather", "opacity", "mode"] {
                assert_eq!(s[k], start["spots"][i][k], "{label}: {k} of spot {i}");
            }
        }
    };
    result(&h, "photo.rotateRight", json!({}));
    check("right");
    assert_ne!(
        spots(&h),
        start["spots"].as_array().unwrap().clone(),
        "a quarter turn moves the spots"
    );
    result(&h, "photo.rotateLeft", json!({}));
    check("right then left");
    result(&h, "photo.rotateLeft", json!({}));
    check("left");
    for n in 0..4 {
        result(&h, "photo.rotateRight", json!({}));
        check(&format!("turn {n}"));
    }
    result(&h, "photo.rotateRight", json!({}));
    let back = result(&h, "develop.get", json!({}));
    assert_eq!(back["orientation"], start["orientation"]);
    for (got, want) in back["spots"]
        .as_array()
        .unwrap()
        .iter()
        .zip(start["spots"].as_array().unwrap())
    {
        assert!(
            near(xy(&got["points"][0]), xy(&want["points"][0])),
            "a full circle puts {got} back at {want}"
        );
        if !want["source_offset"].is_null() {
            assert!(near(xy(&got["source_offset"]), xy(&want["source_offset"])));
        }
    }
    let before_flips = spots(&h);
    let masks = result(&h, "develop.get", json!({}))["masks"].clone();
    for flip in ["photo.flipHorizontal", "photo.flipVertical"] {
        result(&h, flip, json!({}));
        assert_eq!(spots(&h), before_flips, "{flip} leaves the spots");
        assert_eq!(
            result(&h, "develop.get", json!({}))["masks"],
            masks,
            "{flip} leaves the masks"
        );
    }
}

/// A 2x2x2 `.cube` LUT (the identity with red lifted), titled when `title` is given.
fn cube_text(title: Option<&str>) -> String {
    let mut t = title
        .map(|t| format!("TITLE \"{t}\"\n"))
        .unwrap_or_default();
    t.push_str("LUT_3D_SIZE 2\n");
    for b in [0.0, 1.0] {
        for g in [0.0, 1.0] {
            for r in [0.2, 1.0] {
                t.push_str(&format!("{r} {g} {b}\n"));
            }
        }
    }
    t
}

fn lut_entries(h: &LtSession) -> Vec<Value> {
    result(h, "profiles.list", json!({}))
        .as_array()
        .expect("list")
        .iter()
        .filter(|p| p["id"].as_str().is_some_and(|id| id.starts_with("lut:")))
        .cloned()
        .collect()
}

// PRE1b: `lt.importLutProfiles` gives the `.cube` files directly in the session's own `lutProfileRoot` to the engine's
// `profile.import`, in name order, each once; they list under `Imported` and a photo can take them. Any other folder,
// or none configured, is refused. Nothing is written into the folder.
#[test]
fn lut_profiles_are_imported_only_from_the_sessions_own_folder_and_only_once() {
    let root = scratch().join(format!("lut-{}", line!()));
    let other = scratch().join(format!("lut-{}-other", line!()));
    for dir in [&root, &other, &root.join("sub")] {
        std::fs::create_dir_all(dir).expect("folder");
    }
    std::fs::write(root.join("b.cube"), cube_text(Some("Warm Test"))).expect("fixture");
    std::fs::write(root.join("a.CUBE"), cube_text(None)).expect("fixture");
    std::fs::write(root.join("notes.txt"), "not a LUT").expect("fixture");
    std::fs::write(root.join("sub").join("deep.cube"), cube_text(Some("Deep"))).expect("fixture");
    std::fs::write(other.join("other.cube"), cube_text(Some("Other"))).expect("fixture");
    let before: Vec<_> = std::fs::read_dir(&root)
        .expect("list")
        .map(|e| e.expect("entry").file_name())
        .collect();

    let h = new_session(&json!({"lensDatabase": false, "lutProfileRoot": root.to_string_lossy()}));
    lightcraft_engine::demo::load(&mut h.lock());
    for asked in [
        json!({"folder": other.to_string_lossy()}),
        json!({"folder": "relative"}),
        json!({"folder": 7}),
        json!({}),
    ] {
        let r = h.execute("lt.importLutProfiles", &asked);
        assert_eq!(r["kind"], "refused", "{asked}: {r}");
    }
    assert!(lut_entries(&h).is_empty(), "nothing was read");

    let folder = json!({"folder": root.to_string_lossy()});
    let first = result(&h, "lt.importLutProfiles", folder.clone());
    let ids: Vec<&str> = first["imported"]
        .as_array()
        .expect("imported")
        .iter()
        .filter_map(|p| p["id"].as_str())
        .collect();
    assert_eq!(ids, ["lut:imported-a", "lut:imported-warm-test"], "{first}");
    let listed = lut_entries(&h);
    assert_eq!(listed.len(), 2, "{listed:?}");
    assert!(
        listed.iter().all(|p| p["group"] == "Imported"),
        "{listed:?}"
    );
    assert_eq!(
        result(&h, "lt.importLutProfiles", folder.clone())["imported"],
        json!([]),
        "a second ask adds nothing twice"
    );

    // another table under the same name (v0.23.0 reuses an identical copy as `existing`)
    std::fs::write(
        root.join("c.cube"),
        cube_text(Some("Warm Test")).replace("0.2 ", "0.3 "),
    )
    .expect("fixture");
    let later = result(&h, "lt.importLutProfiles", folder);
    assert_eq!(
        later["imported"][0]["id"], "lut:imported-warm-test-2",
        "{later}"
    );

    photo(&h);
    result(
        &h,
        "develop.profile",
        json!({"id": "lut:imported-warm-test"}),
    );
    assert_eq!(
        result(&h, "develop.get", json!({}))["profile"]["id"],
        "lut:imported-warm-test"
    );
    let mut after: Vec<_> = std::fs::read_dir(&root)
        .expect("list")
        .map(|e| e.expect("entry").file_name())
        .collect();
    after.retain(|n| n != "c.cube");
    let mut before = before;
    before.sort();
    after.sort();
    assert_eq!(after, before, "nothing written into the folder");

    let unrooted = new_session(&json!({"lensDatabase": false}));
    let r = unrooted.execute(
        "lt.importLutProfiles",
        &json!({"folder": root.to_string_lossy()}),
    );
    assert_eq!(r["kind"], "refused", "{r}");
}

/// A 1200 x 800 PNG of fine diagonal stripes of several periods: detail at and above a reduced picture's limit.
fn detailed_photo(h: &LtSession) -> u64 {
    let (w, ht) = (1200usize, 800usize);
    let path = scratch().join("q1b-detail.png");
    if !path.exists() {
        let file = std::io::BufWriter::new(std::fs::File::create(&path).expect("png"));
        let mut enc = png::Encoder::new(file, w as u32, ht as u32);
        enc.set_color(png::ColorType::Rgb);
        enc.set_depth(png::BitDepth::Eight);
        let pixels: Vec<u8> = (0..ht)
            .flat_map(|y| (0..w).map(move |x| (x, y)))
            .flat_map(|(x, y)| {
                let period = 3 + (x / 200);
                [if (x + y) % period < period / 2 {
                    200
                } else {
                    60
                }; 3]
            })
            .collect();
        let mut writer = enc.write_header().expect("header");
        writer.write_image_data(&pixels).expect("pixels");
    }
    let report = h.execute(
        "library.import",
        &json!({"paths": [path.to_string_lossy()], "mode": "add"}),
    );
    assert_eq!(report["ok"], true, "{report}");
    report["result"]["imported"][0].as_u64().expect("imported")
}

/// Mean squared step between neighbouring pixels' luma, along rows: how much fine detail a picture keeps.
pub(crate) fn detail(data: &[[u8; 4]], w: usize) -> f64 {
    let luma: Vec<f64> = data
        .iter()
        .map(|p| 0.299 * f64::from(p[0]) + 0.587 * f64::from(p[1]) + 0.114 * f64::from(p[2]))
        .collect();
    let steps: Vec<f64> = (0..data.len() / w)
        .flat_map(|y| (1..w).map(move |x| (y, x)))
        .map(|(y, x)| (luma[y * w + x] - luma[y * w + x - 1]).powi(2))
        .collect();
    steps.iter().sum::<f64>() / steps.len() as f64
}

// RIM1 (reverses Q1b's sharp filter): every screen render keeps the engine's smooth downscale, under the engine's own
// result key.
#[test]
fn screen_renders_keep_the_smooth_filter() {
    let h = session();
    let id = photo(&h);
    for long in [480, 1000] {
        let job = h
            .lock()
            .loupe_job(PhotoId(id), long, long, true)
            .expect("job");
        let screen = crate::for_screen(job.clone());
        assert_eq!(
            screen.request.downscale,
            lightcraft_engine::pipeline::Downscale::Smooth
        );
        assert_eq!(screen.key, job.key);
    }
}

// Q1b: a smaller picture of the same edits is rendered at its size, not the kept larger one box-averaged down; the
// kept one at the same size is still used.
#[test]
fn a_smaller_screen_render_is_not_the_kept_larger_one_shrunk() {
    let h = session();
    let id = detailed_photo(&h);
    let large = h.render(id, 1000, 1000, 0, 1).expect("large");
    assert_eq!((large.width, large.height), (1000, 667));
    let job = |long: usize| {
        h.lock()
            .loupe_job(PhotoId(id), long, long, true)
            .expect("job")
    };
    assert!(
        crate::for_screen(job(1000)).view_cache.is_some(),
        "the kept one, at its own size"
    );
    assert!(
        crate::for_screen(job(900)).view_cache.is_none(),
        "rendered at 900"
    );
    let small = h.render(id, 900, 900, 0, 2).expect("small");
    assert_eq!((small.width, small.height), (900, 600));
    let mut fresh = job(900);
    fresh.view_cache = None;
    let fresh = crate::for_screen(fresh)
        .run()
        .rendered
        .expect("render")
        .image;
    assert_eq!(
        small.pixels,
        fresh.data.iter().flatten().copied().collect::<Vec<u8>>()
    );
}

/// LB3: a depth map LightTable stores with `lensBlur.setDepth` is in the settings, comes back through
/// `lt.replaceSettings` (a sidecar's load) as it went in, and `null` removes it; a damaged one is refused.
#[test]
fn a_stored_depth_map_round_trips_and_null_removes_it() {
    let h = session();
    let id = photo(&h);
    // 4 x 3 bytes (0, 50, 100, 200 a row), raw DEFLATE (stored block) + base64, as Swift's Compression writes it.
    let map = json!({"width": 4, "height": 3, "data": "AQwA8/8AMmTIADJkyAAyZMg="});
    result(&h, "lensBlur.setDepth", json!({"map": map}));
    let saved = result(&h, "develop.get", json!({}));
    assert_eq!(saved["lens_blur"]["depth_map"], map);
    assert!(
        saved["lens_blur"].get("depth").is_none(),
        "focusing by depth stays LB4's"
    );

    result(&h, "lensBlur.setDepth", json!({"map": null}));
    assert!(
        result(&h, "develop.get", json!({}))["lens_blur"]
            .get("depth_map")
            .is_none()
    );
    result(
        &h,
        "lt.replaceSettings",
        json!({"id": id, "settings": saved}),
    );
    assert_eq!(
        result(&h, "develop.get", json!({}))["lens_blur"]["depth_map"],
        map
    );

    let damaged = h.execute(
        "lensBlur.setDepth",
        &json!({"map": {"width": 5, "height": 3, "data": "AQwA8/8AMmTIADJkyAAyZMg="}}),
    );
    assert_eq!(damaged["ok"], false, "{damaged}");
}

/// Where the tests that need real raws look: the folder `LT_SAMPLES` names, else `~/LightTable-samples`. None are in the
/// repository.
pub(crate) fn samples_dir() -> std::path::PathBuf {
    std::env::var_os("LT_SAMPLES").map_or_else(
        || {
            std::path::PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
                .join("LightTable-samples")
        },
        std::path::PathBuf::from,
    )
}

/// A real sample at `path`, or `None`, which skips the test, when it is not there. Skipping is only for a Mac that was
/// never given samples: with `LT_SAMPLES` or `var` (the file's own variable) set, a missing file fails the test, since
/// a skipped one counts as passed. `cargo test -- --nocapture` lists the files that were really read.
pub(crate) fn real_file(path: std::path::PathBuf, var: &str) -> Option<std::path::PathBuf> {
    if path.is_file() {
        eprintln!("real sample: {}", path.display());
        return Some(path);
    }
    let named = ["LT_SAMPLES", var]
        .iter()
        .any(|v| std::env::var_os(v).is_some());
    assert!(!named, "no sample at {}", path.display());
    eprintln!("no sample at {}: skipped", path.display());
    None
}

/// The sample `var` names, else `name` in the samples folder (`real_file`).
pub(crate) fn sample(var: &str, name: &str) -> Option<std::path::PathBuf> {
    let path =
        std::env::var_os(var).map_or_else(|| samples_dir().join(name), std::path::PathBuf::from);
    real_file(path, var)
}
