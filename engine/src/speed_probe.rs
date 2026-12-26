//! SPEED: what the editor asks of the engine, timed on real raws, with a hash of every picture
//! and file it makes. Not a check, a measurement: ignored, run on its own with --release:
//!
//! `LT_SPEED_SOURCES=/abs/A.CR2:/abs/B.RAF LT_SPEED_GPU=1 rustup run stable cargo test --release --manifest-path
//! engine/Cargo.toml speed_probe -- --ignored --nocapture`
//!
//! `BENCH` lines are times, `HASH` lines are the output: a change that must not touch pixels gives the same `HASH` lines
//! before and after (`diff` them), with the GPU and without (`LIGHTCRAFT_GPU=0`, with `LT_SPEED_GPU` unset; unset alone,
//! the engine still takes a GPU it finds). Sources are only read.

use crate::export::strips_tests::peaks;
use crate::tests::{scratch, session};
use crate::{LtSession, RENDER_DRAFT, Rendered, new_session};
use serde_json::{Value, json};
use std::hash::{DefaultHasher, Hasher};
use std::time::Instant;

const BOX: (u32, u32) = (2400, 1720);

fn hash(bytes: &[u8]) -> u64 {
    let mut h = DefaultHasher::new();
    h.write(bytes);
    h.finish()
}

fn ok(h: &LtSession, id: &str, p: Value) -> Value {
    let r = h.execute(id, &p);
    assert_eq!(r["ok"], true, "{id}: {r}");
    r["result"].clone()
}

fn median(mut v: Vec<f64>) -> f64 {
    v.sort_by(f64::total_cmp);
    v[v.len() / 2]
}

fn timed<T>(f: impl FnOnce() -> T) -> (f64, T) {
    let started = Instant::now();
    let out = f();
    (started.elapsed().as_secs_f64() * 1000.0, out)
}

fn picture(name: &str, what: &str, r: &Rendered) {
    let bins: Vec<u8> = r.histogram.iter().flat_map(|n| n.to_le_bytes()).collect();
    println!(
        "HASH {name} {what} {}x{} {:016x} {:016x}",
        r.width,
        r.height,
        hash(&r.pixels),
        hash(&bins)
    );
}

/// Each control dragged on its own over the photo's plain edits: name, id, from, to.
const DRAGS: &[(&str, f64, f64)] = &[
    ("light.exposure", 0.1, 1.2),
    ("light.highlights", -10.0, -70.0),
    ("effects.texture", 5.0, 50.0),
    ("effects.dehaze", 5.0, 40.0),
    ("detail.sharpenAmount", 30.0, 90.0),
    ("detail.nrLuminance", 10.0, 60.0),
    ("vignette.amount", -5.0, -50.0),
    ("light.whites", 5.0, 40.0),
];

/// Masks step 1: the first `count` of these masks over the photo's plain edits, a small adjustment each.
fn masks(count: usize) -> Value {
    let kinds = [
        json!({"kind": "linear", "start": {"x": 0.5, "y": 0.0}, "end": {"x": 0.5, "y": 0.6}}),
        json!({"kind": "radial", "center": {"x": 0.4, "y": 0.5}, "rx": 0.25, "ry": 0.2, "angle": 20, "feather": 50, "invert": false}),
        json!({"kind": "brush", "strokes": [{"points": [[0.2, 0.3], [0.5, 0.4], [0.8, 0.7]], "size": 0.05, "feather": 50, "flow": 100}]}),
        json!({"kind": "luminanceRange", "lo": 0.5, "hi": 1.0, "lo_feather": 0.1, "hi_feather": 0.1}),
    ];
    (0..count)
        .map(|i| {
            json!({"id": i + 1, "name": format!("Mask {}", i + 1), "on_photo": true,
                "components": [{"shape": kinds[i % kinds.len()]}], "adjust": {"exposure": 0.1 * (i + 1) as f64}})
        })
        .collect()
}

const HEAVY: &str = r#"{"light.exposure":0.4,"light.contrast":12,"light.highlights":-40,"light.shadows":30,
    "effects.texture":20,"effects.dehaze":10,"detail.sharpenAmount":60,"detail.nrLuminance":25,"vignette.amount":-20}"#;

