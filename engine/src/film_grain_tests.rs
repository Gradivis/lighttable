//! G1b: Film Grain in the loupe's renders and through `lt_grain_apply` (film_grain.rs). The export side is
//! `export::grain_tests`.

use crate::tests::{photo, session};
use crate::*;
use lightcraft_engine::catalog::PhotoId;
use serde_json::{Value, json};

pub(crate) fn set(h: &LtSession, id: u64, grain: Value) {
    let r = h.execute("lt.grain", &json!({"id": id, "grain": grain}));
    assert_eq!(r["ok"], true, "{r}");
}

pub(crate) fn on(colour: f64) -> Value {
    json!({"v": 1, "amount": 80, "size": 25, "roughness": 50, "colour": colour, "tone": 0, "iso": 800, "seed": 7})
}

/// The C ABI on an RGBA8 picture `w` wide, rows packed.
fn grain_apply(
    h: &LtSession,
    id: u64,
    px: &mut [u8],
    (w, rows): (usize, usize),
    at: (u32, u32, u32, u32),
) -> i32 {
    let hp = h as *const LtSession as *mut LtSession;
    // SAFETY (test): a live handle and a buffer of exactly `rows` packed RGBA8 rows.
    unsafe {
        lt_grain_apply(
            hp,
            id,
            px.as_mut_ptr().cast(),
            w as u32,
            rows as u32,
            (w * 4) as u32,
            8,
            4,
            at.0,
            at.1,
            at.2,
            at.3,
        )
    }
}

#[test]
fn lt_grain_is_the_wrappers_own_and_checks_its_params() {
    assert!(ALLOWED.contains(&"lt.grain"));
    let h = session();
    let id = photo(&h);
    for bad in [
        json!({"id": id, "grain": 5}),
        json!({"id": id, "grain": {"amount": "lots"}}),
        json!({"id": id, "grain": {"seed": -1}}),
        json!({"id": id, "grain": {"iso": 1u64 << 33}}),
        json!({"grain": on(0.0)}),
    ] {
        assert_eq!(h.execute("lt.grain", &bad)["kind"], "BadParams", "{bad}");
    }
    assert_eq!(
        h.execute("lt.grain", &json!({"id": 987_654, "grain": on(0.0)}))["ok"],
        false
    );
    set(&h, id, on(0.0));
    assert!(h.film_grain(id, false).is_some());
    set(&h, id, Value::Null);
    assert!(h.film_grain(id, false).is_none());
    set(&h, id, json!({"amount": 0}));
    assert!(h.film_grain(id, false).is_none(), "Amount 0 is off");
}

/// No grain set: the render is exactly the one without grain (as before G1b). With grain: the picture changes, its
/// histogram does not (taken before grain), and the render without grain is the one with no grain set.
#[test]
fn renders_add_grain_last_and_only_when_set() {
    let h = session();
    let id = photo(&h);
    let plain = h.render(id, 600, 600, 0, 1).expect("render");
    let no_grain = h.render(id, 600, 600, RENDER_NO_GRAIN, 2).expect("render");
    assert_eq!(plain.pixels, no_grain.pixels, "no grain set: none added");
    set(&h, id, on(40.0));
    let grained = h.render(id, 600, 600, 0, 3).expect("render");
    let held = h.render(id, 600, 600, RENDER_NO_GRAIN, 4).expect("render");
    assert_eq!(
        held.pixels, plain.pixels,
        "RENDER_NO_GRAIN is the picture before G1b"
    );
    assert_ne!(grained.pixels, plain.pixels, "grain added");
    assert_eq!(
        grained.histogram, plain.histogram,
        "the histogram is before grain"
    );
    // `lt_grain_apply` on the picture without grain is the engine's own grain, to the sample.
    let mut px = held.pixels.clone();
    let (w, ht) = (held.width, held.height);
    assert_eq!(
        grain_apply(&h, id, &mut px, (w, ht), (0, 0, w as u32, ht as u32)),
        GRAIN_OK
    );
    assert_eq!(px, grained.pixels);
}

/// a draft render (a drag) reads the mono fields, so its grain is Colour 0's.
#[test]
fn a_draft_render_takes_colour_zero_grain() {
    let h = session();
    let id = photo(&h);
    set(&h, id, on(60.0));
    let draft = h.render(id, 512, 512, RENDER_DRAFT, 1).expect("draft");
    let full = h.render(id, 512, 512, 0, 2).expect("full");
    set(&h, id, on(0.0));
    let mono = h.render(id, 512, 512, RENDER_DRAFT, 3).expect("draft");
    assert_eq!(draft.pixels, mono.pixels);
    let mono_full = h.render(id, 512, 512, 0, 4).expect("full");
    assert_ne!(full.pixels, mono_full.pixels, "a full render keeps Colour");
}

