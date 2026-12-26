//! Masks step 2, slice 2A: linear and radial masks by command, each named by its `id`; a mask
//! shown over the picture and never kept as it; and where points of a mask are in the picture.

use crate::export::strips_tests::source;
use crate::loupe_tests::clipped_red_dng;
use crate::tests::{photo, scratch, session};
use crate::*;
use lightcraft_engine::catalog::Op;
use lightcraft_engine::develop::{EmbeddedLens, EmbeddedWarp, LensSource};

pub(crate) const MASK_IDS: [&str; 5] = [
    "mask.add",
    "mask.update",
    "mask.invert",
    "mask.duplicate",
    "mask.move",
];

fn ok(h: &LtSession, id: &str, p: Value) -> Value {
    let r = h.execute(id, &p);
    assert_eq!(r["ok"], true, "{id} {p}: {r}");
    r["result"].clone()
}

fn settings(h: &LtSession) -> Value {
    ok(h, "develop.get", json!({}))
}

fn masks(h: &LtSession) -> Vec<Value> {
    settings(h)["masks"].as_array().cloned().unwrap_or_default()
}

fn ids(h: &LtSession) -> Vec<u64> {
    masks(h).iter().filter_map(|m| m["id"].as_u64()).collect()
}

fn undo(h: &LtSession) {
    ok(h, "edit.undo", json!({}));
}

fn radial(x: f64, y: f64, r: f64, feather: f64) -> Value {
    json!({"kind": "radial", "center": {"x": x, "y": y}, "rx": r, "ry": r, "angle": 0.0, "feather": feather,
        "invert": false})
}

/// A radial mask with a hard edge, and the id it got.
fn add_radial(h: &LtSession, x: f64, y: f64, r: f64) -> u64 {
    let p = json!({"kind": "radial", "center": [x, y], "rx": r, "ry": r, "feather": 0});
    ok(h, "mask.add", p)["activeMask"].as_u64().expect("an id")
}

// ---------------------------------------------------------------- commands

#[test]
fn linear_and_radial_masks_are_made_changed_and_ordered_one_undo_step_each() {
    let h = session();
    photo(&h);
    let start = settings(&h);
    let made = ok(
        &h,
        "mask.add",
        json!({"kind": "linear", "start": [0.5, 0.1], "end": [0.5, 0.4], "name": "Sky"}),
    );
    assert_eq!(made["activeMask"], 1);
    let sky = masks(&h)[0].clone();
    assert_eq!(sky["name"], "Sky");
    assert_eq!(sky["on_photo"], true);
    assert_eq!(
        sky["components"][0]["shape"],
        json!({"kind": "linear", "start": {"x": 0.5, "y": 0.1}, "end": {"x": 0.5, "y": 0.4}})
    );
    assert_eq!(add_radial(&h, 0.3, 0.6, 0.1), 2);
    assert_eq!(ids(&h), [1, 2]);

    let was = masks(&h);
    let shape = radial(0.4, 0.5, 0.2, 30.0);
    ok(&h, "mask.update", json!({"id": 2, "shape": shape}));
    assert_eq!(masks(&h)[1]["components"][0]["shape"], shape);
    assert_eq!(masks(&h)[0], was[0]);
    undo(&h);
    assert_eq!(masks(&h), was);

    ok(&h, "mask.invert", json!({"id": 1}));
    assert_eq!(masks(&h)[0]["invert"], true);
    undo(&h);
    assert_eq!(masks(&h), was);

    // The copy goes right after its original, under the next id.
    ok(&h, "mask.duplicate", json!({"id": 1}));
    assert_eq!(ids(&h), [1, 3, 2]);
    assert_eq!(masks(&h)[1]["name"], "Sky copy");
    ok(&h, "mask.move", json!({"id": 3, "to": 2}));
    assert_eq!(ids(&h), [1, 2, 3]);
    ok(&h, "mask.move", json!({"id": 3, "delta": -2}));
    assert_eq!(ids(&h), [3, 1, 2]);
    for _ in 0..5 {
        undo(&h);
    }
    assert_eq!(settings(&h), start, "five steps, five undos");
}

