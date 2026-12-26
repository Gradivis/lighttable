//! HEAL-UX-i2: `lt.frameSize` says the exact size a whole-frame render at the photo's own size (`render` 0 x 0) comes
//! back at, with the crop off (the heal tool's neural picture) or on, without rendering, so a neural fill can render
//! only its stroke's region of that frame and still record the frame's size as its patch's basis.

use crate::export::strips_tests::{Edit, apply, single_edits, source};
use crate::tests::session;
use crate::{LtSession, RENDER_NO_CROP};
use serde_json::json;

fn said(h: &LtSession, id: u64, crop: bool) -> (usize, usize) {
    let r = h.execute("lt.frameSize", &json!({"id": id, "crop": crop}));
    assert_eq!(r["ok"], true, "{r}");
    let size = |k: &str| r["result"][k].as_u64().unwrap_or_else(|| panic!("{r}")) as usize;
    (size("width"), size("height"))
}

fn rendered(h: &LtSession, id: u64, crop: bool) -> (usize, usize) {
    let flags = if crop { 0 } else { RENDER_NO_CROP };
    let r = h.render(id, 0, 0, flags, 0).expect("a render");
    (r.width, r.height)
}

#[test]
fn the_frame_size_is_the_whole_renders_size_under_every_edit() {
    let h = session();
    for size in [(1536, 1024), (1000, 1501)] {
        let id = source(&h, size);
        let start = h.execute("develop.get", &json!({}))["result"].clone();
        let mut edits: Vec<(&str, Vec<Edit>)> = single_edits();
        edits.push((
            "crop only",
            vec![Edit::Straighten(0.0, [0.1, 0.2, 0.77, 0.61])],
        ));
        for (name, e) in &edits {
            apply(&h, id, &start, e);
            for crop in [false, true] {
                assert_eq!(
                    said(&h, id, crop),
                    rendered(&h, id, crop),
                    "{size:?} {name} crop {crop}"
                );
            }
        }
        apply(&h, id, &start, &[]);
        let r = h.execute("photo.rotateLeft", &json!({"ids": [id]}));
        assert_eq!(r["ok"], true, "{r}");
        for crop in [false, true] {
            assert_eq!(
                said(&h, id, crop),
                rendered(&h, id, crop),
                "{size:?} rotated crop {crop}"
            );
        }
    }
    needs_a_photo_and_a_yes_or_no_crop(&h);
}

/// Part of the test above: two tests side by side raced to write the same source file.
fn needs_a_photo_and_a_yes_or_no_crop(h: &LtSession) {
    let id = source(h, (1536, 1024));
    assert_eq!(
        h.execute("lt.frameSize", &json!({"id": 999_999}))["ok"],
        false
    );
    assert_eq!(
        h.execute("lt.frameSize", &json!({"id": id, "crop": 1}))["ok"],
        false
    );
    let whole = rendered(h, id, false);
    assert_eq!(said(h, id, false), whole);
    assert_eq!(
        h.execute("lt.frameSize", &json!({"id": id}))["result"]["width"],
        whole.0,
        "the crop off when not said"
    );
}
