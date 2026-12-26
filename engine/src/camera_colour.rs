//! `lt.cameraColourDng` (ND-TONE): a DNG of one photo's raw, carrying the colour the engine
//! opens that raw with, for Neural Denoise's finishing script to copy its colour tags from.
//!
//! A RAF or CR2 has no colour matrices of its own: the engine develops it with a look fitted to its embedded JPEG (tone
//! curve, hue/saturation map, baseline exposure, as-shot white). The engine's own DNG of the raw carries that look as
//! DNG tags, so a DNG with them renders as the raw does. Without them Neural Denoise's DNG rendered darker and with a
//! different white balance. `{id, target}`: `target` is an absolute path to a new `.dng` in a folder that exists; it is
//! never overwritten. Answers `{path}`.

use std::path::Path;

use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::export::{DngCompression, ExportFormat, ExportOptions, prepare_export};
use serde_json::{Value, json};

use crate::{LtSession, err, ok};

impl LtSession {
    pub(crate) fn camera_colour_dng(&self, p: &Value) -> Value {
        let Some(id) = p.get("id").and_then(Value::as_u64) else {
            return err("BadParams", "`lt.cameraColourDng` needs the photo's `id`");
        };
        let Some(target) = p.get("target").and_then(Value::as_str).map(Path::new) else {
            return err("BadParams", "`lt.cameraColourDng` needs a `target`");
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
        let options = ExportOptions {
            format: ExportFormat::Dng,
            dng_compression: DngCompression::Lossless,
            ..ExportOptions::default()
        };
        let prepared = match prepare_export(&mut self.lock(), PhotoId(id), &options, 1) {
            Ok(p) => p,
            Err(e) => return err("exportFailed", e),
        };
        // Decoding and encoding the raw runs without the session's lock, as an export does.
        let made = match prepared.run() {
            Ok(m) => m,
            Err(e) => return err("exportFailed", e),
        };
        let written = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(target)
            .and_then(|mut f| std::io::Write::write_all(&mut f, &made.bytes));
        match written {
            Ok(()) => ok(json!({"path": target.to_string_lossy()})),
            Err(e) => err("exportFailed", format!("{}: {e}", target.display())),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use serde_json::json;

    use crate::new_session;
    use crate::tests::scratch;

    /// The approved CR2 sample (`LT_RAW_SAMPLE`); `None` skips the test.
    fn sample() -> Option<PathBuf> {
        crate::tests::sample("LT_RAW_SAMPLE", "lt-raw-sample/5DM39758.CR2")
    }

    /// A CR2 has no colour matrices of its own: its DNG carries the look the engine opens it with, as DNG colour tags
    /// (a forward matrix, a tone curve, a baseline exposure). The target is written once, never overwritten.
    #[test]
    fn a_raw_gets_a_dng_with_the_colour_it_opens_with() {
        let Some(sample) = sample() else {
            return;
        };
        let dir = scratch().join("camera-colour");
        std::fs::create_dir_all(&dir).expect("folder");
        let raw = dir.join("IMG.CR2");
        std::fs::copy(&sample, &raw).expect("raw copy");
        let h = new_session(&json!({"lensDatabase": false}));
        let report = h.execute(
            "library.import",
            &json!({"paths": [raw.to_string_lossy()], "mode": "add"}),
        );
        assert_eq!(report["ok"], true, "{report}");
        let id = report["result"]["imported"][0].as_u64().expect("imported");

        let target = dir.join("IMG.colour.dng");
        let made = h.execute(
            "lt.cameraColourDng",
            &json!({"id": id, "target": target.to_string_lossy()}),
        );
        assert_eq!(made["ok"], true, "{made}");
        let bytes = std::fs::read(&target).expect("written");
        let dng = lightcraft_raw::decode(&bytes).expect("a DNG");
        assert!(dng.color.forward_matrix[0].is_some(), "no forward matrix");
        assert!(dng.color.profile.tone_curve.is_some(), "no tone curve");
        assert!(
            dng.color.baseline_exposure.abs() > 0.01,
            "no baseline exposure"
        );

        let again = h.execute(
            "lt.cameraColourDng",
            &json!({"id": id, "target": target.to_string_lossy()}),
        );
        assert_eq!(again["ok"], false, "{again}");
        assert_eq!(std::fs::read(&target).expect("kept"), bytes);
    }

    /// Mean R, G and B (0...255) of photo `id` rendered as the loupe opens it, 1024 px long edge.
    fn mean_rgb(h: &crate::LtSession, id: u64) -> [f64; 3] {
        let r = h.render(id, 1024, 1024, 0, 1).expect("renders");
        assert_eq!(r.pixels.len(), r.width * r.height * 4, "RGBA");
        let mut sums = [0.0; 3];
        for px in r.pixels.chunks_exact(4) {
            for k in 0..3 {
                sums[k] += f64::from(px[k]);
            }
        }
        sums.map(|s| (s / (r.width * r.height) as f64 * 10.0).round() / 10.0)
    }

    /// The 5D Mark III's first-generation profile, as LightTable ships it (`BundledCameraProfiles`).
    fn first_generation_profile() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(
            "../LightTableKit/Sources/LightTableKit/CameraProfiles/Canon_EOS_5D_Mark_III.json",
        )
    }

    /// The 5D Mark III's second-generation profile (CP2): not in the repository, only in a config folder where it was
    /// installed by hand (`LT_GEN2_PROFILE`, else LightTable's own); read, never changed. `None` skips that case.
    fn second_generation_profile() -> Option<PathBuf> {
        let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
        let path = std::env::var_os("LT_GEN2_PROFILE").map(PathBuf::from).unwrap_or_else(|| {
            home.join("Library/Application Support/LightTable/Engine/camera-profiles/Canon_EOS_5D_Mark_III-gen2.json")
        });
        assert!(
            path.is_file() || std::env::var_os("LT_GEN2_PROFILE").is_none(),
            "no profile at {}",
            path.display()
        );
        path.is_file().then_some(path)
    }

    /// The approved RAF sample (`LT_RAF_SAMPLE`, as SuperDenoiseTests); `None` skips that case.
    fn raf_sample() -> Option<PathBuf> {
        crate::tests::sample("LT_RAF_SAMPLE", "lt-raf-sample/DSCF6996.RAF")
    }

    /// The raw `sample` and the DNG `lt.cameraColourDng` makes of it, both opened as the loupe opens them, with
    /// `profiles` as the only camera profiles. Answers their mean RGB.
    fn raw_and_colour_dng(
        sample: &std::path::Path,
        label: &str,
        profiles: &[PathBuf],
    ) -> ([f64; 3], [f64; 3]) {
        let dir = scratch().join(format!("neural-dng-colour-{label}"));
        let config = dir.join("config");
        let folder = config.join("camera-profiles");
        std::fs::create_dir_all(&folder).expect("folder");
        for from in profiles {
            std::fs::copy(from, folder.join(from.file_name().expect("a file")))
                .expect("profile copy");
        }
        let raw = dir.join(sample.file_name().expect("a file"));
        std::fs::copy(sample, &raw).expect("raw copy");
        let h = new_session(&json!({"lensDatabase": false, "configDir": config.to_string_lossy()}));
        let report = h.execute(
            "library.import",
            &json!({"paths": [raw.to_string_lossy()], "mode": "add"}),
        );
        assert_eq!(report["ok"], true, "{report}");
        let raw_id = report["result"]["imported"][0].as_u64().expect("imported");
        let target = dir.join("IMG.colour.dng");
        let made = h.execute(
            "lt.cameraColourDng",
            &json!({"id": raw_id, "target": target.to_string_lossy()}),
        );
        assert_eq!(made["ok"], true, "{made}");
        let report = h.execute(
            "library.import",
            &json!({"paths": [target.to_string_lossy()], "mode": "add"}),
        );
        assert_eq!(report["ok"], true, "{report}");
        let dng_id = report["result"]["imported"][0].as_u64().expect("imported");
        (mean_rgb(&h, raw_id), mean_rgb(&h, dng_id))
    }

    /// The child of [`a_raw_and_its_colour_dng_develop_alike`]: one case (`LT_NDC_CASE`), in a process of its own, since
    /// it points the process-wide config folder (and so its camera profiles) somewhere of its own. Prints its means.
    #[test]
    #[ignore = "run by a_raw_and_its_colour_dng_develop_alike in a process of its own"]
    fn colour_dng_child() {
        let Ok(case) = std::env::var("LT_NDC_CASE") else {
            return;
        };
        let gen1 = first_generation_profile();
        let (sample, profiles) = match case.as_str() {
            "gen1" => (sample().expect("CR2"), vec![gen1]),
            "gen2" => (
                sample().expect("CR2"),
                vec![gen1, second_generation_profile().expect("gen2")],
            ),
            "raf" => (
                raf_sample().expect("RAF"),
                vec![gen1.with_file_name("X-T2.json")],
            ),
            other => panic!("unknown case {other}"),
        };
        let (raw, dng) = raw_and_colour_dng(&sample, &case, &profiles);
        println!(
            "NDC {} {} {} {} {} {}",
            raw[0], raw[1], raw[2], dng[0], dng[1], dng[2]
        );
    }

    /// Neural Denoise's DNG takes its colour from `lt.cameraColourDng`, so the Amount slider (a mix of the two) must not
    /// move the colour: from process V1005 (NDCOL) the DNG develops as its raw does, mean R, G and B within 3
    /// (SuperDenoiseTests' tolerance): the CR2 with the 5D Mark III's first-generation profile alone (what a fresh
    /// LightTable installs) and with its second-generation one beside it (CP2), and the RAF. Each case
    /// runs in a child process ([`colour_dng_child`]).
    #[test]
    fn a_raw_and_its_colour_dng_develop_alike() {
        let mut cases = Vec::new();
        if sample().is_some() {
            cases.push("gen1");
            if second_generation_profile().is_some() {
                cases.push("gen2");
            } else {
                eprintln!("no second-generation profile: that case skipped");
            }
        }
        if raf_sample().is_some() {
            cases.push("raf");
        }
        let mut failures = Vec::new();
        for case in cases {
            let out = std::process::Command::new(std::env::current_exe().expect("exe"))
                .args([
                    "--ignored",
                    "--exact",
                    "camera_colour::tests::colour_dng_child",
                    "--nocapture",
                    "--test-threads",
                    "1",
                ])
                .env("LT_NDC_CASE", case)
                .env(crate::tests::PARENT_RUN_ROOT, scratch())
                .output()
                .expect("child");
            let text = String::from_utf8_lossy(&out.stdout);
            let means: Vec<f64> = text
                .lines()
                .find_map(|l| l.split_once("NDC ").map(|(_, v)| v))
                .unwrap_or_else(|| {
                    panic!("{case}: {text}\n{}", String::from_utf8_lossy(&out.stderr))
                })
                .split(' ')
                .map(|v| v.parse().expect("number"))
                .collect();
            let (raw, dng) = (&means[..3], &means[3..]);
            eprintln!("NEURAL-DNG-COLOUR {case}: raw {raw:?} DNG {dng:?}");
            if (0..3).any(|k| (raw[k] - dng[k]).abs() > 3.0) {
                failures.push(format!("{case}: raw {raw:?} DNG {dng:?}"));
            }
        }
        assert!(
            failures.is_empty(),
            "the colour DNG develops away from its raw: {failures:?}"
        );
    }

    #[test]
    fn a_target_must_be_an_absolute_dng_in_a_folder_that_exists() {
        let h = new_session(&json!({"lensDatabase": false}));
        let missing = scratch().join("no-such-folder/x.dng");
        let jpeg = scratch().join("x.jpg");
        for target in ["x.dng", &missing.to_string_lossy(), &jpeg.to_string_lossy()] {
            let r = h.execute("lt.cameraColourDng", &json!({"id": 1, "target": target}));
            assert_eq!(r["kind"], "refused", "{target}: {r}");
        }
        let r = h.execute("lt.cameraColourDng", &json!({"target": "/tmp/x.dng"}));
        assert_eq!(r["kind"], "BadParams", "{r}");
    }
}