/// Every command on an existing mask, with params that would work if it had an `id`.
fn by_id() -> [(&'static str, Value); 8] {
    [
        ("mask.adjust", json!({"values": {"exposure": 1.0}})),
        ("mask.delete", json!({})),
        ("mask.rename", json!({"name": "Other"})),
        ("mask.visible", json!({"visible": false})),
        ("mask.update", json!({"shape": radial(0.1, 0.1, 0.1, 10.0)})),
        ("mask.invert", json!({})),
        ("mask.duplicate", json!({})),
        ("mask.move", json!({"to": 0})),
    ]
}

#[test]
fn a_command_that_names_no_mask_never_falls_back_to_the_active_one() {
    let h = session();
    photo(&h);
    add_radial(&h, 0.3, 0.3, 0.1);
    add_radial(&h, 0.6, 0.6, 0.1); // the active one, and not first, so `mask.move` would show
    assert_eq!(h.lock().active_mask, Some(2));
    let before = settings(&h);
    let cases = by_id();
    let mut listed: Vec<&str> = cases.iter().map(|c| c.0).collect();
    let mut guarded = MASK_BY_ID.to_vec();
    listed.sort_unstable();
    guarded.sort_unstable();
    assert_eq!(listed, guarded);
    for (id, params) in &cases {
        for bad in [
            None,
            Some(Value::Null),
            Some(json!(99)),
            Some(json!("2")),
            Some(json!(-1)),
            Some(json!(2.0)),
            Some(json!(u64::from(u32::MAX) + 3)),
        ] {
            let mut p = params.clone();
            if let Some(bad) = &bad {
                p["id"] = bad.clone();
            }
            let r = h.execute(id, &p);
            assert_eq!(r["ok"], false, "{id} {bad:?}: {r}");
            assert_eq!(r["kind"], "BadParams", "{id} {bad:?}: {r}");
            assert_eq!(settings(&h), before, "{id} {bad:?} changed something");
        }
        let mut p = params.clone();
        p["id"] = json!(2);
        ok(&h, id, p);
        assert_ne!(settings(&h), before, "{id} with its id does something");
        undo(&h);
        assert_eq!(settings(&h), before, "{id}");
    }
}

#[test]
fn only_linear_and_radial_shapes_come_in() {
    let h = session();
    photo(&h);
    for kind in [
        "brush",
        "sky",
        "subject",
        "background",
        "luminanceRange",
        "colorRange",
        "object",
        "prompt",
        "depthRange",
        "Radial",
    ] {
        let r = h.execute("mask.add", &json!({"kind": kind}));
        assert_eq!(r["kind"], "notAllowed", "{kind}: {r}");
        assert!(r["error"].as_str().expect("why").contains(kind), "{r}");
    }
    for p in [json!({}), json!({"kind": null}), json!({"kind": 1})] {
        assert_eq!(h.execute("mask.add", &p)["kind"], "BadParams", "{p}");
    }
    assert!(masks(&h).is_empty(), "nothing was made");

    add_radial(&h, 0.5, 0.5, 0.1);
    let before = settings(&h);
    for shape in [
        json!({"kind": "sky"}),
        json!({"kind": "subject"}),
        json!({"kind": "background"}),
        json!({"kind": "brush", "strokes": []}),
        json!({"kind": "luminanceRange", "lo": 0.0, "hi": 1.0, "lo_feather": 0.1, "hi_feather": 0.1}),
        json!({"kind": "colorRange", "samples": [], "refine": 50}),
        json!({"kind": "depthRange", "lo": 0.0, "hi": 1.0, "feather": 0.1}),
        json!({"kind": "object", "hint": []}),
        json!({"kind": "prompt", "text": "sky"}),
        json!({"kind": "people", "person": 0, "parts": []}),
        json!({"kind": "landscape", "class": "sky"}),
        // (serde also reads a tagged shape from a list)
        json!(["sky"]),
        json!({"kind": "linear"}),
        json!("linear"),
        Value::Null,
    ] {
        let r = h.execute("mask.update", &json!({"id": 1, "shape": shape}));
        assert_eq!(r["ok"], false, "{shape}: {r}");
        assert_eq!(settings(&h), before, "{shape}");
    }
}

/// A gradient never takes the place of Dodge or Burn strokes, or of Lens Blur's subject.
#[test]
fn an_update_never_replaces_a_shape_that_is_not_linear_or_radial() {
    let h = session();
    photo(&h);
    let brush = json!({"id": 1, "points": [[0.2, 0.2], [0.8, 0.8]], "size": 0.05});
    ok(&h, "mask.brushStroke", brush.clone());
    ok(&h, "mask.rename", json!({"id": 1, "name": "Dodge"}));
    let object = json!({"kind": "object", "hint": [], "seg": {"side": 2, "data": ""}});
    let mut list = masks(&h);
    list.push(json!({"id": 2, "name": "Lens Blur Subject", "components": [{"shape": object}]}));
    ok(&h, "develop.merge", json!({"settings": {"masks": list}}));
    let gradient = add_radial(&h, 0.5, 0.5, 0.1);
    ok(
        &h,
        "mask.brushStroke",
        json!({"id": gradient, "points": [[0.5, 0.5]], "size": 0.05}),
    );
    let before = settings(&h);
    let shape = radial(0.4, 0.5, 0.2, 30.0);
    for p in [
        json!({"id": 1, "shape": shape}),
        json!({"id": 1, "component": 0, "shape": shape}),
        json!({"id": 1, "component": null, "shape": shape}),
        json!({"id": 2, "shape": shape}),
        // The gradient's second component is a brush too.
        json!({"id": gradient, "component": 1, "shape": shape}),
    ] {
        let r = h.execute("mask.update", &p);
        assert_eq!(r["kind"], "notAllowed", "{p}: {r}");
        assert_eq!(settings(&h), before, "{p}");
    }
    for p in [
        json!({"id": 9, "shape": shape}),
        json!({"id": 1, "component": 5, "shape": shape}),
        json!({"id": gradient, "component": -1, "shape": shape}),
    ] {
        assert_eq!(h.execute("mask.update", &p)["kind"], "BadParams", "{p}");
        assert_eq!(settings(&h), before, "{p}");
    }
    ok(&h, "mask.update", json!({"id": gradient, "shape": shape}));
    assert_eq!(masks(&h)[2]["components"][0]["shape"], shape);
}

// ---------------------------------------------------------------- the mask shown

type At = (u32, u32, u32, u32);

const FULL: (u32, u32) = (1800, 1200);
const WINDOW: At = (500, 300, 600, 400);

fn fit(h: &LtSession, id: u64, mask: Option<u32>) -> Rendered {
    h.render_mask(id, mask, (600, 600), 0, 1).expect("fit")
}

fn zoomed(h: &LtSession, id: u64, mask: Option<u32>) -> Rendered {
    h.render_region_mask(id, mask, FULL, WINDOW, 0, 1)
        .expect("zoomed")
}

fn at(r: &Rendered, x: usize, y: usize) -> [u8; 3] {
    let i = (y * r.width + x) * 4;
    [r.pixels[i], r.pixels[i + 1], r.pixels[i + 2]]
}

/// `shown` is `plain` with the tint at half strength where `inside` says, and exactly `plain` elsewhere. (A band around
/// the edge, where `inside` says neither, is left alone.)
fn tinted(
    shown: &Rendered,
    plain: &Rendered,
    what: &str,
    inside: impl Fn(f64, f64) -> Option<bool>,
) {
    assert_eq!(
        (shown.width, shown.height),
        (plain.width, plain.height),
        "{what}"
    );
    let (mut marked, mut left) = (0, 0);
    for y in 0..plain.height {
        for x in 0..plain.width {
            let (a, b) = (at(shown, x, y), at(plain, x, y));
            match inside(x as f64 + 0.5, y as f64 + 0.5) {
                Some(true) => {
                    marked += 1;
                    for c in 0..3 {
                        let want = (f64::from(b[c]) + f64::from(MASK_TINT[c])) / 2.0;
                        assert!(
                            (f64::from(a[c]) - want).abs() <= 1.5,
                            "{what} ({x}, {y}): {b:?} became {a:?}"
                        );
                    }
                }
                Some(false) => {
                    left += 1;
                    assert_eq!(a, b, "{what} ({x}, {y}) is outside the mask");
                }
                None => {}
            }
        }
    }
    assert!(
        marked > 500 && left > 500,
        "{what}: {marked} in, {left} out"
    );
}

/// Inside the circle at `c` of radius `r` pixels, outside it, or on its edge.
fn circle(c: (f64, f64), r: f64) -> impl Fn(f64, f64) -> Option<bool> {
    move |x, y| {
        let d = (x - c.0).hypot(y - c.1);
        (d < r - 3.0 || d > r + 3.0).then_some(d < r)
    }
}

/// The demo photo with a radial mask of no adjustment at its middle.
fn with_a_mask() -> (LtSession, u64) {
    let h = session();
    let id = photo(&h);
    assert_eq!(add_radial(&h, 0.5, 0.5, 0.1), 1);
    (h, id)
}

#[test]
fn a_mask_is_shown_red_over_the_fit_picture_and_a_zoomed_window_hidden_or_not() {
    let (h, id) = with_a_mask();
    for visible in [true, false] {
        ok(&h, "mask.visible", json!({"id": 1, "visible": visible}));
        let what = format!("visible {visible}");
        tinted(
            &fit(&h, id, Some(1)),
            &fit(&h, id, None),
            &what,
            circle((300.0, 200.0), 60.0),
        );
        // 0.5, 0.5 of the frame is 900, 600 of it: 400, 300 of the window.
        let window = zoomed(&h, id, Some(1));
        assert_eq!((window.width, window.height), (600, 400));
        tinted(
            &window,
            &zoomed(&h, id, None),
            &what,
            circle((400.0, 300.0), 180.0),
        );
        // A window that is the whole frame goes the other way round, and shows it too.
        let whole = (0, 0, 600, 400);
        let all = h
            .render_region_mask(id, Some(1), (600, 400), whole, 0, 1)
            .expect("whole");
        assert_eq!(all.pixels, fit(&h, id, Some(1)).pixels, "{what}");
        let draft = h
            .render_mask(id, Some(1), (600, 600), RENDER_DRAFT, 1)
            .expect("draft");
        assert_ne!(
            at(&draft, 300, 200),
            at(&fit(&h, id, None), 300, 200),
            "{what}: a draft shows it"
        );
    }
}

#[test]
fn a_shown_mask_never_stays_in_the_normal_picture_or_an_export() {
    // The same pictures in the same order, with the mask shown in between or (`shown` none) never: every normal one, and
    // the export, must come out the same. `normal_first`: a normal picture is kept before the mask is first shown.
    let run = |visible: bool, normal_first: bool, shown: Option<u32>| {
        let (h, id) = with_a_mask();
        ok(
            &h,
            "mask.adjust",
            json!({"id": 1, "values": {"exposure": 1.0}}),
        );
        ok(&h, "mask.visible", json!({"id": 1, "visible": visible}));
        let before = settings(&h);
        let mut normal: Vec<Vec<u8>> = Vec::new();
        if normal_first {
            normal.extend([fit(&h, id, None).pixels, zoomed(&h, id, None).pixels]);
        }
        for _ in 0..2 {
            let marked = [fit(&h, id, shown).pixels, zoomed(&h, id, shown).pixels];
            let plain = [fit(&h, id, None).pixels, zoomed(&h, id, None).pixels];
            for (a, b) in marked.iter().zip(&plain) {
                assert_eq!(a != b, shown.is_some(), "the mask is shown when asked for");
            }
            normal.extend(plain);
        }
        // The mask shown last of all, then the export, and the normal pictures after it.
        fit(&h, id, shown);
        zoomed(&h, id, shown);
        let name = format!("mask-{visible}-{normal_first}-{}.png", shown.is_some());
        let target = scratch().join(name);
        let p = json!({"id": id, "target": target.to_string_lossy(), "format": "png"});
        ok(&h, "app.export", p);
        normal.push(std::fs::read(&target).expect("written"));
        normal.push(h.render(id, 300, 300, 0, 1).expect("small").pixels);
        normal.extend([fit(&h, id, None).pixels, zoomed(&h, id, None).pixels]);
        assert_eq!(settings(&h), before, "showing a mask changes no edit");
        normal
    };
    for visible in [true, false] {
        for normal_first in [true, false] {
            let (shown, never) = (
                run(visible, normal_first, Some(1)),
                run(visible, normal_first, None),
            );
            assert_eq!(shown.len(), never.len());
            for (i, (a, b)) in shown.iter().zip(&never).enumerate() {
                assert!(
                    a == b,
                    "visible {visible}, normal first {normal_first}: normal picture {i} changed"
                );
            }
        }
    }
}

#[test]
fn a_shown_mask_carries_no_film_grain() {
    let (h, id) = with_a_mask();
    let plain = fit(&h, id, None);
    ok(
        &h,
        "lt.grain",
        json!({"id": id, "grain": {"amount": 80, "size": 40, "roughness": 50}}),
    );
    assert_ne!(fit(&h, id, None).pixels, plain.pixels, "the grain shows");
    tinted(
        &fit(&h, id, Some(1)),
        &plain,
        "grain",
        circle((300.0, 200.0), 60.0),
    );
}

#[test]
fn an_id_that_names_no_mask_is_an_error_not_another_mask() {
    let (h, id) = with_a_mask();
    // 65537 is 1 in 16 bits.
    for (mask, why) in [(0, "no mask 0"), (2, "no mask 2"), (65537, "no mask 65537")] {
        let e = h.render_mask(id, Some(mask), (600, 600), 0, 1).err();
        assert_eq!(e.as_deref(), Some(why));
        let e = h.render_region_mask(id, Some(mask), FULL, WINDOW, 0, 1);
        assert_eq!(e.err().as_deref(), Some(why));
    }
    let mut s = settings(&h);
    s["masks"][0]["id"] = json!(65537);
    ok(&h, "lt.replaceSettings", json!({"id": id, "settings": s}));
    let e = h.render_mask(id, Some(65537), (600, 600), 0, 1).err();
    assert!(e.expect("refused").contains("too large"));
}

#[test]
fn the_c_functions_show_a_mask_or_say_why_not() {
    let (h, id) = with_a_mask();
    let want = (fit(&h, id, Some(1)).pixels, zoomed(&h, id, Some(1)).pixels);
    let h = Box::into_raw(Box::new(h));
    // SAFETY: `h` is a live session freed once below; each image is freed once.
    unsafe {
        let (x, y, w, height) = WINDOW;
        let pictures = [
            (lt_render_mask(h, id, 1, 600, 600, 0, 7), &want.0),
            (
                lt_render_region_mask(h, id, 1, FULL.0, FULL.1, x, y, w, height, 0, 7),
                &want.1,
            ),
        ];
        for (img, want) in pictures {
            assert!((*img).error.is_null());
            assert_eq!((*img).request_id, 7);
            let got = std::slice::from_raw_parts((*img).pixels, (*img).pixels_len);
            assert!(got == want.as_slice());
            lt_image_free(img);
        }
        for img in [
            lt_render_mask(h, id, 9, 600, 600, 0, 7),
            lt_render_region_mask(h, id, 9, FULL.0, FULL.1, x, y, w, height, 0, 7),
            lt_render_mask(std::ptr::null_mut(), id, 1, 600, 600, 0, 7),
        ] {
            assert!(!(*img).error.is_null() && (*img).pixels.is_null());
            lt_image_free(img);
        }
        lt_session_free(h);
    }
}

// ---------------------------------------------------------------- where a mask's points are

fn moved(
    h: &LtSession,
    id: u64,
    to: &str,
    crop: bool,
    points: &[(f64, f64)],
) -> Vec<Option<(f64, f64)>> {
    let points: Vec<Value> = points.iter().map(|p| json!([p.0, p.1])).collect();
    let p = json!({"id": id, "to": to, "crop": crop, "points": points});
    ok(h, "lt.maskPoints", p)["points"]
        .as_array()
        .expect("points")
        .iter()
        .map(|p| Some((p.get(0)?.as_f64()?, p.get(1)?.as_f64()?)))
        .collect()
}

/// Where the tint of mask 1 is in the picture as drawn: the middle of the pixels it changed, as fractions.
fn seen(h: &LtSession, id: u64, crop: bool) -> (f64, f64) {
    let flags = if crop { 0 } else { RENDER_NO_CROP };
    let shot = |mask| {
        h.render_mask(id, mask, (1200, 1200), flags, 1)
            .expect("render")
    };
    let (plain, shown) = (shot(None), shot(Some(1)));
    let (mut x, mut y, mut n) = (0.0, 0.0, 0.0);
    for (i, (a, b)) in shown
        .pixels
        .as_chunks::<4>()
        .0
        .iter()
        .zip(plain.pixels.as_chunks::<4>().0)
        .enumerate()
    {
        if a != b {
            x += (i % plain.width) as f64 + 0.5;
            y += (i / plain.width) as f64 + 0.5;
            n += 1.0;
        }
    }
    assert!(n > 200.0, "the mask shows ({n} pixels)");
    (x / n / plain.width as f64, y / n / plain.height as f64)
}

/// Under the photo's current settings: a point of the picture, sent to the mask's frame and given to a small mask, is
/// where the engine draws that mask; and it comes back to the same point.
fn agrees_with_the_picture(h: &LtSession, id: u64, what: &str) {
    if masks(h).is_empty() {
        add_radial(h, 0.5, 0.5, 0.02);
    }
    for crop in [true, false] {
        for want in [(0.28, 0.35), (0.7, 0.2), (0.75, 0.8)] {
            let on = moved(h, id, "mask", crop, &[want])[0].expect("a place on the photo");
            let shape = radial(on.0, on.1, 0.02, 0.0);
            ok(h, "mask.update", json!({"id": 1, "shape": shape}));
            let got = seen(h, id, crop);
            let off = (got.0 - want.0).hypot(got.1 - want.1) * 1200.0;
            assert!(
                off < 1.0,
                "{what}, crop {crop}: {want:?} drawn at {got:?}, {off:.2} px off"
            );
            let back = moved(h, id, "picture", crop, &[on])[0].expect("a place in the picture");
            let off = (back.0 - want.0).hypot(back.1 - want.1);
            assert!(
                off < 1e-6,
                "{what}, crop {crop}: {want:?} came back as {back:?}"
            );
        }
    }
}

#[test]
fn points_are_where_the_engine_draws_them_under_every_geometry_edit() {
    let h = session();
    let id = source(&h, (1536, 1024));
    let start = settings(&h);
    type Step = (&'static str, Value);
    let crop: Step = ("crop.set", json!({"rect": [0.1, 0.15, 0.85, 0.9]}));
    let straighten: Step = ("crop.straighten", json!({"angle": 4.0}));
    let distortion: Step = (
        "develop.set",
        json!({"values": {"optics.distortion": 40.0}}),
    );
    let perspective: Step = (
        "develop.set",
        json!({"values": {"geometry.vertical": 30.0, "geometry.horizontal": -20.0}}),
    );
    let turn: Step = ("photo.rotateLeft", json!({}));
    let flip_h: Step = ("photo.flipHorizontal", json!({}));
    let flip_v: Step = ("photo.flipVertical", json!({}));
    let cases: Vec<(&str, Vec<Step>)> = vec![
        ("nothing", vec![]),
        ("crop", vec![crop.clone()]),
        ("straighten", vec![straighten.clone()]),
        ("flip across", vec![flip_h.clone()]),
        ("flip down", vec![flip_v]),
        ("quarter turn", vec![turn.clone()]),
        ("distortion", vec![distortion.clone()]),
        ("perspective", vec![perspective.clone()]),
        (
            "all of them",
            vec![turn, flip_h, distortion, perspective, straighten, crop],
        ),
    ];
    for (what, steps) in cases {
        ok(
            &h,
            "lt.replaceSettings",
            json!({"id": id, "settings": start}),
        );
        for (command, p) in steps {
            ok(&h, command, p);
        }
        agrees_with_the_picture(&h, id, what);
    }
}

#[test]
fn points_follow_a_lens_profile() {
    let h = session();
    let path = clipped_red_dng("mask-points.dng");
    let r = ok(
        &h,
        "library.import",
        json!({"paths": [path], "mode": "add"}),
    );
    let id = r["imported"][0].as_u64().expect("imported");
    ok(&h, "library.select", json!({"ids": [id], "active": id}));
    let mut center = h
        .lock()
        .develop_of(PhotoId(id))
        .expect("settings")
        .crop
        .geometry
        .rect
        .center();
    (center.x, center.y) = (0.5, 0.5);
    let warp = EmbeddedWarp {
        planes: [[1.0, -0.08, 0.0, 0.0, 0.0, 0.0]; 3],
        center,
        radius: 0.6,
    };
    let lens = EmbeddedLens {
        warp: Some(warp),
        source: LensSource::Chosen,
        ..Default::default()
    };
    h.lock()
        .catalog
        .apply(Op::SetEmbeddedLens {
            id: PhotoId(id),
            lens: Some(Box::new(lens)),
        })
        .expect("a lens");
    let far = (0.05, 0.05);
    let without = moved(&h, id, "mask", false, &[far])[0].expect("a place");
    ok(
        &h,
        "develop.merge",
        json!({"settings": {"optics": {"lens_profile": true}}}),
    );
    let with = moved(&h, id, "mask", false, &[far])[0].expect("a place");
    assert!(
        (with.0 - without.0).abs() > 0.005,
        "the lens moves {without:?} to {with:?}"
    );
    agrees_with_the_picture(&h, id, "lens profile");
}

#[test]
fn points_outside_the_picture_have_a_place_and_only_impossible_ones_are_null() {
    let h = session();
    let id = photo(&h);
    ok(&h, "crop.set", json!({"rect": [0.5, 0.5, 1.0, 1.0]}));
    let out = moved(
        &h,
        id,
        "picture",
        true,
        &[(0.0, 0.0), (0.5, 0.5), (2.0, 1.0)],
    );
    let close = |a: Option<(f64, f64)>, b: (f64, f64)| {
        let a = a.expect("a place");
        assert!((a.0 - b.0).hypot(a.1 - b.1) < 1e-9, "{a:?} is not {b:?}");
    };
    close(out[0], (-1.0, -1.0));
    close(out[1], (0.0, 0.0));
    close(out[2], (3.0, 1.0));

    ok(
        &h,
        "develop.set",
        json!({"values": {"optics.distortion": 100.0}}),
    );
    // Past about 1.3 half diagonals from the middle this correction turns back on itself: the engine's search then finds
    // no point, or one on the far side of the photo.
    let far = [(0.75, 0.75), (1.5, 1.5), (3.0, 3.0), (50.0, 50.0)];
    let out = moved(&h, id, "picture", true, &far);
    assert!(out[0].is_some());
    assert_eq!(out[1..], [None, None, None]);
    let out = moved(&h, id, "mask", false, &[(0.9, 0.9), (1.5, 1.5), (3.0, 3.0)]);
    assert!(out[0].is_some());
    assert_eq!(out[1..], [None, None]);

    // Likewise past a perspective's horizon.
    ok(
        &h,
        "develop.set",
        json!({"values": {"optics.distortion": 0.0, "geometry.vertical": 100.0}}),
    );
    let down: Vec<(f64, f64)> = (-40..=40).map(|i| (0.5, f64::from(i) / 4.0)).collect();
    for to in ["mask", "picture"] {
        let ys: Vec<Option<f64>> = moved(&h, id, to, false, &down)
            .into_iter()
            .map(|p| p.map(|p| p.1))
            .collect();
        let placed: Vec<f64> = ys.iter().flatten().copied().collect();
        assert!(placed.len() > 10, "{to}: {ys:?}");
        assert!(
            placed.is_sorted(),
            "{to}: a point comes back on the wrong side: {ys:?}"
        );
        assert!(placed.len() < down.len(), "{to}: none is past the horizon");
    }
}

/// The picture's own middle under a correction, where which way is outwards is only a matter of rounding.
#[test]
fn the_middle_always_has_a_place() {
    let h = session();
    let id = photo(&h);
    ok(
        &h,
        "develop.set",
        json!({"values": {"optics.distortion": 40.0}}),
    );
    for tenths in -100..=100 {
        ok(
            &h,
            "crop.straighten",
            json!({"angle": f64::from(tenths) / 10.0}),
        );
        for to in ["mask", "picture"] {
            let near = [(0.5, 0.5), (0.5, 0.5 + 1e-12), (0.499, 0.501)];
            let out = moved(&h, id, to, true, &near);
            assert!(out.iter().all(Option::is_some), "{tenths}, {to}: {out:?}");
        }
    }
}

#[test]
fn asking_where_points_are_changes_nothing() {
    let h = session();
    let id = photo(&h);
    let first = add_radial(&h, 0.3, 0.3, 0.1);
    let second = add_radial(&h, 0.6, 0.6, 0.1);
    let before = settings(&h);
    let steps = |h: &LtSession| {
        let s = h.lock();
        (
            s.active_mask,
            s.catalog.photo(PhotoId(id)).expect("photo").history.len(),
        )
    };
    let was = steps(&h);
    assert_eq!(was.0.map(u64::from), Some(second));
    for to in ["mask", "picture"] {
        assert_eq!(moved(&h, id, to, true, &[(0.2, 0.4), (0.9, 0.1)]).len(), 2);
    }
    assert!(moved(&h, id, "mask", true, &[]).is_empty());
    assert_eq!(settings(&h), before);
    assert_eq!(steps(&h), was);
    undo(&h);
    assert_eq!(
        ids(&h),
        [first],
        "the last undo step is still the second mask"
    );

    let good = json!({"id": id, "to": "mask", "points": [[0.1, 0.2]]});
    ok(&h, "lt.maskPoints", good.clone());
    for (key, bad) in [
        ("id", json!(999_999)),
        ("id", Value::Null),
        ("to", json!("photo")),
        ("to", Value::Null),
        ("points", json!([[0.1]])),
        ("points", json!([[0.1, "0.2"]])),
        ("points", json!([[0.1, 0.2, 0.3]])),
        ("points", Value::Null),
        ("crop", json!(1)),
    ] {
        let mut p = good.clone();
        p[key] = bad;
        assert_eq!(h.execute("lt.maskPoints", &p)["ok"], false, "{p}");
    }
}
