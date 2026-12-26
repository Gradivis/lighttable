//! Q1b: what one loupe fit render costs ("Q1b"). Not a check, a measurement: ignored, run on its
//! own with --release, one source per process so the peak memory (`/usr/bin/time -l`) is that source's alone:
//!
//! `LT_FIT_PROBE_SOURCE=/abs/IMG.CR2 LT_FIT_PROBE_SIZES=2400x1500,3584x2240 LT_FIT_PROBE_GPU=1 rustup run stable cargo
//! test --release --manifest-path engine/Cargo.toml fit_probe -- --ignored --nocapture`
//!
//! For each size: the first render (the source decoded at the level that size needs), an exposure change at that size
//! (the resampled source reused), and the same render again (the stage cache's hit). Then, the source decoded, the
//! same picture with the engine's soft preview filter and with the sharp one the loupe now uses (Q1b): time and fine
//! detail (mean squared luma step, `tests::detail`). Nothing is written beside the source. `LT_FIT_PROBE_FIT_ONLY=1`
//! skips the filter comparison, so the peak memory is the fit renders' alone (LOUPE1's before and after).

use crate::tests::{detail, session};
use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::pipeline::Downscale;
use serde_json::json;
use std::time::Instant;

#[test]
#[ignore = "a measurement: renders a real raw file, run on its own with --release"]
fn fit_probe() {
    let Ok(source) = std::env::var("LT_FIT_PROBE_SOURCE") else {
        return;
    };
    let sizes: Vec<(u32, u32)> = std::env::var("LT_FIT_PROBE_SIZES")
        .unwrap_or_else(|_| "2400x1500".into())
        .split(',')
        .map(|s| {
            let (w, h) = s.split_once('x').expect("WxH");
            (w.parse().expect("width"), h.parse().expect("height"))
        })
        .collect();
    if std::env::var_os("LT_FIT_PROBE_GPU").is_some() {
        lightcraft_engine::gpu::warm_up();
        let started = Instant::now();
        while !lightcraft_engine::gpu::ready() && started.elapsed().as_secs() < 60 {
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        assert!(lightcraft_engine::gpu::ready(), "no GPU device");
    }
    let h = session();
    let report = h.execute("library.import", &json!({"paths": [source], "mode": "add"}));
    assert_eq!(report["ok"], true, "{report}");
    let id = report["result"]["imported"][0].as_u64().expect("imported");
    let picked = h.execute("library.select", &json!({"ids": [id], "active": id}));
    assert_eq!(picked["ok"], true, "{picked}");
    let mut request = 0;
    let mut timed = |w: u32, ht: u32| {
        request += 1;
        let started = Instant::now();
        let r = h.render(id, w, ht, 0, request).expect("render");
        (started.elapsed().as_secs_f64() * 1000.0, r.width, r.height)
    };
    for (i, (w, ht)) in sizes.iter().copied().enumerate() {
        let (first, rw, rh) = timed(w, ht);
        let merged = h.execute(
            "develop.merge",
            &json!({"settings": {"light": {"exposure": 0.1 * (i + 1) as f64}}}),
        );
        assert_eq!(merged["ok"], true, "{merged}");
        let (edit, ..) = timed(w, ht);
        let (again, ..) = timed(w, ht);
        println!(
            "FIT box {w}x{ht} -> {rw}x{rh}: first {first:.0} ms, exposure {edit:.0} ms, again {again:.0} ms"
        );
    }
    if std::env::var_os("LT_FIT_PROBE_FIT_ONLY").is_some() {
        return;
    }
    for (w, ht) in sizes {
        let mut job = h
            .lock()
            .loupe_job(PhotoId(id), w as usize, ht as usize, true)
            .expect("job");
        job.view_cache = None;
        for filter in [
            Downscale::Smooth,
            Downscale::Sharp,
            Downscale::Smooth,
            Downscale::Sharp,
        ] {
            let mut one = job.clone();
            one.request.downscale = filter;
            let started = Instant::now();
            let image = one.run().rendered.expect("render").image;
            let ms = started.elapsed().as_secs_f64() * 1000.0;
            println!(
                "FILTER {w}x{ht} {filter:?}: {ms:.0} ms, detail {:.2}",
                detail(&image.data, image.width)
            );
        }
    }
}
