# Crop slice (a): how `perform` is first called for crop

> Step 2b built (2026-11-22, branch `lt-crop-2b`): the crop tool UI, the gesture-end driver (`CropDragDriver`), the crop refusal read off the main actor, and Reset (one step; the user ruled 2026-11-22 that it also clears the flips, so `EditSession.resetAlsoClearsFlips` is true and Reset sends `crop.reset`). Slice (b) (branch `lt-crop-b`, 2026-11-22) adds the aspect menu, lock, rotate-aspect (X) and the straighten line-drag. Nothing seen on a screen yet.

Status: PROPOSAL (step 1, 2026-11-21). Nothing here is built. The wrapper `ALLOWED` list is unchanged until step 2. All command facts are from lightcraft 361e3bc (`crates/engine/src/cmd/develop.rs`, `crates/geom/src/crop*.rs`), read, not run, except where a test is named.

## What the checks found ("Crop slice (a), step 1")

- `EditGeometry` agrees with the engine's pictures (straighten sign, flips after the crop, all eight orientations before the straighten). Nothing to change.
- #2687 bites us, partly: only a sidecar (or a file's own XMP) with `crs:` crop and no `lc:settings` (one Lightroom wrote and neither LightCraft nor LightTable has saved). Corrected for the Normal orientation in step 2a-ii, refused otherwise (below).
- #3313 does not bite on the sample: it has no in-camera crop, and a crop in a sidecar for a CR2 is applied.

## The commands (crop ids only)

All of them need an active photo; the wrapper's `lt_execute` selects the one in the call (`library.select`), as it does for `develop.*`. Every one is one `edit()` step in the engine (`set_develop`), which `perform` ignores: LightTable takes `develop.get` and `develop.controls` after the command as the new state, one undo step. All rects are normalised to the ORIENTED size, in the STRAIGHTENED frame (the same as `EditGeometry.crop`). `crop_dims` reads the photo's own orientation, so a rotate made first is already counted. Angles are degrees, clockwise positive, clamped to -45...45.

| id | parameters | what it does | returns |
|---|---|---|---|
| `crop.set` | `rect?: [x0,y0,x1,y1]`, `angle?: number` (either or both) | Rect given: stored (corners sorted), then `constrained` to the turned photo (moved towards the centre, then shrunk, aspect kept). Angle alone: `with_angle`, the same as straighten. Error `bad` when the rect is under 2 % (`MIN_CROP_FRACTION`) of the shorter side, or not 4 numbers. The aspect LOCK is not applied by `crop.set` (only by drag and `crop.aspect`). | `{ok:true}`, no result |
| `crop.drag` | `handle: topLeft\|topRight\|bottomRight\|bottomLeft\|top\|right\|bottom\|left\|move` or 0...8, `from: [x,y]`, `to: [x,y]` (normalised, straightened frame), `start?: [x0,y0,x1,y1]` (default the current rect), `keepRatio?: bool` | One drag step: stops at the image edge, keeps the opposite edges, honours the aspect lock; `keepRatio` holds the present proportions for this drag (Shift). `start` makes it a pure function of (start, from, to), so a live drag can send every pointer move against the gesture's start rect and never accumulate. | `{ok:true}` |
| `crop.straighten` | `angle: number` (required) | Keeps the rect if it still fits the turned photo, else shrinks it about its centre (largest-of-aspect stays largest). | `{ok:true}` |
| `crop.aspect` | `aspect: "original"\|"free"\|"current"\|"toggle"\|"WxH"` (1x1, 4x5, 8.5x11, 5x7, 2x3, 4x3, 16x9, 16x10 or any `WxH` string) `\|[w,h]`, `orientation?: "crop"\|"given"` | Sets or clears the lock (`crop.aspect` in the document, a `[w,h]` tuple) and refits the rect to it. A named ratio takes the crop's present orientation; `[w,h]` is as given (taller than wide = portrait). `current` locks the present shape with no refit; `toggle` is lock/free. | `{ok:true}` |
| `crop.rotateAspect` | `{}` | Swaps the lock tuple and refits the rect to the swapped shape at the same angle (the X key). | `{ok:true}` |
| `crop.autoStraighten` | `{}` | Analyses the preview source for dominant lines, then runs `crop.straighten` with the level it found (rounded to 0.01). Needs the source decoded (slow on a first call, the one command here that is not instant). | `{ok:true, result:{changed:true, angle}}` or `{changed:false, reason}` (nothing changed, not an error) |
| `crop.reset` | `{}` | The default `Crop` struct: unit rect, angle 0, no aspect lock, AND `flip_h`/`flip_v` false (the flips live in the same struct: `d.crop = Default::default()`). So Reset also undoes a flip; the UI wording must say so, or Reset must be a `crop.set` + `crop.aspect free` pair instead. | `{ok:true}` |

