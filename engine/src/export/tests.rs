//! `app.export` (E1, S-T): the formats and options let through, one test per refusal, and the write guard. Demo photos
//! and a few small files in the run's own folder (`crate::tests::scratch`, removed when the test process exits; a
//! failed publish's leftover temp goes with it).

use super::*;
use crate::tests::{photo, scratch, session};
use crate::{ALLOWED, LtSession, REFUSED};
use serde_json::{Value, json};

pub(super) fn folder(name: &str) -> PathBuf {
    let dir = scratch().join("export").join(name);
    std::fs::create_dir_all(&dir).expect("folder");
    std::fs::canonicalize(&dir).expect("canonical")
}

fn names(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(dir)
        .expect("listing")
        .map(|e| e.expect("entry").file_name().to_string_lossy().into_owned())
        .collect();
    v.sort();
    v
}

pub(super) fn export(h: &LtSession, p: Value) -> Value {
    h.execute("app.export", &p)
}

fn base(id: u64, target: &Path) -> Value {
    json!({"id": id, "target": target.to_string_lossy(), "format": "jpeg", "quality": 90, "longEdge": 64})
}

fn refused(r: &Value) -> bool {
    r["ok"] == false && r["kind"] == "refused"
}

#[test]
fn app_export_is_the_wrappers_own_and_allowed() {
    assert!(ALLOWED.contains(&"app.export"));
    assert!(REFUSED.contains(&"export.addToPhotos"));
    let h = session();
    let listed = h.execute("engine.commands", &json!({}));
    let listed = listed["result"].as_array().expect("list").clone();
    assert!(
        !listed.iter().any(|c| c["id"] == "app.export"),
        "the engine now has its own app.export: decide which one LightTable calls"
    );
}

#[test]
fn a_jpeg_is_written_as_a_new_file_with_no_temp_left() {
    let h = session();
    let id = photo(&h);
    let dir = folder("jpeg");
    let target = dir.join("one.jpg");
    let r = export(&h, base(id, &target));
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!(r["result"]["path"], json!(target.to_string_lossy()));
    let bytes = std::fs::read(&target).expect("written");
    assert_eq!(&bytes[..2], &[0xFF, 0xD8]);
    assert_eq!(
        r["result"]["width"]
            .as_u64()
            .max(r["result"]["height"].as_u64()),
        Some(64)
    );
    assert_eq!(names(&dir), vec!["one.jpg"], "no hidden temp left");
}

#[test]
fn a_held_export_writes_only_its_own_hidden_temp_and_names_it() {
    let h = session();
    let id = photo(&h);
    let dir = folder("held");
    let target = dir.join("held.jpg");
    let mut p = base(id, &target);
    p["hold"] = json!(true);
    let r = export(&h, p);
    assert_eq!(r["ok"], true, "{r}");
    assert!(
        r["result"].get("path").is_none(),
        "nothing is published: {r}"
    );
    let temp = PathBuf::from(r["result"]["temp"].as_str().expect("temp"));
    assert!(is_own_temp(&temp, &target, None), "{}", temp.display());
    assert_eq!(
        &std::fs::read(&temp).expect("temp written")[..2],
        &[0xFF, 0xD8]
    );
    assert!(
        std::fs::symlink_metadata(&target).is_err(),
        "the target is not made"
    );
    assert_eq!(names(&dir).len(), 1, "only the temp: {:?}", names(&dir));
}

/// EXPORT-HIDDEN: with a temp folder on the same volume no dot-named file ever appears in the target's folder (iCloud
/// Drive marks a finished file hidden when it caught its dot-named temp there), and the published file is not hidden.
#[test]
fn with_a_temp_folder_no_temp_is_ever_written_beside_the_target() {
    use std::os::macos::fs::MetadataExt;
    let h = session();
    let id = photo(&h);
    let dir = folder("temp-folder-target");
    let staging = folder("temp-folder-staging");
    let target = dir.join("held.png");
    let mut p = base(id, &target);
    p["format"] = json!("png");
    p.as_object_mut().expect("object").remove("quality");
    p["hold"] = json!(true);
    p["tempFolder"] = json!(staging.to_string_lossy());
    let r = export(&h, p.clone());
    assert_eq!(r["ok"], true, "{r}");
    let temp = PathBuf::from(r["result"]["temp"].as_str().expect("temp"));
    assert_eq!(temp.parent(), Some(staging.as_path()));
    assert!(is_own_temp(&temp, &target, Some(&staging)));
    assert!(!is_own_temp(&temp, &target, None), "only with its folder");
    assert!(
        names(&dir).is_empty(),
        "nothing beside the target: {:?}",
        names(&dir)
    );

    p.as_object_mut().expect("object").remove("hold");
    let r = export(&h, p);
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!(r["result"]["path"], json!(target.to_string_lossy()));
    assert_eq!(names(&dir), vec!["held.png"]);
    let flags = std::fs::metadata(&target).expect("written").st_flags();
    assert_eq!(flags & 0x8000, 0, "UF_HIDDEN is never set");
    assert_eq!(
        names(&staging),
        vec![temp.file_name().unwrap().to_string_lossy().into_owned()],
        "only the held one"
    );
}

#[test]
fn a_temp_folder_that_is_not_there_falls_back_beside_the_target_and_a_relative_one_is_refused() {
    let h = session();
    let id = photo(&h);
    let dir = folder("temp-folder-gone");
    let target = dir.join("x.jpg");
    let mut p = base(id, &target);
    p["tempFolder"] = json!("relative/folder");
    assert!(refused(&export(&h, p.clone())));
    p["tempFolder"] = json!(dir.join("not-there").to_string_lossy());
    let r = export(&h, p);
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!(names(&dir), vec!["x.jpg"]);
}

#[test]
fn hold_must_be_true_or_false() {
    let h = session();
    let id = photo(&h);
    let mut p = base(id, &folder("hold-bad").join("x.jpg"));
    p["hold"] = json!("yes");
    assert!(refused(&export(&h, p)));
}

#[test]
fn a_png_is_8_bit_by_default_and_16_bit_when_asked() {
    let h = session();
    let id = photo(&h);
    let dir = folder("png");
    for (name, depth, want) in [("eight.png", None, 8u8), ("sixteen.png", Some(16), 16)] {
        let mut p = base(id, &dir.join(name));
        p["format"] = json!("png");
        if let Some(d) = depth {
            p["bitDepth"] = json!(d);
        }
        let r = export(&h, p);
        assert_eq!(r["ok"], true, "{r}");
        let bytes = std::fs::read(dir.join(name)).expect("written");
        assert_eq!(&bytes[1..4], b"PNG");
        assert_eq!(bytes[24], want, "IHDR bit depth of {name}");
    }
}