#[test]
#[ignore = "a measurement: renders real raw files, run on its own with --release"]
fn speed_probe() {
    let Ok(list) = std::env::var("LT_SPEED_SOURCES") else {
        return;
    };
    if std::env::var_os("LT_SPEED_GPU").is_some() {
        lightcraft_engine::gpu::warm_up();
        let started = Instant::now();
        while !lightcraft_engine::gpu::ready() && started.elapsed().as_secs() < 60 {
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        // (ready also when the device failed, as in a sandbox that hides it: the run would then time the CPU)
        assert!(lightcraft_engine::gpu::available(), "no GPU device");
    }
    let mut h = session();
    // LT_SPEED_ORIGINALS_MB: with the originals the Mac app keeps (`originalsBudgetMb`), else the engine's one.
    if let Some(mb) = std::env::var("LT_SPEED_ORIGINALS_MB")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
    {
        h = new_session(&json!({"lensDatabase": false, "originalsBudgetMb": mb}));
    }
    let photos: Vec<(String, u64)> = list
        .split(':')
        .map(|path| {
            let r = ok(
                &h,
                "library.import",
                json!({"paths": [path], "mode": "add"}),
            );
            let name = std::path::Path::new(path)
                .extension()
                .expect("a raw")
                .to_string_lossy()
                .into_owned();
            (name, r["imported"][0].as_u64().expect("imported"))
        })
        .collect();
    let mut request = 0;
    let mut fit = |id: u64, flags: u32| {
        request += 1;
        h.render(id, BOX.0, BOX.1, flags, request).expect("render")
    };
    let select = |id: u64| ok(&h, "library.select", json!({"ids": [id], "active": id}));

    for (name, id) in &photos {
        let id = *id;
        select(id);
        let plain = ok(&h, "develop.get", json!({"id": id}));
        let (ms, r) = timed(|| fit(id, 0));
        println!("BENCH {name} first fit {ms:.0} ms");
        picture(name, "fit", &r);

        for &(control, from, to) in DRAGS {
            let mut times = Vec::new();
            for step in 0..12 {
                let value = from + (to - from) * f64::from(step) / 11.0;
                let (ms, r) = timed(|| {
                    ok(&h, "develop.set", json!({"values": {control: value}}));
                    fit(id, RENDER_DRAFT)
                });
                if step == 11 {
                    picture(name, &format!("draft {control}"), &r);
                }
                times.push(ms);
            }
            let (ms, r) = timed(|| fit(id, 0));
            picture(name, &format!("full {control}"), &r);
            println!(
                "BENCH {name} drag {control}: first {:.0} ms, then median {:.1} ms, release {ms:.0} ms",
                times[0],
                median(times[1..].to_vec())
            );
            ok(
                &h,
                "lt.replaceSettings",
                json!({"id": id, "settings": plain}),
            );
            fit(id, 0);
        }

        // 1:1: the first window, then five pans, then five edits in it.
        let p = h
            .lock()
            .catalog
            .photo(lightcraft_engine::catalog::PhotoId(id))
            .expect("photo")
            .clone();
        let full = (p.width, p.height);
        let at = |i: u32| {
            (
                full.0 / 4 + 40 * i,
                full.1 / 4 + 30 * i,
                BOX.0.min(full.0 / 2),
                BOX.1.min(full.1 / 2),
            )
        };
        let (first, r) = timed(|| h.render_region(id, full, at(0), 0, 1).expect("region"));
        picture(name, "1:1", &r);
        let pans: Vec<f64> = (1..6)
            .map(|i| {
                let (ms, r) = timed(|| h.render_region(id, full, at(i), 0, 1).expect("region"));
                if i == 5 {
                    picture(name, "1:1 pan", &r);
                }
                ms
            })
            .collect();
        let edits: Vec<f64> = (1..6)
            .map(|i| {
                ok(
                    &h,
                    "develop.set",
                    json!({"values": {"light.exposure": 0.1 * f64::from(i)}}),
                );
                timed(|| {
                    h.render_region(id, full, at(5), RENDER_DRAFT, 1)
                        .expect("region")
                })
                .0
            })
            .collect();
        println!(
            "BENCH {name} 1:1 first {first:.0} ms, pan {:.0} ms, edit {:.0} ms",
            median(pans),
            median(edits)
        );

        let heavy: Value = serde_json::from_str(HEAVY).expect("json");
        for (what, values) in [("plain", None), ("heavy", Some(heavy))] {
            ok(
                &h,
                "lt.replaceSettings",
                json!({"id": id, "settings": plain}),
            );
            if let Some(v) = values {
                ok(&h, "develop.set", json!({"values": v}));
                let (ms, r) = timed(|| fit(id, 0));
                println!("BENCH {name} heavy edits set {ms:.0} ms");
                picture(name, "heavy fit", &r);
            }
            for (file, extra) in [
                ("full.jpg", json!({"format": "jpeg", "quality": 90})),
                (
                    "2048.jpg",
                    json!({"format": "jpeg", "quality": 90, "longEdge": 2048}),
                ),
                (
                    "full.tif",
                    json!({"format": "tiff", "bitDepth": 16, "compression": "lzw"}),
                ),
            ] {
                let target = scratch().join(format!("speed-{name}-{what}-{file}"));
                let mut p = json!({"id": id, "target": target.to_string_lossy()});
                for (k, v) in extra.as_object().expect("object") {
                    p[k] = v.clone();
                }
                let (ms, _) = timed(|| ok(&h, "app.export", p));
                let bytes = std::fs::read(&target).expect("written");
                println!("BENCH {name} export {what} {file} {ms:.0} ms");
                println!(
                    "HASH {name} export {what} {file} {} {:016x}",
                    bytes.len(),
                    hash(&bytes)
                );
            }
        }
        ok(
            &h,
            "lt.replaceSettings",
            json!({"id": id, "settings": plain}),
        );
        fit(id, 0);
    }

    // Stepping between photos already opened: each one's fit picture again, nothing changed.
    for round in 0..2 {
        for (name, id) in photos.iter().rev() {
            select(*id);
            let (ms, r) = timed(|| fit(*id, 0));
            println!("BENCH {name} back again (round {round}) {ms:.0} ms");
            picture(name, &format!("back {round}"), &r);
        }
    }
    println!("BENCH peak {} MB", peaks().0 >> 20);

    // Masks step 1: the same questions with 0, 1, 4 and 8 masks. Last, so nothing above changes.
    for (name, id) in &photos {
        let id = *id;
        select(id);
        let plain = ok(&h, "develop.get", json!({"id": id}));
        let p = h
            .lock()
            .catalog
            .photo(lightcraft_engine::catalog::PhotoId(id))
            .expect("photo")
            .clone();
        let full = (p.width, p.height);
        let window = (
            full.0 / 4,
            full.1 / 4,
            BOX.0.min(full.0 / 2),
            BOX.1.min(full.1 / 2),
        );
        for count in [0, 1, 4, 8] {
            let mut settings = plain.clone();
            settings["masks"] = masks(count);
            let set = || {
                ok(
                    &h,
                    "lt.replaceSettings",
                    json!({"id": id, "settings": settings}),
                )
            };
            set();
            let r = fit(id, 0);
            picture(name, &format!("masks {count} fit"), &r);
            // A slider of the photo's, then (with a mask) the last mask's own exposure, in the fit picture and at 1:1:
            // the median of the drag, then the full picture on release.
            let mut drag = |on_mask: bool, zoomed: bool| {
                let times = (1..12).map(|i| {
                    let ev = 0.1 * f64::from(i);
                    timed(|| {
                        if on_mask {
                            ok(
                                &h,
                                "mask.adjust",
                                json!({"id": count, "values": {"exposure": ev}}),
                            );
                        } else {
                            ok(&h, "develop.set", json!({"values": {"light.exposure": ev}}));
                        }
                        if zoomed {
                            h.render_region(id, full, window, RENDER_DRAFT, 1)
                                .expect("region")
                        } else {
                            fit(id, RENDER_DRAFT)
                        }
                    })
                    .0
                });
                let edit = median(times.collect());
                let (release, _) = timed(|| {
                    if zoomed {
                        h.render_region(id, full, window, 0, 1).expect("region")
                    } else {
                        fit(id, 0)
                    }
                });
                (edit, release)
            };
            let (photo_fit, fit_release) = drag(false, false);
            let mask_fit = if count > 0 { drag(true, false).0 } else { 0.0 };
            set();
            let (zoom, r) = timed(|| h.render_region(id, full, window, 0, 1).expect("region"));
            picture(name, &format!("masks {count} 1:1"), &r);
            let (photo_zoom, zoom_release) = drag(false, true);
            let mask_zoom = if count > 0 { drag(true, true).0 } else { 0.0 };
            set();
            let target = scratch().join(format!("speed-{name}-masks-{count}.jpg"));
            let (export, _) = timed(|| {
                ok(
                    &h,
                    "app.export",
                    json!({"id": id, "target": target.to_string_lossy(), "format": "jpeg", "quality": 90}),
                )
            });
            let bytes = std::fs::read(&target).expect("written");
            println!(
                "HASH {name} masks {count} export {} {:016x}",
                bytes.len(),
                hash(&bytes)
            );
            println!(
                "BENCH {name} masks {count}: fit edit {photo_fit:.1} ms, release {fit_release:.1} ms, mask edit {mask_fit:.1} ms; \
                 1:1 first {zoom:.0} ms, edit {photo_zoom:.1} ms, release {zoom_release:.1} ms, mask edit {mask_zoom:.1} ms; export {export:.0} ms"
            );
        }
        ok(
            &h,
            "lt.replaceSettings",
            json!({"id": id, "settings": plain}),
        );
    }

    // Masks step 2: a mask shown over the picture, its first render and then as its shape is dragged.
    for (name, id) in &photos {
        let id = *id;
        select(id);
        let plain = ok(&h, "develop.get", json!({"id": id}));
        let mut settings = plain.clone();
        settings["masks"] = masks(1);
        ok(
            &h,
            "lt.replaceSettings",
            json!({"id": id, "settings": settings}),
        );
        let full = {
            let s = h.lock();
            let p = s.catalog.photo(lightcraft_engine::catalog::PhotoId(id));
            p.map(|p| (p.width, p.height)).expect("photo")
        };
        let window = (
            full.0 / 4,
            full.1 / 4,
            BOX.0.min(full.0 / 2),
            BOX.1.min(full.1 / 2),
        );
        for (what, zoom) in [("fit", false), ("1:1", true)] {
            let shot = |mask, flags| {
                let r = if zoom {
                    h.render_region_mask(id, mask, full, window, flags, 1)
                } else {
                    h.render_mask(id, mask, BOX, flags, 1)
                };
                r.expect("render")
            };
            shot(None, 0);
            let drag = |mask, flags| {
                let times = (0..12).map(|i| {
                    let end = 0.4 + 0.02 * f64::from(i);
                    let shape = json!({"kind": "linear", "start": {"x": 0.5, "y": 0.0}, "end": {"x": 0.5, "y": end}});
                    timed(|| {
                        ok(&h, "mask.update", json!({"id": 1, "shape": shape}));
                        shot(mask, flags)
                    })
                    .0
                });
                median(times.collect())
            };
            let (without, draft, release) = (
                drag(None, RENDER_DRAFT),
                drag(Some(1), RENDER_DRAFT),
                drag(Some(1), 0),
            );
            println!(
                "BENCH {name} mask dragged {what}: not shown {without:.1} ms, shown {draft:.1} ms, shown at full quality {release:.1} ms"
            );
        }
        ok(
            &h,
            "lt.replaceSettings",
            json!({"id": id, "settings": plain}),
        );
    }
    println!(
        "BENCH GPU {:?}, peak with masks {} MB",
        lightcraft_engine::gpu::adapter_name(),
        peaks().0 >> 20
    );
}
