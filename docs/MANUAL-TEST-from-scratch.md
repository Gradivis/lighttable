# Manual test: a photoshoot from scratch (alpha 48)

By hand, on throwaway data only. Everything the test makes stays inside one folder, `TEST from scratch (delete me)`, so nothing touches the real Photography, RAW Workbench, Finals or Clients folders, or any real Lightroom catalog. Steps marked **Risk** have never been run inside Lightroom (the plugin's `-- VERIFY:` items).

Make the kit (the raw is optional; with it, the card has a real CR2 and its camera JPEG):

```
LT_RAW_SAMPLE=~/LightTable-samples/lt-raw-sample/5DM39758.CR2 python3 tools/make-test-card.py --from-scratch
```

It prints these steps with the folders filled in.

## Steps

1. **A TEST persona.** Settings › New Persona…, name it `TEST`. Set its Finals folder to `<FINALS>` and its RAW Workbench folder to `<PHOTO DUMP>`. *See:* TEST in the persona list.
2. **New Photoshoot.** On Photoshoots (sidebar), the accented New Photoshoot button. Keep **New folders** chosen; Persona TEST, Type (any), name `TEST from scratch` (the field reads "Give this photoshoot a name…" while empty), no client, Create and Add from a Card…. *See:* `<FINALS>/TEST from scratch/` with `photoshoot.json` and `Finals/`, and `<PHOTO DUMP>/TEST from scratch/` (the RAW Workbench copy). The Add from a Card or Folder sheet opens.
3. **Add from a Card or Folder.** Choose `<CARD>`. *See:* every file copied and checked (8 JPEGs, plus `IMG_0009.CR2` and `IMG_0009.JPG` with the raw), in capture-date folders; `originals.json` appears and **no** `previews/` (alpha 49: previews go to `~/Library/Application Support/LightTable/Previews/<id>/`, where a folder named by the id in `photoshoot.json` appears); the card folder unchanged.
4. **Pick.** Check `IMG_0001.JPG`, `IMG_0002.JPG`, `IMG_0009.CR2`, `IMG_0009.JPG`; Select for Editing (P). *See:* the "Selected for editing" filter shows the four; `picks.json` appears.
5. **Reject.** Check `IMG_0008.JPG`; Reject (X). *See:* it leaves All at once, and the filter reads "Rejected (1)". Batch delete is optional (File › Batch Delete…; it only ever moves to the Trash).
5a. **Delete (alpha 48).** Check `IMG_0007.JPG` and `IMG_0001.JPG`; Delete at the right end of the action bar. *See:* one confirmation, "Move 2 originals to the Trash?", saying 1 is selected for editing; Cancel leaves both. Then check only `IMG_0007.JPG`, Delete, Move to the Trash. *See:* it (and nothing else of this photoshoot, alpha 49: no preview) in the macOS Trash, not deleted outright; Delete dimmed again with nothing checked, and under Finals.
6. **Edit in LightCraft.** Check `IMG_0001.JPG`; Edit in… › LightCraft. Change the exposure, then close LightCraft. *See:* `IMG_0001.xmp` beside the original in the RAW Workbench copy; a `LightCraft Library` folder beside `photoshoot.json`.
7. **Export.** Check `IMG_0001.JPG`, `IMG_0009.CR2`, `IMG_0009.JPG`; Edit in… › Export to Finals with LightCraft…. *See:* "Exported 2, 1 noted" with "IMG_0009.JPG skipped: IMG_0009.CR2 makes the final"; `IMG_0001.jpg` shows the edit; `finals.json` beside `photoshoot.json`; Update finals is disabled.
8. **Update finals.** Edit `IMG_0001.JPG` in LightCraft again, close it, switch Originals | Finals to reload. *See:* the two-arrow mark on its tile; Update finals enabled; pressing it says "Exported 1" and the mark goes.
9. **Risk: link a Lightroom catalog.** Install the plugin (`tools/lightroom/install-plugin.sh`). In Lightroom Classic, File › New Catalog… inside `<KIT>` (switch back to the real catalog after the test). In LightTable, the photoshoot's Settings tab (beside Photos, under its name) › Lightroom catalog › Link a Lightroom catalog… and choose it. *See:* the card names the catalog.
10. **Risk: Edit in Lightroom Classic.** Check `IMG_0002.JPG`; Edit in… › Lightroom Classic. In Lightroom, Library › Plug-in Extras › Add LightTable selection. *See:* the collection "TEST from scratch (LightTable)" in the collection set "LightTable", holding the photo. A wrong catalog open should be refused with a sentence.
11. **Risk: export from Lightroom.** Edit `IMG_0002.JPG` in Lightroom, then Library › Plug-in Extras › Export LightTable collection to Finals. *See:* `IMG_0002.jpg` in the Finals folder, no hidden `.lighttable-export-…` folder left behind.
12. **Risk: a camera JPEG alone (alpha 47).** Check only `IMG_0009.JPG`, Edit in… › Lightroom Classic, then Add LightTable selection. *See:* a warning, "IMG_0009.JPG not added: Lightroom treats it as the companion of IMG_0009.CR2 beside it. Send IMG_0009.CR2 from LightTable to add the photo." (or the JPEG is added, if Lightroom's "Treat JPEG files next to raw files as separate photos" is on).
13. **Adopt existing finals (alpha 47).** The photoshoot's Settings tab › Finals › Adopt existing finals…. *See:* a count first (the Lightroom-made `IMG_0002.jpg`, newer than its original), and nothing written until Adopt. After Adopt, `finals.json` lists it with `"adopted"`, the final itself unchanged. Running it again: "No finals here need adopting".
14. **Featured image (alpha 48).** On Photoshoots, the card for `TEST from scratch` shows the first final (`IMG_0001.jpg`). In the photoshoot, right-click `IMG_0002.JPG` › Use as Featured Image; back on Photoshoots the card shows it, and `photoshoot.json` has `"featured": "Originals/…/IMG_0002.JPG"`. Settings tab › Use the Default Featured Image puts the first final back and removes the key.
15. **Use an existing folder (alpha 48).** New Photoshoot › **Use an existing folder**, choose `<FINALS>/TEST from scratch` again. *See:* one sentence saying the folder is already a photoshoot, and Add Photoshoot dimmed; nothing written. (This is how the harmonising pass registers each real photoshoot: one folder at a time, paths only.)
16. **Galleries (alpha 48).** Galleries in the sidebar. *See:* the TEST gallery card, and the accented Import Gallery button in the same place as New Photoshoot on Photoshoots.
17. **Offline (alpha 49).** Rename `<PHOTO DUMP>` for a moment, reopen the photoshoot. *See:* the grid still there from the preview cache, each tile with a small drive mark whose tooltip reads "The drive with the originals is offline, preview only", "Originals offline" at the foot of the info column, Edit in…, Delete and Add from a Card or Folder dimmed, picks and flags still working, the card on Photoshoots still showing its image, and no record changed. Rename it back.
18. **Previews in Settings (alpha 49).** Settings › Photoshoots › Previews. *See:* the file count and size and the folder. Clear Previews…, confirm. *See:* "Removed N files."; `<FINALS>/TEST from scratch` unchanged. Reopen the photoshoot. *See:* "Making previews 1 of 10 · Stop" at the foot of the info column while the tiles fill in, then the line empties; switching Originals | Finals never moves it.

## Clean up

Move `<KIT>` to the Trash (card, TEST folders and the TEST catalog are all inside it), delete the TEST persona in Settings, and in Lightroom switch back to the real catalog. The TEST photoshoot's previews are in the cache on this Mac; Settings › Previews › Clear Previews… removes them (and every other photoshoot's, which are made again when each opens). Nothing else was written.
