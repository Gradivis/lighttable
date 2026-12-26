//! G1b: Film Grain in `app.export` (film_grain.rs): whole and strips agree to the sample, a held export has none, the
//! `pixels` re-encode adds it, and `lt_grain_apply` on an export without grain makes the export with it.

use super::strips::plan;
use super::strips_tests::{decode_png, diff, export_png, source};
use super::tests::folder;
use super::{Render, parse, strip_halo};
use crate::film_grain_tests::{on, set};
use crate::tests::session;
use crate::{GRAIN_OK, LtSession, lt_grain_apply};
use lightcraft_engine::catalog::PhotoId;
use serde_json::{Value, json};

fn made(h: &LtSession, p: &Value) -> Vec<u8> {
    let r = parse(p).expect("options");
    h.make(&r).unwrap_or_else(|e| panic!("{e}")).0.bytes
}

#[test]
fn whole_and_strips_get_the_same_grain() {
    let h = session();
    let photo = source(&h, (1472, 992));
    let (_, grown) = strip_halo(&h.lock(), PhotoId(photo), 1472).expect("photo");
    for depth in [16u8, 8] {
        crate::film_grain_tests::set(&h, photo, Value::Null);
        let (plain, ..) = export_png(&h, photo, depth, Render::Whole, &format!("g-plain-{depth}"));
        set(&h, photo, on(50.0));
        let (whole, w, ht) =
            export_png(&h, photo, depth, Render::Whole, &format!("g-whole-{depth}"));
        assert_ne!(plain, whole, "{depth}-bit: grain added");
        for (rows, halo) in [(256, 64), (300, 96)] {
            let how = Render::Strips { rows, halo };
            let (tiled, tw, th) =
                export_png(&h, photo, depth, how, &format!("g-strips-{depth}-{rows}"));
            assert_eq!((tw, th), (w, ht));
            assert!(plan(ht as usize, rows, halo, grown).len() > 1);
            let (max, n, at) = diff(&whole, &tiled, w as usize);
            assert_eq!(
                max, 0,
                "{depth}-bit, {rows}-row strips: {n} samples differ, rows {at:?}"
            );
        }
    }
}

/// A held export renders without grain (Swift composites, then adds it); the `pixels` re-encode of that held 16-bit
/// TIFF adds it, and is then the rendered JPEG with grain byte for byte.
#[test]
fn a_held_export_has_none_and_pixels_add_it() {
    let h = session();
    let id = crate::tests::photo(&h);
    let dir = folder("g1b-held");
    let png = |hold: bool| {
        json!({"id": id, "target": dir.join("a.png").to_string_lossy(), "format": "png", "bitDepth": 16,
               "longEdge": 500, "hold": hold})
    };
    let plain = decode_png(&made(&h, &png(false)));
    set(&h, id, on(25.0));
    let held = decode_png(&made(&h, &png(true)));
    assert_eq!(held, plain, "held: no grain");
    assert_ne!(decode_png(&made(&h, &png(false))), plain);

    let tif = dir.join("held.tif");
    let r = h.execute(
        "app.export",
        &json!({"id": id, "target": tif.to_string_lossy(), "format": "tiff", "bitDepth": 16, "compression": "none",
                "longEdge": 500, "hold": true}),
    );
    assert_eq!(r["ok"], true, "{r}");
    let temp = r["result"]["temp"].as_str().expect("held temp").to_string();
    let jpeg = json!({"id": id, "target": dir.join("out.jpg").to_string_lossy(), "format": "jpeg", "quality": 95,
                      "longEdge": 500});
    let mut from = jpeg.clone();
    from["pixels"] = json!(temp);
    from["hold"] = json!(true);
    let rendered = made(&h, &jpeg);
    assert_eq!(
        made(&h, &from),
        rendered,
        "pixels + grain = the rendered JPEG with grain"
    );
    set(&h, id, Value::Null);
    assert_ne!(made(&h, &from), rendered, "and without grain set, none");
}

/// `lt_grain_apply` on a 16-bit export without grain is the export with grain, to the sample.
#[test]
fn lt_grain_apply_on_sixteen_bits_is_the_exports_grain() {
    let h = session();
    let id = crate::tests::photo(&h);
    let dir = folder("g1b-abi");
    let p = json!({"id": id, "target": dir.join("b.png").to_string_lossy(), "format": "png", "bitDepth": 16,
                   "longEdge": 640});
    let r = parse(&p).expect("options");
    let (plain, w, ht) = {
        let m = h.make(&r).expect("export").0;
        (decode_png(&m.bytes), m.width, m.height)
    };
    set(&h, id, on(70.0));
    let grained = decode_png(&made(&h, &p));
    let mut px = plain;
    let hp = &h as *const LtSession as *mut LtSession;
    // SAFETY (test): a live handle and `ht` packed rows of `w` RGB16 pixels.
    let code = unsafe {
        lt_grain_apply(
            hp,
            id,
            px.as_mut_ptr().cast(),
            w as u32,
            ht as u32,
            (w * 6) as u32,
            16,
            3,
            0,
            0,
            w as u32,
            ht as u32,
        )
    };
    assert_eq!(code, GRAIN_OK);
    assert_eq!(px, grained);
}