#[test]
fn sixteen_bit_jpeg_is_refused() {
    let h = session();
    let id = photo(&h);
    let dir = folder("jpeg16");
    let mut p = base(id, &dir.join("x.jpg"));
    p["bitDepth"] = json!(16);
    assert!(refused(&export(&h, p)));
    assert!(names(&dir).is_empty());
}

#[test]
fn each_colour_space_is_converted_and_its_profile_embedded() {
    let h = session();
    let id = photo(&h);
    let dir = folder("spaces");
    let mut sizes = Vec::new();
    for (space, marker) in [
        ("srgb", "sRGB"),
        ("displayP3", "Display P3"),
        ("adobeRgb", "Adobe RGB"),
    ] {
        let target = dir.join(format!("{space}.jpg"));
        let mut p = base(id, &target);
        p["colorSpace"] = json!(space);
        let r = export(&h, p);
        assert_eq!(r["ok"], true, "{r}");
        let bytes = std::fs::read(&target).expect("written");
        assert!(
            bytes.windows(12).any(|w| w == b"ICC_PROFILE\0"),
            "{space}: an ICC profile is embedded"
        );
        let text = String::from_utf8_lossy(&bytes);
        let utf16: Vec<u8> = marker
            .encode_utf16()
            .flat_map(|u| u.to_be_bytes())
            .collect();
        assert!(
            text.contains(marker) || bytes.windows(utf16.len()).any(|w| w == utf16),
            "{space}: its profile names {marker}"
        );
        sizes.push(bytes);
    }
    // That the pixels are converted, not only tagged, is checked on the Swift side (a swatch read back through
    // ColorSync): `EmbeddedFinalExporterTests`.
    assert_ne!(sizes[0], sizes[1]);
    assert_ne!(sizes[1], sizes[2]);
}

#[test]
fn other_formats_are_refused_one_by_one() {
    let h = session();
    let id = photo(&h);
    let dir = folder("formats");
    for format in [
        "dng",
        "original",
        "webp",
        "avif",
        "psd",
        "renderedDng",
        "heic",
        "banana",
    ] {
        let mut p = base(id, &dir.join("x.jpg"));
        p["format"] = json!(format);
        let r = export(&h, p);
        assert!(refused(&r), "{format}: {r}");
    }
    assert!(names(&dir).is_empty());
}

/// SM1: a JPEG XL (a bare codestream or the ISO box form), 8-bit by default and 16-bit when asked, named `.jxl` only.
#[test]
fn a_jpeg_xl_is_written_in_8_and_16_bit_and_named_jxl() {
    let h = session();
    let id = photo(&h);
    let dir = folder("jxl");
    for (name, depth) in [("eight.jxl", None), ("sixteen.jxl", Some(16))] {
        let mut p = base(id, &dir.join(name));
        p["format"] = json!("jxl");
        if let Some(d) = depth {
            p["bitDepth"] = json!(d);
        }
        let r = export(&h, p);
        assert_eq!(r["ok"], true, "{name}: {r}");
        let bytes = std::fs::read(dir.join(name)).expect("written");
        let codestream = bytes.starts_with(&[0xFF, 0x0A]);
        let boxed = bytes.starts_with(&[0, 0, 0, 0x0C, b'J', b'X', b'L', b' ']);
        assert!(codestream || boxed, "{name} is a JPEG XL");
    }
    let mut p = base(id, &dir.join("x.jpg"));
    p["format"] = json!("jxl");
    assert!(
        export(&h, p)["kind"] == "guard",
        "a .jpg name is refused for a JPEG XL"
    );
    assert_eq!(names(&dir), vec!["eight.jxl", "sixteen.jxl"]);
}

#[test]
fn dng_is_refused() {
    let h = session();
    let id = photo(&h);
    let dir = folder("dng");
    let mut p = base(id, &dir.join("x.dng"));
    p["format"] = json!("dng");
    assert!(refused(&export(&h, p)));
    assert!(names(&dir).is_empty());
}

/// A TIFF read back: size, bits per sample, the Compression tag, its ICC profile and its samples (16-bit as is,
/// 8-bit widened).
struct Tiff {
    size: (u32, u32),
    bits: u16,
    compression: u16,
    icc: Vec<u8>,
    samples: Vec<u16>,
}

fn read_tiff(path: &Path) -> Tiff {
    use tiff::decoder::{Decoder, DecodingResult};
    use tiff::tags::Tag;
    let mut d = Decoder::new(std::fs::File::open(path).expect("open")).expect("a TIFF");
    let size = d.dimensions().expect("size");
    let bits = d.get_tag_u16_vec(Tag::BitsPerSample).expect("bits")[0];
    let compression = d
        .get_tag_unsigned::<u16>(Tag::Compression)
        .expect("compression");
    let icc = d.get_tag_u8_vec(Tag::IccProfile).expect("an ICC profile");
    let samples = match d.read_image().expect("pixels") {
        DecodingResult::U8(v) => v.into_iter().map(u16::from).collect(),
        DecodingResult::U16(v) => v,
        _ => panic!("not 8 or 16-bit"),
    };
    Tiff {
        size,
        bits,
        compression,
        icc,
        samples,
    }
}