/// A zoomed window gets the grain of its place in the frame: the same as `lt_grain_apply` there, and where the
/// engine's window renders the same picture as its whole frame, the whole frame's grain to the sample.
#[test]
fn a_region_gets_the_whole_frames_grain() {
    let h = session();
    let id = photo(&h);
    let p = h.lock().catalog.photo(PhotoId(id)).cloned().expect("photo");
    let (fw, fh) = (p.width / 4, p.height / 4);
    set(&h, id, on(30.0));
    let whole = h
        .render_region(id, (fw, fh), (0, 0, fw, fh), 0, 1)
        .expect("whole");
    let base = h
        .render_region(id, (fw, fh), (0, 0, fw, fh), RENDER_NO_GRAIN, 2)
        .expect("whole");
    assert_eq!((whole.width, whole.height), (fw as usize, fh as usize));
    for (x, y, w, ht) in [(37u32, 21u32, 301u32, 157u32), (fw - 211, fh - 99, 211, 99)] {
        let win = h
            .render_region(id, (fw, fh), (x, y, w, ht), 0, 3)
            .expect("window");
        let mut own = h
            .render_region(id, (fw, fh), (x, y, w, ht), RENDER_NO_GRAIN, 4)
            .expect("window")
            .pixels;
        assert_eq!((win.width, win.height), (w as usize, ht as usize));
        assert_eq!(
            grain_apply(&h, id, &mut own, (w as usize, ht as usize), (x, y, fw, fh)),
            GRAIN_OK
        );
        assert_eq!(own, win.pixels, "window at {x},{y}");
        let cut = |px: &[u8]| -> Vec<u8> {
            (y..y + ht)
                .flat_map(|r| {
                    let at = (r * fw + x) as usize * 4;
                    px[at..at + w as usize * 4].to_vec()
                })
                .collect()
        };
        let window_base = h
            .render_region(id, (fw, fh), (x, y, w, ht), RENDER_NO_GRAIN, 5)
            .expect("window")
            .pixels;
        // (the demo photo with no edits: a window renders its pixels exactly)
        assert_eq!(cut(&base.pixels), window_base, "window base at {x},{y}");
        assert_eq!(cut(&whole.pixels), win.pixels, "window grain at {x},{y}");
    }
}

#[test]
fn lt_grain_apply_refuses_a_bad_buffer_and_leaves_it() {
    let h = session();
    let id = photo(&h);
    set(&h, id, on(0.0));
    let mut px = vec![128u8; 64 * 32 * 4];
    let before = px.clone();
    assert_eq!(
        grain_apply(&h, id, &mut px, (64, 32), (0, 0, 32, 32)),
        GRAIN_BAD_BUFFER,
        "outside the frame"
    );
    let hp = &h as *const LtSession as *mut LtSession;
    // SAFETY (test): a live handle; each call is refused before the buffer is read.
    unsafe {
        let b = px.as_mut_ptr().cast();
        assert_eq!(
            lt_grain_apply(hp, id, b, 64, 32, 256, 12, 4, 0, 0, 64, 32),
            GRAIN_BAD_BUFFER,
            "bits"
        );
        assert_eq!(
            lt_grain_apply(hp, id, b, 64, 32, 256, 8, 2, 0, 0, 64, 32),
            GRAIN_BAD_BUFFER,
            "channels"
        );
        assert_eq!(
            lt_grain_apply(hp, id, b, 64, 32, 100, 8, 4, 0, 0, 64, 32),
            GRAIN_BAD_BUFFER,
            "stride"
        );
        assert_eq!(
            lt_grain_apply(hp, id, b, 32, 16, 255, 16, 4, 0, 0, 64, 32),
            GRAIN_BAD_BUFFER,
            "odd stride"
        );
        assert_eq!(
            lt_grain_apply(
                hp,
                id,
                std::ptr::null_mut(),
                64,
                32,
                256,
                8,
                4,
                0,
                0,
                64,
                32
            ),
            GRAIN_BAD_BUFFER
        );
        assert_eq!(
            lt_grain_apply(std::ptr::null_mut(), id, b, 64, 32, 256, 8, 4, 0, 0, 64, 32),
            GRAIN_NO_ENGINE
        );
    }
    assert_eq!(px, before);
    // A photo with no grain: nothing to do.
    assert_eq!(
        grain_apply(&h, 987_654, &mut px, (64, 32), (0, 0, 64, 32)),
        GRAIN_OK
    );
    assert_eq!(px, before);
}
