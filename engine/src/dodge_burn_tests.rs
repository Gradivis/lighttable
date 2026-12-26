//! DB-b: the mask commands the Dodge and Burn brushes use, straight on the engine. A
//! stroke and its exposure inside one interaction are one undo step, an explicit id names the mask (an absent one makes
//! a new mask, never the active one), exposure is clamped as upstream does, and the other mask commands stay out.

use crate::tests::{photo, session};
use crate::*;
use serde_json::{Value, json};

pub(crate) const MASK_IDS: [&str; 5] = [
    "mask.brushStroke",
    "mask.adjust",
    "mask.delete",
    "mask.rename",
    "mask.visible",
];

fn ok(h: &LtSession, id: &str, p: Value) -> Value {
    let r = h.execute(id, &p);
    assert_eq!(r["ok"], true, "{id}: {r}");
    r["result"].clone()
}

fn masks(h: &LtSession) -> Vec<Value> {
    ok(h, "develop.get", json!({}))["masks"]
        .as_array()
        .cloned()
        .unwrap_or_default()
}

fn mask(h: &LtSession, id: u64) -> Value {
    masks(h)
        .into_iter()
        .find(|m| m["id"] == id)
        .unwrap_or_else(|| panic!("no mask {id}"))
}

fn exposure(m: &Value) -> f64 {
    m["adjust"]["exposure"].as_f64().unwrap_or(0.0)
}

fn strokes(m: &Value) -> usize {
    m["components"][0]["shape"]["strokes"]
        .as_array()
        .map_or(0, Vec::len)
}

fn stroke(id: Option<u64>, x: f64) -> Value {
    let mut p = json!({"points": [[x, 0.3], [x, 0.7]], "size": 0.05, "feather": 50, "flow": 100});
    if let Some(id) = id {
        p["id"] = json!(id);
    }
    p
}

/// A stroke on mask `id` and its exposure, as one interaction (the brush's one step).
fn paint(h: &LtSession, id: u64, x: f64, ev: f64, name: &str) {
    ok(h, "develop.beginInteraction", json!({"label": name}));
    ok(h, "mask.brushStroke", stroke(Some(id), x));
    ok(
        h,
        "mask.adjust",
        json!({"id": id, "values": {"exposure": ev}}),
    );
    ok(h, "mask.rename", json!({"id": id, "name": name}));
    ok(h, "develop.endInteraction", json!({}));
}

#[test]
fn a_stroke_and_its_exposure_are_one_undo_step_on_the_mask_its_id_names() {
    let h = session();
    photo(&h);
    // Another mask first (as Lens Blur's subject would be), left active: the brush must never land on it.
    let made = ok(&h, "mask.brushStroke", stroke(None, 0.2));
    assert_eq!(made["activeMask"], 1);
    let other = mask(&h, 1);
    let start = masks(&h);

    paint(&h, 2, 0.6, 0.5, "Dodge");
    let dodge = mask(&h, 2);
    assert_eq!(dodge["name"], "Dodge");
    assert_eq!(exposure(&dodge), 0.5);
    assert_eq!(strokes(&dodge), 1);
    assert_eq!(mask(&h, 1), other, "the active mask is untouched");

    paint(&h, 2, 0.7, 0.5, "Dodge");
    assert_eq!(
        strokes(&mask(&h, 2)),
        2,
        "a second stroke joins the same mask"
    );
    let one = {
        let mut m = masks(&h);
        m.retain(|m| m["id"] == 1);
        m
    };
    assert_eq!(one, vec![other.clone()]);

    ok(&h, "edit.undo", json!({}));
    assert_eq!(strokes(&mask(&h, 2)), 1, "undo takes back one stroke");
    ok(&h, "edit.undo", json!({}));
    assert_eq!(
        masks(&h),
        start,
        "and the next the first stroke with its exposure and name"
    );
}

#[test]
fn exposure_is_clamped_as_upstream_does() {
    let h = session();
    photo(&h);
    paint(&h, 1, 0.5, 9.0, "Dodge");
    assert_eq!(exposure(&mask(&h, 1)), 4.0);
    paint(&h, 2, 0.5, -9.0, "Burn");
    assert_eq!(exposure(&mask(&h, 2)), -4.0);
}

#[test]
fn delete_by_id_removes_that_mask_only_as_one_step() {
    let h = session();
    photo(&h);
    paint(&h, 1, 0.3, 0.5, "Dodge");
    paint(&h, 2, 0.6, -0.5, "Burn");
    let both = masks(&h);
    ok(&h, "mask.delete", json!({"id": 1}));
    let left = masks(&h);
    assert_eq!(left.len(), 1);
    assert_eq!(left[0]["name"], "Burn");
    ok(&h, "mask.visible", json!({"id": 2, "visible": false}));
    assert_eq!(mask(&h, 2)["visible"], false);
    ok(&h, "edit.undo", json!({}));
    ok(&h, "edit.undo", json!({}));
    assert_eq!(masks(&h), both);
}

#[test]
fn the_other_mask_commands_stay_out() {
    let h = session();
    photo(&h);
    for id in [
        "mask.deleteAll",
        "mask.addComponent",
        "mask.component",
        "mask.sampleColor",
        "mask.objectPoint",
        "mask.refine",
        "mask.select",
    ] {
        assert_eq!(h.execute(id, &json!({}))["kind"], "notAllowed", "{id}");
    }
    assert!(masks(&h).is_empty(), "nothing was made");
}