Branch `lt-rotate-flip` (2026-11-27) allows exactly `photo.rotateLeft`, `photo.rotateRight`, `photo.flipHorizontal`, `photo.flipVertical` (route chosen: the engine's own commands, because a rotate also turns the masks and the lock, which a document edit would not), with four buttons top left of the crop tool (`EditSession.turn`, `RotateFlipTests`). Not crop ids, left out of step 2: flips and rotates are `photo.flipHorizontal`, `photo.flipVertical`, `photo.rotateLeft`, `photo.rotateRight` (library commands: they turn the crop rect with a rotate, not with a flip). `crop.lockAspect` is a UI id only (it runs `crop.aspect toggle`). `crop.angle` also exists as a control id and is already in the panel (`develop.set` re-fits the crop as straighten does, #742); the wrapper already allows `develop.set`, so the angle slider already behaves.

## The `ALLOWED` change (step 2)

Add exactly: `crop.set`, `crop.drag`, `crop.straighten`, `crop.aspect`, `crop.rotateAspect`, `crop.autoStraighten`, `crop.reset`. Nothing else. Contract test 1 (`commands_lighttable_calls_are_present`) already checks every non-wrapper `ALLOWED` id against `engine.commands`, so the list is covered for presence; add one wrapper test that runs each id once on the fixture photo and checks `develop.get` changed (or, for `crop.autoStraighten`, answered), and that a refused id such as `crop.flip` still gets `notAllowed`.

## How `perform` is called

`EditSession.perform(id, params:)` is unchanged. The crop tool owns a gesture on top of it:

1. Tool opens: render with crop off (below), draw the frame, nothing sent.
2. Gesture (handle drag, move, angle line-drag): each pointer move is ONE `perform("crop.drag", {handle, start: <rect at gesture start>, from: <pointer at start>, to: <pointer now>})` against the gesture's start state. Because `start` is explicit, a late or dropped answer cannot drift the rect. `perform` already drops a late answer when a newer edit landed (it returns false), so an in-flight drag only needs to coalesce: send the latest `to` once the previous one has answered.
3. Undo: today every `perform` is a step, so a drag would be hundreds. Needed before the UI: a gesture that groups `perform` results into one step (the slider path already has `beginGesture`/`endGesture` for `EditSettings`; the crop slice adds the same for `perform`: on gesture end, replace the steps since the gesture's start with the final one). This is Swift-only, in `EditSession`, with a test, and it is the first commit of step 3.
4. Esc cancels the gesture as one undo step: restore the state captured at the gesture start (no engine call needed: the document is the state).
5. Straighten slider and aspect menu: one `perform` per commit (slider released, menu pick). The slider's live feedback can stay the existing control path (`crop.angle` through `develop.set`).

## Rendering with crop off

`RenderFlags` already has `applyCrop`; `EmbeddedRenderEngine` already maps its absence to `LT_RENDER_NO_CROP` (and `lt_render_region` honours the same flag). Built in step 2a: `EditRenderQueue.Job.cropTool` (and `Job.of(_:drafts:region:cropTool:)`) drops `.applyCrop` from the request (`Job.flags`); nothing sets it yet. Correction to step 1: `EditRenderQueue` keys on nothing (it holds no pictures; it only drops an older request for a newer one), so the claim that it keys on `RenderRequest.flags` was wrong. What does hold pictures: the engine's view cache, which keys on `apply_crop` (`Session::view_key(p, apply_crop)`, read in 361e3bc) and was checked by rendering crop on, off, on, off through the queue (`EditGeometryEngineTests.testWithTheCropToolTheQueueDrawsTheWholeOrientedUnturnedPhotoAndWithoutItTheCrop`); and the loupe's own `edited` and `tile`, which are keyed by the photo key (and region and revision) only, NOT by the crop tool. Step 2b must re-render when the tool opens or closes and add `cropTool` to the `tile` key, or a zoomed tile of one can stand over the other. `cropTool` is part of `Job`'s equality. With the flag off the engine builds `Frame` with `CropGeometry::default()`: the picture is the whole ORIENTED image, UNROTATED (angle ignored too), and `flip_h`/`flip_v` are kept ("a flip is not part of the crop"). So in the tool:

- the picture is drawn with `EditGeometry(settings:)` where `crop` = the whole frame and `angle` = 0, flips as in the document;
- the crop rectangle is drawn as the quad `EditGeometry.oriented(fromStraightened:)` of its four corners (the engine's `crop_quad_norm` in the same maths), so it appears turned over the unturned picture;
- a pointer position goes back through `straightened(fromOriented:)` and is normalised to the straightened frame before it is sent as `from`/`to`.

(Alternative, UI only: rotate the picture client-side under a fixed grid, as upstream #4016 does. Decide at step 3; the commands do not change.)

## #2687: corrected where it can be proven, refused elsewhere (built in step 2a-ii, 2026-11-22)

Replaces step 2a's refuse-only rule (and the "not built" correction described here before). TEMPORARY, wrapper-side, Swift only (no engine or Rust change): it must be REMOVED when a pin bump brings the upstream fix, or the crop is turned twice. The canary that trips on a pin bump: `EditGeometryEngineTests.testTheEngineStillReadsALightroomCropAsStored` (the engine's own `lt.look` of the made-up `CropAngle="3"` sidecar still gives angle 3 and the corners as stored).

What it does. `EmbeddedRenderEngine.look` (the branch with no `lc:settings`, so the engine's `lt.look`) passes the engine's reading through `LightroomCropReading.outcome(xmp, document:, photo:)` before caching it:
- `xmp`: the sidecar if there is one, else the file's own XMP (ImageIO `CGImageSourceCopyMetadataAtIndex` serialised with `CGImageMetadataCreateXMPData`, read by `SidecarReader`): the same two sources `lt.look` reads (`sidecar.rs` `read_packet` when no sidecar is named). `photo`: ImageIO's pixel size (the stored aspect) and EXIF orientation.
- No XMP, or XMP with `lc:settings`: untouched (`unaffected`).
- `crs:HasCrop` false or absent: untouched, except a `CropAngle` that is not 0 or can't be read, which stays refused as before.
- `HasCrop` true: the `crs:` values are read exactly as the engine reads them (`crs.rs` `num`: trimmed, a leading `+`, `n/d` fractions, finite; edges default 0/0/1/1 and clamped to 0...1; angle clamped to -45...45). The document's `crop.geometry` must equal that reading (1e-9); if it does not, the document is not the engine's reading of these values and nothing is corrected (`unresolved`).
- Angle 0 with both orientations Normal: untouched (the engine's reading is already right).
- Angle not 0, the document's `orientation` Normal AND the file's own orientation Normal (1 or none): `crop.geometry` is rewritten with `LightroomCrop.normal` (LightTableKit), the catalog import's maths for the Normal orientation (`lightroom_catalog.rs` `catalog_crop`): with `w` = stored width / height, `angle' = -angle`, the corners `(CropLeft*w, CropTop)` and `(CropRight*w, CropBottom)` turned by `angle'` about `(w/2, 1/2)` (x' = c*dx - s*dy, y' = s*dx + c*dy), the new rect their bounding box with x divided by `w`. Only `crop.geometry.rect` and `.angle` change; the rest of the document is the engine's.
- Anything else (an orientation not Normal, either one; a size or orientation ImageIO can't read; an edge or angle it can't read; a document that is not the reading): `unresolved`, and crop commands are refused (`EditSession.cropRefusal`, `EditWords.cropFromLightroom`, PLACEHOLDER). The refusal is the same function: refused when the outcome is `unresolved`, or `corrected` (the document in hand is still the wrong one, e.g. on the CLI path, which has no document); allowed when `unaffected` or `correct` (the document holds the corrected crop).

Since the base the engine renders and saves from is the corrected text, the crop.angle slider, the render, crop commands and every save (`lc:settings` through SidecarWriter, unchanged) start from the corrected crop. Nothing is written by opening.

What is proven, and by which test:
- The maths is the engine's own: `LightroomCropTests` ports the engine's catalog tests (`catalog_crops_without_has_crop_are_imported`, `straightened_catalog_crops_round_trip` for +-6.5 degrees) and `straightened_catalog_crops_match_lightroom_exports` (a real Lightroom Classic catalog, 9504 x 6336, CropAngle -9.34444: Lightroom exported 7725 x 5150; the correction gives that within 3 px, the other sign is over 100 px off).
- The corrected document renders Lightroom's rectangle: `EditGeometryEngineTests.testAStraightenedLightroomCropIsCorrectedAndDrawsTheRectangleLightroomMeant` (made-up 400 x 300 gradient PNGs, a made-up Lightroom-format sidecar, CropAngle 3): every output pixel shows the source point Lightroom's crs values name (top-left at (Left, Top), bottom-right at (Right, Bottom), top edge turned by CropAngle, the sign Lightroom's export pins), worst 1.13 source px over 81 points (8-bit steps allow about 1.3); the engine's own reading drawn the same way is 22 px off.
- Outcomes on real formats (`EditModelEngineTests`, a copy of the approved CR2, made-up JPEGs): CropAngle 3 sidecar, HasCrop "True" and "1": the document and the Angle slider show -3 and the corrected rect, the render's aspect follows it, a slider save writes the corrected crop to `lc:settings`, every `crs:` value as found, `.bak` the sidecar as found; crop commands work and save. A JPEG with the same values in its own XMP and no sidecar: corrected, and the first save makes a sidecar with the corrected crop (no `.bak`). Untouched: a JPEG whose XMP has `lc:settings`, CropAngle 0, no sidecar and no XMP. Still refused: an unreadable angle. The rule case by case: `EditDocumentSessionTests` (`testWhichSidecarsRefuseCropCommands`, `testAStraightenedLightroomCropIsCorrectedOnlyFromTheEnginesOwnReading`, `testHasCropIsReadAsTheEngineReadsIt`).

Not proven, so refused: any non-Normal orientation (the document's or the file's own), since no Lightroom portrait crop exists to test against; this now includes a Lightroom crop at angle 0 on a photo whose own EXIF orientation is not Normal, which step 2a let through. A DNG's own XMP goes through the same ImageIO read as the JPEG's but no DNG fixture was tested. The CLI path (the default engine while the embedded one is a switch) is not corrected: crop commands are refused there as before, and a slider save of a crs-only straightened crop (non-zero CropAngle, no `lc:settings`) is refused there too, by the same gate (`EditSession.cliSaveRefusal`), until `lc:settings` exists in the sidecar (the embedded engine, LightCraft, or Lightroom changing the crop).

## Notes for step 2b (all done in 2b, see the record at the top)

- Reset must NOT call `crop.reset` (it clears both flips): send `crop.set {rect:[0,0,1,1], angle:0}` plus `crop.aspect {aspect:"free"}` in one gesture.
- A gesture the UI never ends blocks the idle save until the next edit, flush or close: 2b needs an end-on-idle or end-on-mouse-up guarantee, with a test.
- Drag answers are coalesced (only the newest answer is kept), so the gesture end must wait for the last `perform` to return.
- `crop.drag` needs an explicit `start`.
- The loupe's `edited` and `tile` pictures must be re-rendered when the tool opens and closes, and keyed by `cropTool`.
- The orientation half of the refusal rule stays unverified against a real Lightroom portrait crop.

## Uncertain

- `crop.reset` clears the flips (read from `Crop`'s `Default`, not run): decide whether Reset should, and test it before the UI offers it.
- `crop.autoStraighten` needs the full source; the first call on a raw may take seconds. Offer it only as an explicit button.
- The aspect lock lives in the document (`crop.aspect`), so it is part of the undo state and the saved sidecar; the UI must show it from there.
- Wording of any message is PLACEHOLDER; no UI is proposed here beyond the commands.
