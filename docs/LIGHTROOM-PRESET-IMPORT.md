# Importing Lightroom presets in bulk

For anyone moving their Lightroom presets into LightTable. Safe to run again: presets already imported and unchanged are skipped.

## What you need

- The presets on disk, any of:
  - a folder of Lightroom exports (`.xmp`), one sub-folder per group, read with every folder inside it;
  - Lightroom Classic's own: `/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app/Contents/Resources/Settings/` (`Adobe/Presets/...` and `Classic/...`);
  - your own and third-party ones: `~/Library/Application Support/Adobe/CameraRaw/Settings`;
  - old `.lrtemplate` files, or a zipped preset pack (`.zip`) as it came.
- Cloud-only groups (Cinematic, Futuristic, Lifestyle, Travel and the like) are not on disk: in Lightroom, export them to a folder first (one folder per group), then use that folder.

## Steps

1. File › Import Lightroom Preset…, choose the folder(s), files or zipped packs.
2. The sheet reads them : the Source field (default `Lightroom`; type another and press Return to read again) names the parent group, and each preset shows its group and whether it is new (ticked), changed since it was imported (unticked: tick it to replace it) or unchanged (skipped).
3. Add to Presets writes the ticked ones and the report, as below. Running it again on the same folder finds everything unchanged and has nothing to add.

## What you get

- One `.lcpreset` file per preset in the Presets folder, named `<source> - <group> - <preset>.lcpreset` (a `:` becomes `-` in the file name only).
- A report in the Presets folder's `Preset Notes` folder, `<source> presets YYYY-MM-DD HHMM.md`: counts (new, unchanged, changed, could not be read, written), then each preset by group with what it dropped. Each run writes its own report and never replaces an earlier one.
- Running it again on the same folder: everything unchanged is skipped.

## Where the presets live and how to remove them

- The master preset store is `~/Library/Application Support/LightTable/Presets`. The imported `.lcpreset` files and the `Preset Notes` folder are there.
- With a presets folder in iCloud Drive (named `Recipes`), that folder is only a mirror of it. The mirror re-creates any file removed from it, so deleting presets there does nothing lasting.
- To remove presets, do it in the app, or delete them from the master folder while LightTable is closed.

## What to send back

The report file from `Preset Notes`, and a note of any preset that looks wrong when applied (its name and group).