/// A PNG's samples, 16-bit as is, 8-bit widened.
fn read_png(path: &Path) -> Vec<u16> {
    let file = std::io::BufReader::new(std::fs::File::open(path).expect("open"));
    let mut r = png::Decoder::new(file).read_info().expect("a PNG");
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

#[test]
fn a_tiff_is_written_in_8_and_16_bit_with_no_compression_or_lzw() {
    let h = session();
    let id = photo(&h);
    let dir = folder("tiff");
    for depth in [8u16, 16] {
        let png = dir.join(format!("same-{depth}.png"));
        let mut p = base(id, &png);
        p["format"] = json!("png");
        p["bitDepth"] = json!(depth);
        assert_eq!(export(&h, p)["ok"], true);
        let want = read_png(&png);
        for (compression, tag) in [("none", 1u16), ("lzw", 5)] {
            let target = dir.join(format!("x-{depth}-{compression}.tif"));
            let mut p = base(id, &target);
            p["format"] = json!("tiff");
            p["bitDepth"] = json!(depth);
            p["compression"] = json!(compression);
            let r = export(&h, p);
            assert_eq!(r["ok"], true, "{r}");
            let t = read_tiff(&target);
            assert_eq!(t.bits, depth, "{target:?}");
            assert_eq!(t.compression, tag, "{target:?}");
            assert_eq!(
                (u64::from(t.size.0), u64::from(t.size.1)),
                (
                    r["result"]["width"].as_u64().expect("w"),
                    r["result"]["height"].as_u64().expect("h")
                )
            );
            assert_eq!(t.size.0.max(t.size.1), 64);
            assert!(contains(&t.icc, "sRGB"), "an sRGB profile is embedded");
            // The same render as the PNG of the same photo, sample for sample.
            assert_eq!(t.samples.len(), want.len(), "{target:?}: RGB, no alpha");
            assert_eq!(t.samples, want, "{target:?}: the pixels match the PNG");
        }
    }
    assert!(
        names(&dir).iter().all(|n| !n.starts_with('.')),
        "no temp left"
    );
}

#[test]
fn a_tiff_is_lzw_by_default_and_tif_or_tiff_only() {
    let h = session();
    let id = photo(&h);
    let dir = folder("tiff-default");
    for name in ["a.tif", "b.tiff", "c.TIF"] {
        let mut p = base(id, &dir.join(name));
        p["format"] = json!("tiff");
        let r = export(&h, p);
        assert_eq!(r["ok"], true, "{name}: {r}");
        let t = read_tiff(&dir.join(name));
        assert_eq!((t.compression, t.bits), (5, 8), "{name}");
    }
    for name in ["x.jpg", "x.png", "x.tf", "x.tif.jpg"] {
        let mut p = base(id, &dir.join(name));
        p["format"] = json!("tiff");
        assert_eq!(export(&h, p)["kind"], "guard", "{name}");
    }
    // And a .tif name is not taken by another format.
    for format in ["jpeg", "png"] {
        let mut p = base(id, &dir.join("y.tif"));
        p["format"] = json!(format);
        assert_eq!(export(&h, p)["kind"], "guard", "{format}");
    }
    assert_eq!(names(&dir), vec!["a.tif", "b.tiff", "c.TIF"]);
}

#[test]
fn dither_is_for_an_eight_bit_png_only() {
    let h = session();
    let id = photo(&h);
    let dir = folder("png-dither");
    for (format, name, depth, value) in [
        ("jpeg", "x.jpg", 8, json!(true)),
        ("tiff", "x.tif", 8, json!(true)),
        ("jxl", "x.jxl", 8, json!(true)),
        ("png", "x.png", 16, json!(true)),
        ("png", "x.png", 8, json!("strong")),
        ("png", "x.png", 8, json!(1)),
    ] {
        let mut p = base(id, &dir.join(name));
        p["format"] = json!(format);
        p["bitDepth"] = json!(depth);
        p["dither"] = value.clone();
        assert!(refused(&export(&h, p)), "{format} {depth} {value}");
    }
    assert!(names(&dir).is_empty());
    for value in [true, false] {
        let mut p = base(id, &dir.join("x.png"));
        p["format"] = json!("png");
        p["dither"] = json!(value);
        assert_eq!(parse(&p).expect("options").dither, value);
    }
}

#[test]
fn compression_is_none_or_lzw_and_for_tiff_only() {
    let h = session();
    let id = photo(&h);
    let dir = folder("compression");
    for (format, name, value) in [
        ("jpeg", "x.jpg", json!("none")),
        ("jpeg", "x.jpg", json!("lzw")),
        ("png", "x.png", json!("none")),
        ("png", "x.png", json!("lzw")),
        ("tiff", "x.tif", json!("zip")),
        ("tiff", "x.tif", json!("deflate")),
        ("tiff", "x.tif", json!("jpeg")),
        ("tiff", "x.tif", json!("packbits")),
        ("tiff", "x.tif", json!(5)),
        ("tiff", "x.tif", json!(null)),
    ] {
        let mut p = base(id, &dir.join(name));
        p["format"] = json!(format);
        p["compression"] = value.clone();
        assert!(refused(&export(&h, p)), "{format} {value}");
    }
    let mut p = base(id, &dir.join("x.tif"));
    p["format"] = json!("tiff");
    p["tiffCompression"] = json!("lzw");
    assert!(
        refused(&export(&h, p)),
        "the engine's own key stays refused"
    );
    for depth in [json!(32), json!(10), json!(1)] {
        let mut p = base(id, &dir.join("x.tif"));
        p["format"] = json!("tiff");
        p["bitDepth"] = depth.clone();
        assert!(refused(&export(&h, p)), "bitDepth {depth}");
    }
    assert!(names(&dir).is_empty());
}

#[test]
fn a_tiff_converts_each_colour_space_and_embeds_its_profile() {
    let h = session();
    let id = photo(&h);
    let dir = folder("tiff-spaces");
    let mut seen = Vec::new();
    for (space, marker) in [
        ("srgb", "sRGB"),
        ("displayP3", "Display P3"),
        ("adobeRgb", "Adobe RGB"),
    ] {
        let target = dir.join(format!("{space}.tif"));
        let mut p = base(id, &target);
        p["format"] = json!("tiff");
        p["bitDepth"] = json!(16);
        p["colorSpace"] = json!(space);
        assert_eq!(export(&h, p)["ok"], true);
        let t = read_tiff(&target);
        assert!(
            contains(&t.icc, marker),
            "{space}: its profile names {marker}"
        );
        seen.push(t.samples);
    }
    assert_ne!(seen[0], seen[1], "converted, not only tagged");
    assert_ne!(seen[1], seen[2]);
}

#[test]
fn a_target_in_a_hidden_folder_is_refused() {
    let h = session();
    let id = photo(&h);
    let dir = folder("hidden-parent");
    let hidden = dir.join(".secret");
    let deeper = hidden.join("Exported");
    std::fs::create_dir_all(&deeper).expect("folders");
    // A visible link to the hidden folder is caught by where it leads.
    let link = dir.join("visible");
    std::os::unix::fs::symlink(&hidden, &link).expect("link");
    // And a hidden link to a visible folder by the path as asked (resolved, it is visible).
    let open = folder("hidden-parent-open");
    let alias = dir.join(".alias");
    std::os::unix::fs::symlink(&open, &alias).expect("hidden link");
    assert!(!hidden_folder(
        &std::fs::canonicalize(&alias).expect("resolves")
    ));
    for target in [
        hidden.join("x.jpg"),
        deeper.join("x.jpg"),
        link.join("x.jpg"),
        alias.join("x.jpg"),
    ] {
        let r = export(&h, base(id, &target));
        assert_eq!(r["kind"], "guard", "{}: {r}", target.display());
        assert!(
            r["error"]
                .as_str()
                .is_some_and(|e| e.contains("hidden folder")),
            "{r}"
        );
    }
    assert!(names(&hidden) == vec!["Exported"] && names(&deeper).is_empty());
    assert!(names(&open).is_empty());
}

#[test]
fn a_folder_that_cant_be_listed_is_refused_with_that_reason() {
    use std::os::unix::fs::PermissionsExt;
    let h = session();
    let id = photo(&h);
    // Write and enter, but not list: the Lightroom check can't see inside.
    let closed = folder("unlistable/closed");
    let parent = folder("unlistable/parent");
    let previews = parent.join("Previews");
    std::fs::create_dir_all(&previews).expect("previews");
    let shut = std::fs::Permissions::from_mode(0o300);
    std::fs::set_permissions(&closed, shut.clone()).expect("chmod");
    std::fs::set_permissions(&parent, shut).expect("chmod");
    let mut errors = Vec::new();
    for target in [closed.join("x.jpg"), previews.join("x.jpg")] {
        let r = export(&h, base(id, &target));
        errors.push(r["error"].as_str().unwrap_or_default().to_string());
        assert_eq!(r["kind"], "guard", "{}: {r}", target.display());
    }
    let open = std::fs::Permissions::from_mode(0o755);
    std::fs::set_permissions(&closed, open.clone()).expect("chmod back");
    std::fs::set_permissions(&parent, open).expect("chmod back");
    for e in &errors {
        assert!(
            e.contains("can't be listed (checked for a Lightroom library)"),
            "{e}"
        );
        assert!(!e.contains("holds a Lightroom library"), "{e}");
    }
    assert!(errors[1].contains("Previews folder"), "{}", errors[1]);
    assert!(names(&closed).is_empty() && names(&previews).is_empty());
}

#[test]
fn a_target_in_a_lightroom_folder_is_refused() {
    let h = session();
    let id = photo(&h);
    let root = folder("lightroom");
    let library = root.join("Library");
    std::fs::create_dir_all(&library).expect("library");
    std::fs::write(library.join("Lightroom Catalog.LRCAT"), b"not a real one").expect("lrcat");
    let previews = library.join("Lightroom Catalog Previews.lrdata");
    let inside_previews = previews.join("0").join("A");
    let smart = library.join("Smart Previews");
    let plain_previews = library.join("Previews");
    let data = root.join("Other.lrcat-data");
    let cloud = root.join("Lightroom Library.lrlibrary").join("originals");
    for f in [&inside_previews, &smart, &plain_previews, &data, &cloud] {
        std::fs::create_dir_all(f).expect("folder");
    }
    for target in [
        library.join("x.jpg"),
        previews.join("x.jpg"),
        inside_previews.join("x.jpg"),
        smart.join("x.jpg"),
        plain_previews.join("x.jpg"),
        data.join("x.jpg"),
        cloud.join("x.jpg"),
    ] {
        let r = export(&h, base(id, &target));
        assert_eq!(r["kind"], "guard", "{}: {r}", target.display());
        assert!(
            r["error"].as_str().is_some_and(|e| e.contains("Lightroom")),
            "{r}"
        );
    }
    // A folder named Previews with no library beside it, and a folder beside a library's folder, are fine.
    let lone = root.join("Away").join("Previews");
    std::fs::create_dir_all(&lone).expect("lone");
    let beside = root.join("Exported");
    std::fs::create_dir_all(&beside).expect("beside");
    for target in [lone.join("x.jpg"), beside.join("x.jpg")] {
        let r = export(&h, base(id, &target));
        assert_eq!(r["ok"], true, "{}: {r}", target.display());
    }
    assert_eq!(
        names(&library).len(),
        4,
        "nothing written in the library folder"
    );
    assert!(names(&smart).is_empty() && names(&inside_previews).is_empty());
}

#[test]
fn the_apple_photos_command_stays_refused() {
    let h = session();
    let r = h.execute("export.addToPhotos", &json!({}));
    assert_eq!(r["kind"], "refused", "{r}");
}

/// One test per refused option: each one is refused before anything is rendered or written.
fn refuses_option(key: &str, value: Value) {
    let h = session();
    let id = photo(&h);
    let dir = folder(&format!("option-{key}"));
    let mut p = base(id, &dir.join("x.jpg"));
    p[key] = value;
    let r = export(&h, p);
    assert!(refused(&r), "{key}: {r}");
    assert!(names(&dir).is_empty(), "{key}: nothing written");
}

#[test]
fn add_to_photos_is_refused() {
    refuses_option("addToPhotos", json!(true));
    refuses_option("addToPhotos", json!(false));
    refuses_option("photosAlbum", json!("x"));
}

#[test]
fn limit_kb_is_refused() {
    refuses_option("limitKb", json!(500));
}

#[test]
fn sharpen_is_refused() {
    refuses_option("sharpen", json!("screen"));
    refuses_option("sharpen", json!("none"));
    refuses_option("sharpenAmount", json!("high"));
}

#[test]
fn any_conflict_but_unique_is_refused() {
    refuses_option("conflict", json!("overwrite"));
    refuses_option("conflict", json!("skip"));
}

#[test]
fn sidecar_writing_options_are_refused() {
    // `original` writes an XMP sidecar beside the export; a target named .xmp would be read as a photo's edits.
    let h = session();
    let id = photo(&h);
    let dir = folder("sidecar-writing");
    let mut p = base(id, &dir.join("x.jpg"));
    p["format"] = json!("original");
    assert!(refused(&export(&h, p)));
    for target in ["x.xmp", "x.jpg.xmp"] {
        let r = export(&h, base(id, &dir.join(target)));
        assert_eq!(r["kind"], "guard", "{target}: {r}");
    }
    assert!(names(&dir).is_empty());
}

#[test]
fn every_other_destination_or_policy_key_is_refused() {
    for key in [
        "path",
        "dir",
        "ids",
        "naming",
        "subfolder",
        "destinationMode",
        "startNumber",
        "metadata",
        "removeLocation",
        "watermark",
        "hdr",
        "hdrTransfer",
        "dngCompression",
        "tiffCompression",
        "jxlLossless",
        "ppi",
        "resize",
        "width",
        "percent",
        "preset",
        "background",
        "longEdgee",
    ] {
        refuses_option(key, json!("x"));
    }
}

#[test]
fn bad_values_are_refused() {
    refuses_option("quality", json!(0));
    refuses_option("quality", json!(101));
    refuses_option("quality", json!("90"));
    refuses_option("longEdge", json!(-1));
    refuses_option("longEdge", json!(12.5));
    refuses_option("colorSpace", json!("proPhoto"));
    refuses_option("colorSpace", json!("rec2020"));
    refuses_option("bitDepth", json!(10));
}

#[test]
fn the_long_edge_never_upscales_and_keeps_the_aspect() {
    let h = session();
    let id = photo(&h);
    let dir = folder("sizes");
    let mut full = base(id, &dir.join("full.jpg"));
    full.as_object_mut().expect("object").remove("longEdge");
    let full = export(&h, full);
    assert_eq!(full["ok"], true, "{full}");
    let (fw, fh) = (
        full["result"]["width"].as_u64().expect("w"),
        full["result"]["height"].as_u64().expect("h"),
    );
    let mut zero = base(id, &dir.join("zero.jpg"));
    zero["longEdge"] = json!(0);
    let zero = export(&h, zero);
    assert_eq!(
        (
            zero["result"]["width"].as_u64(),
            zero["result"]["height"].as_u64()
        ),
        (Some(fw), Some(fh)),
        "0 is full size"
    );
    let mut big = base(id, &dir.join("big.jpg"));
    big["longEdge"] = json!(fw.max(fh) * 3);
    let big = export(&h, big);
    assert_eq!(
        (
            big["result"]["width"].as_u64(),
            big["result"]["height"].as_u64()
        ),
        (Some(fw), Some(fh)),
        "never larger than the photo"
    );
    let small = export(&h, base(id, &dir.join("small.jpg")));
    let (sw, sh) = (
        small["result"]["width"].as_u64().expect("w"),
        small["result"]["height"].as_u64().expect("h"),
    );
    assert_eq!(sw.max(sh), 64);
    let ratio = |w: u64, h: u64| w as f64 / h as f64;
    assert!((ratio(sw, sh) - ratio(fw, fh)).abs() < 0.05, "aspect kept");
}

#[test]
fn a_taken_name_gets_a_number_and_the_existing_file_is_untouched() {
    let h = session();
    let id = photo(&h);
    let dir = folder("unique");
    std::fs::write(dir.join("a.jpg"), b"theirs").expect("existing");
    std::fs::write(dir.join("a-2.jpg"), b"theirs too").expect("existing");
    let r = export(&h, base(id, &dir.join("a.jpg")));
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!(
        r["result"]["path"],
        json!(dir.join("a-3.jpg").to_string_lossy())
    );
    assert_eq!(std::fs::read(dir.join("a.jpg")).expect("kept"), b"theirs");
    assert_eq!(
        std::fs::read(dir.join("a-2.jpg")).expect("kept"),
        b"theirs too"
    );
    assert_eq!(names(&dir), vec!["a-2.jpg", "a-3.jpg", "a.jpg"]);
}

#[test]
fn a_target_inside_a_protected_folder_is_refused() {
    let h = session();
    let id = photo(&h);
    let originals = folder("protected/Originals");
    let inner = originals.join("2026-11-22");
    std::fs::create_dir_all(&inner).expect("inner");
    for target in [originals.join("x.jpg"), inner.join("x.jpg")] {
        let mut p = base(id, &target);
        p["protect"] = json!([originals.to_string_lossy()]);
        let r = export(&h, p);
        assert_eq!(r["kind"], "guard", "{}: {r}", target.display());
    }
    // Case does not get round it (APFS is case-insensitive by default), nor does a trailing slash.
    let mut p = base(id, &inner.join("y.jpg"));
    p["protect"] = json!([format!("{}/", originals.to_string_lossy().to_uppercase())]);
    assert_eq!(export(&h, p)["kind"], "guard");
    assert!(names(&originals) == vec!["2026-11-22"] && names(&inner).is_empty());
    // A sibling whose name only starts the same is not inside it.
    let beside = folder("protected/Originals-exported");
    let mut p = base(id, &beside.join("x.jpg"));
    p["protect"] = json!([originals.to_string_lossy()]);
    assert_eq!(export(&h, p)["ok"], true);
}

#[test]
fn a_target_beside_or_over_a_catalogued_original_is_refused() {
    let h = session();
    let id = photo(&h);
    let shoot = folder("original-folder");
    let made = export(&h, base(id, &shoot.join("orig.jpg")));
    assert_eq!(made["ok"], true, "{made}");
    let original = shoot.join("orig.jpg");
    let report = h.execute(
        "library.import",
        &json!({"paths": [original.to_string_lossy()], "mode": "add"}),
    );
    assert_eq!(report["ok"], true, "{report}");
    let imported = report["result"]["imported"][0].as_u64().expect("imported");
    let before = std::fs::read(&original).expect("original");
    for target in [original.clone(), shoot.join("other.jpg")] {
        let r = export(&h, base(imported, &target));
        assert_eq!(r["kind"], "guard", "{}: {r}", target.display());
    }
    assert_eq!(std::fs::read(&original).expect("original"), before);
    assert_eq!(names(&shoot), vec!["orig.jpg"]);
}

#[test]
fn a_target_that_is_not_a_plain_new_file_name_is_refused() {
    let h = session();
    let id = photo(&h);
    let dir = folder("paths");
    let targets = [
        "relative.jpg".to_string(),
        format!("{}/missing/x.jpg", dir.to_string_lossy()),
        format!("{}/../paths/x.jpg", dir.to_string_lossy()),
        format!("{}/./x.jpg", dir.to_string_lossy()),
        format!("{}/.hidden.jpg", dir.to_string_lossy()),
        format!("{}/wrong.png", dir.to_string_lossy()),
        format!("{}/noextension", dir.to_string_lossy()),
        String::new(),
    ];
    for t in targets {
        let mut p = base(id, Path::new(&t));
        p["target"] = json!(t);
        let r = export(&h, p);
        assert!(r["ok"] == false, "{t}: {r}");
    }
    let mut p = base(id, &dir.join("x.jpg"));
    p.as_object_mut().expect("object").remove("target");
    assert!(refused(&export(&h, p)));
    assert!(names(&dir).is_empty(), "no folder made, nothing written");
}

#[test]
fn a_target_that_is_a_link_or_a_folder_is_never_written_through() {
    let h = session();
    let id = photo(&h);
    let dir = folder("links");
    let elsewhere = folder("links-elsewhere");
    std::fs::write(elsewhere.join("victim.jpg"), b"victim").expect("victim");
    std::os::unix::fs::symlink(elsewhere.join("victim.jpg"), dir.join("a.jpg")).expect("link");
    std::fs::create_dir_all(dir.join("b.jpg")).expect("folder named like a file");
    for name in ["a.jpg", "b.jpg"] {
        let r = export(&h, base(id, &dir.join(name)));
        assert_eq!(r["ok"], true, "{name}: {r}");
        assert_ne!(r["result"]["path"], json!(dir.join(name).to_string_lossy()));
    }
    assert_eq!(
        std::fs::read(elsewhere.join("victim.jpg")).expect("victim"),
        b"victim"
    );
}

#[test]
fn a_failed_publish_leaves_only_its_own_hidden_temp_and_says_where() {
    let dir = folder("failed-publish");
    std::fs::write(dir.join("keep.jpg"), b"keep").expect("other file");
    let target = dir.join("x.jpg");
    let failing =
        |_: &Path, _: &Path| -> std::io::Result<()> { Err(std::io::Error::other("disk gone")) };
    let e = publish(b"bytes", &target, None, &failing).expect_err("fails");
    let leftover = e.leftover.clone().expect("its temp is named");
    assert_eq!(leftover.parent(), Some(dir.as_path()));
    let name = leftover
        .file_name()
        .expect("name")
        .to_string_lossy()
        .into_owned();
    assert!(name.starts_with(".x.jpg.lt-export-"), "{name}");
    assert!(is_own_temp(&leftover, &target, None));
    assert!(!target.exists());
    assert_eq!(std::fs::read(dir.join("keep.jpg")).expect("kept"), b"keep");
    assert_eq!(names(&dir), vec![name, "keep.jpg".into()]);
}

#[test]
fn publish_never_replaces_a_file_that_appears_meanwhile() {
    let dir = folder("race");
    let target = dir.join("x.jpg");
    let appear = |tmp: &Path, to: &Path| -> std::io::Result<()> {
        if to == target && !target.exists() {
            std::fs::write(&target, b"theirs")?;
        }
        rename_exclusive(tmp, to)
    };
    let written = publish(b"mine", &target, None, &appear).expect("published");
    assert_eq!(written, dir.join("x-2.jpg"));
    assert_eq!(std::fs::read(&target).expect("theirs"), b"theirs");
    assert_eq!(std::fs::read(&written).expect("mine"), b"mine");
    assert_eq!(names(&dir), vec!["x-2.jpg", "x.jpg"]);
}

#[test]
fn a_photo_past_the_frame_limit_is_refused_by_size() {
    assert!(
        too_large(8192, 8192).is_none(),
        "exactly the limit is allowed"
    );
    assert!(too_large(8192, 8193).is_some());
    assert!(too_large(usize::MAX, 2).is_some(), "no overflow");
    assert!(
        too_large(5760, 3840).is_none(),
        "the 5D Mark III's full frame is fine"
    );
    assert!(too_large(9504, 6336).is_none(), "61 Mpx is fine");
    assert_eq!(crate::MAX_REGION_FRAME_PIXELS, 64 << 20);
}

#[test]
fn the_photo_is_released_after_its_export() {
    let h = session();
    let id = photo(&h);
    let r = h.render(id, 64, 64, 0, 1);
    assert!(r.is_ok());
    assert!(h.stages.lock().expect("stages").contains_key(&id));
    let dir = folder("release");
    assert_eq!(export(&h, base(id, &dir.join("x.jpg")))["ok"], true);
    assert!(!h.stages.lock().expect("stages").contains_key(&id));
    assert!(!h.region_stages.lock().expect("stages").contains_key(&id));
}

// MEM1: a relinked photo still lets go of its fit and zoomed stage caches, now that the fit ones are bounded.
#[test]
fn a_relinked_photo_lets_go_of_its_stages() {
    let h = session();
    let demo = photo(&h);
    let dir = folder("relink");
    for name in ["a.jpg", "b.jpg"] {
        assert_eq!(export(&h, base(demo, &dir.join(name)))["ok"], true);
    }
    let report = h.execute(
        "library.import",
        &json!({"paths": [dir.join("a.jpg").to_string_lossy()], "mode": "add"}),
    );
    assert_eq!(report["ok"], true, "{report}");
    let id = report["result"]["imported"][0].as_u64().expect("imported");
    h.render(id, 64, 64, 0, 1).expect("fit");
    h.render_region(id, (512, 384), (10, 10, 100, 50), 0, 2)
        .expect("zoomed");
    assert!(h.stages.lock().expect("stages").contains_key(&id));
    assert!(h.region_stages.lock().expect("stages").contains_key(&id));
    let r = h.execute(
        "photo.relink",
        &json!({"id": id, "path": dir.join("b.jpg").to_string_lossy()}),
    );
    assert_eq!(r["ok"], true, "{r}");
    assert!(!h.stages.lock().expect("stages").contains_key(&id));
    assert!(!h.region_stages.lock().expect("stages").contains_key(&id));
}

#[test]
fn auto_write_is_still_off_after_an_export() {
    let h = session();
    let id = photo(&h);
    let dir = folder("auto-write");
    assert_eq!(export(&h, base(id, &dir.join("x.jpg")))["ok"], true);
    assert!(!h.lock().xmp.auto_write);
    assert_eq!(names(&dir), vec!["x.jpg"], "no sidecar written beside it");
}

#[test]
fn a_protected_folder_reached_by_another_path_is_still_refused() {
    let h = session();
    let id = photo(&h);
    let originals = folder("aliased/Originals");
    let inner = originals.join("2026-11-22");
    std::fs::create_dir_all(&inner).expect("inner");
    // The Data volume's own path is a second name for every folder under /private, /Users and the rest (a firmlink).
    let alias =
        Path::new("/System/Volumes/Data").join(originals.strip_prefix("/").expect("absolute"));
    if identity(&alias) != identity(&originals) {
        eprintln!("skipped: {} is not an alias here", alias.display());
        return;
    }
    assert!(!inside(&inner, &alias), "the text alone does not catch it");
    for (target, protect) in [
        (inner.join("x.jpg"), alias.clone()),
        (alias.join("2026-11-22").join("x.jpg"), originals.clone()),
    ] {
        let mut p = base(id, &target);
        p["protect"] = json!([protect.to_string_lossy()]);
        let r = export(&h, p);
        assert_eq!(r["kind"], "guard", "{}: {r}", target.display());
    }
    assert!(names(&inner).is_empty());
}

#[test]
fn remove_location_is_on_and_cannot_be_turned_off() {
    let h = session();
    let id = photo(&h);
    let dir = folder("remove-location");
    let mut on = base(id, &dir.join("on.jpg"));
    on["removeLocation"] = json!(true);
    assert_eq!(export(&h, on)["ok"], true);
    refuses_option("removeLocation", json!(false));
    refuses_option("removeLocation", json!("no"));
}

fn contains(bytes: &[u8], text: &str) -> bool {
    let utf16: Vec<u8> = text.encode_utf16().flat_map(|u| u.to_be_bytes()).collect();
    bytes.windows(text.len()).any(|w| w == text.as_bytes())
        || bytes.windows(utf16.len()).any(|w| w == utf16)
}

#[test]
fn an_export_has_no_location_and_keeps_keywords_title_caption_and_rating() {
    let h = session();
    let id = photo(&h);
    {
        let mut s = h.lock();
        let meta = json!({"ids": [id], "gps": [48.85, 2.35], "location": "LtSublocationMark", "city": "LtCityMark",
            "state": "LtStateMark", "country": "LtCountryMark", "title": "LtTitleMark", "caption": "LtCaptionMark",
            "keywords": ["LtKeywordMark"]});
        s.execute("photo.setMeta", &meta).expect("setMeta");
        s.execute("photo.rate", &json!({"ids": [id], "rating": 4}))
            .expect("rate");
    }
    let places = [
        "LtSublocationMark",
        "LtCityMark",
        "LtStateMark",
        "LtCountryMark",
        "GPSLatitude",
    ];
    let kept = ["LtTitleMark", "LtCaptionMark", "LtKeywordMark"];
    let dir = folder("location");
    for format in ["jpeg", "png", "tiff"] {
        // The engine's own export with the location kept: the markers are there to be found.
        let opts = parse(&json!({"id": id, "target": "/x.jpg", "format": format}))
            .unwrap_or_else(|e| panic!("{e}"))
            .options;
        let keep = ExportOptions {
            remove_location: false,
            ..opts
        };
        let control = lightcraft_engine::export::export_photo(&mut h.lock(), PhotoId(id), &keep, 1)
            .expect("control")
            .bytes;
        for m in places.iter().chain(&kept) {
            assert!(contains(&control, m), "{format} control lacks {m}");
        }
        let ext = match format {
            "png" => "png",
            "tiff" => "tif",
            _ => "jpg",
        };
        let target = dir.join(format!("x.{ext}"));
        let mut p = base(id, &target);
        p["format"] = json!(format);
        assert_eq!(export(&h, p)["ok"], true);
        let bytes = std::fs::read(&target).expect("written");
        for m in places {
            assert!(!contains(&bytes, m), "{format} carries {m}");
        }
        for m in kept {
            assert!(contains(&bytes, m), "{format} lost {m}");
        }
        assert!(
            contains(&bytes, "Rating=\"4\"") || contains(&bytes, "<xmp:Rating>4<"),
            "{format} lost the rating"
        );
    }
}

/// DN1: a raw with Denoise on exports from its denoised picture, made in LightTable's work folder and kept there for
/// the photo's next export (its low-res copy), and comes out unlike the same raw at Denoise 0. The loupe's session never
/// sees a library on disk. Needs the approved raw sample (`LT_RAW_SAMPLE`); skipped without it.
#[test]
fn a_raw_with_denoise_on_exports_from_its_denoised_picture() {
    let Some(sample) = crate::tests::sample("LT_RAW_SAMPLE", "lt-raw-sample/5DM39758.CR2") else {
        return;
    };
    let dir = folder("denoise");
    let raw = dir.join("IMG.CR2");
    std::fs::copy(&sample, &raw).expect("raw copy");
    let (models, work, out) = (
        folder("denoise-models"),
        folder("denoise-work"),
        folder("denoise-out"),
    );
    let h = crate::new_session(&json!({"lensDatabase": false,
        "denoiseModelsDir": models.to_string_lossy(), "denoiseWorkDir": work.to_string_lossy()}));
    let report = h.execute(
        "library.import",
        &json!({"paths": [raw.to_string_lossy()], "mode": "add"}),
    );
    assert_eq!(report["ok"], true, "{report}");
    let id = report["result"]["imported"][0].as_u64().expect("imported");
    let picked = h.execute("library.select", &json!({"ids": [id], "active": id}));
    assert_eq!(picked["ok"], true, "{picked}");
    let png = |name: &str, denoise: f64| {
        let merged = h.execute(
            "develop.merge",
            &json!({"settings": {"enhance": {"denoise": denoise}}}),
        );
        assert_eq!(merged["ok"], true, "{merged}");
        let target = out.join(name);
        let r = export(
            &h,
            json!({"id": id, "target": target.to_string_lossy(), "format": "png", "longEdge": 256}),
        );
        assert_eq!(r["ok"], true, "{name}: {r}");
        read_png(&target)
    };
    let plain = png("plain.png", 0.0);
    let products = work.join(lightcraft_engine::denoise::DIR);
    assert!(!products.exists(), "nothing made at Denoise 0");
    let denoised = png("denoised.png", 100.0);
    assert_eq!(plain.len(), denoised.len());
    assert_ne!(
        plain, denoised,
        "the export is made from the denoised picture"
    );
    let made = names(&products);
    assert_eq!(made.len(), 1, "one picture: {made:?}");
    let stamp = |f: &str| {
        std::fs::metadata(products.join(f))
            .and_then(|m| m.modified())
            .expect("made")
    };
    let first = stamp(&made[0]);
    assert_eq!(
        png("again.png", 100.0),
        denoised,
        "the next export reuses it"
    );
    assert_eq!(stamp(&made[0]), first, "not made again");
    let s = h.lock();
    let library = s.library.as_ref().expect("the in-memory library");
    assert!(
        !library.on_disk,
        "the folder is lent only while an export is set up"
    );
    assert_eq!(
        s.media.denoise.len(),
        0,
        "the loupe never takes the picture"
    );
}

/// DN2: the loupe previews Classic Denoise. A render of a raw with Denoise on makes its denoised picture in the work
/// folder (once) and differs from the same raw at Denoise 0; Denoise 0 makes nothing. Needs the approved raw sample
/// (`LT_RAW_SAMPLE`); skipped without it.
#[test]
fn the_loupe_shows_a_raw_with_denoise_on_from_its_denoised_picture() {
    let Some(sample) = crate::tests::sample("LT_RAW_SAMPLE", "lt-raw-sample/5DM39758.CR2") else {
        return;
    };
    let dir = folder("loupe-denoise");
    let raw = dir.join("IMG.CR2");
    std::fs::copy(&sample, &raw).expect("raw copy");
    let (models, work) = (folder("loupe-denoise-models"), folder("loupe-denoise-work"));
    let h = crate::new_session(&json!({"lensDatabase": false,
        "denoiseModelsDir": models.to_string_lossy(), "denoiseWorkDir": work.to_string_lossy()}));
    let report = h.execute(
        "library.import",
        &json!({"paths": [raw.to_string_lossy()], "mode": "add"}),
    );
    assert_eq!(report["ok"], true, "{report}");
    let id = report["result"]["imported"][0].as_u64().expect("imported");
    let picked = h.execute("library.select", &json!({"ids": [id], "active": id}));
    assert_eq!(picked["ok"], true, "{picked}");
    let render = |denoise: f64, request: u64| {
        let merged = h.execute(
            "develop.merge",
            &json!({"settings": {"enhance": {"denoise": denoise}}}),
        );
        assert_eq!(merged["ok"], true, "{merged}");
        h.render(id, 256, 256, 0, request).expect("renders").pixels
    };
    let products = work.join(lightcraft_engine::denoise::DIR);
    let plain = render(0.0, 1);
    assert!(!products.exists(), "nothing made at Denoise 0");
    let denoised = render(100.0, 2);
    assert_eq!(plain.len(), denoised.len());
    assert_ne!(plain, denoised, "the loupe shows the denoised picture");
    let made = names(&products);
    assert_eq!(made.len(), 1, "one picture: {made:?}");
    let first = std::fs::metadata(products.join(&made[0]))
        .and_then(|m| m.modified())
        .expect("made");
    let half = render(50.0, 3);
    assert_ne!(half, denoised, "the Amount mixes it in");
    assert_ne!(half, plain);
    let again = std::fs::metadata(products.join(&made[0]))
        .and_then(|m| m.modified())
        .expect("kept");
    assert_eq!(again, first, "not made again");
    assert_eq!(render(0.0, 4), plain, "back to 0 is the plain picture");
    let s = h.lock();
    assert!(
        !s.library.as_ref().expect("in-memory library").on_disk,
        "the folder is lent only while a job is set up"
    );
}

/// RIM1: a 1200 x 800 PNG of 40 px white squares on a dark grey, so a 4x reduction keeps a clipped core in each.
fn bright_squares_photo(h: &LtSession) -> u64 {
    let (w, ht) = (1200usize, 800usize);
    let dir = scratch().join("rim1-originals");
    std::fs::create_dir_all(&dir).expect("folder");
    let path = dir.join("squares.png");
    if !path.exists() {
        let file = std::io::BufWriter::new(std::fs::File::create(&path).expect("png"));
        let mut enc = png::Encoder::new(file, w as u32, ht as u32);
        enc.set_color(png::ColorType::Rgb);
        enc.set_depth(png::BitDepth::Eight);
        let pixels: Vec<u8> = (0..ht)
            .flat_map(|y| (0..w).map(move |x| (x, y)))
            .flat_map(|(x, y)| {
                [if x % 120 < 40 && y % 120 < 40 {
                    255
                } else {
                    46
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

/// The investigation's dark-rim count (darkring12.py): pixels within 3 px of a clipped one (every channel 236 or
/// more), not clipped themselves, below L* 12 while the 7 x 7 median L* round them is above 15.
fn dark_rim_pixels(rgb: &[[u8; 3]], w: usize) -> usize {
    let h = rgb.len() / w;
    let lstar = |p: &[u8; 3]| {
        let lin = |v: u8| {
            let c = f64::from(v) / 255.0;
            if c <= 0.04045 {
                c / 12.92
            } else {
                ((c + 0.055) / 1.055).powf(2.4)
            }
        };
        let y = 0.2126 * lin(p[0]) + 0.7152 * lin(p[1]) + 0.0722 * lin(p[2]);
        if y > 0.008856 {
            116.0 * y.cbrt() - 16.0
        } else {
            903.3 * y
        }
    };
    let l: Vec<f64> = rgb.iter().map(lstar).collect();
    let clipped: Vec<bool> = rgb.iter().map(|p| p.iter().all(|&c| c >= 236)).collect();
    let around = |x: usize, y: usize| {
        (y.saturating_sub(3)..(y + 4).min(h))
            .flat_map(move |yy| (x.saturating_sub(3)..(x + 4).min(w)).map(move |xx| yy * w + xx))
    };
    (0..h)
        .flat_map(|y| (0..w).map(move |x| (x, y)))
        .filter(|&(x, y)| {
            let i = y * w + x;
            if clipped[i] || l[i] >= 12.0 || !around(x, y).any(|j| clipped[j]) {
                return false;
            }
            let mut near: Vec<f64> = around(x, y).map(|j| l[j]).collect();
            near.sort_by(f64::total_cmp);
            near[near.len() / 2] > 15.0
        })
        .count()
}

// RIM1: reduced pictures of clipped highlights keep no dark rim round them, on screen and in a
// JPEG export. The engine resizes linear values before its tone map; its sharp Lanczos rang below black there.
#[test]
fn reduced_pictures_keep_no_dark_rim_round_clipped_highlights() {
    let h = session();
    let id = bright_squares_photo(&h);
    let screen = h.render(id, 300, 300, 0, 1).expect("render");
    let rgb: Vec<[u8; 3]> = screen
        .pixels
        .as_chunks::<4>()
        .0
        .iter()
        .map(|p| [p[0], p[1], p[2]])
        .collect();
    assert!(
        rgb.iter().any(|p| p.iter().all(|&c| c >= 236)),
        "a clipped core"
    );
    assert_eq!(dark_rim_pixels(&rgb, screen.width), 0, "screen");

    let target = folder("rim1").join("squares.jpg");
    let mut p = base(id, &target);
    p["quality"] = json!(100);
    p["longEdge"] = json!(300);
    let r = export(&h, p);
    assert_eq!(r["ok"], true, "{r}");
    let bytes = std::fs::read(&target).expect("written");
    let mut d = zune_jpeg::JpegDecoder::new(std::io::Cursor::new(bytes));
    let samples = d.decode().expect("a JPEG");
    let (w, _) = d.dimensions().expect("size");
    let rgb: Vec<[u8; 3]> = samples.as_chunks::<3>().0.to_vec();
    assert_eq!(dark_rim_pixels(&rgb, w), 0, "export");
}
