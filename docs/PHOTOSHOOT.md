# photoshoot.json

**Alpha 52: the folder this page called Photo Dump, and "the working copy", is the RAW Workbench (renamed everywhere on screen; the stored keys `photoDumpPath` and `photoDumpFolder` keep their names). See "The RAW Workbench" and "Clean Up RAW Workbench" below.**

**Alpha 47: every file on this page is versioned, refused when it is from a newer LightTable or unreadable, copied to `<name>.v<old>.bak` before a migration, and kept whole on rewrite (unknown keys too). Rules, the list of every stored file and the compatibility tests: `docs/DATA-COMPATIBILITY.md`.**

Added at alpha 32 (`docs/adr/0007-photoshoot-record-and-storage-places.md`). One file per photoshoot, in the photoshoot's own folder beside its `Finals/` folder, written by New Photoshoot's Create. Human-readable, so it can be read without LightTable. Code: `LightTable/Model/Photoshoot.swift` (`PhotoshootRecord`).

## Where it is

```
<Finals root>/<Photoshoot>/photoshoot.json      no client: the persona's Finals folder
<Finals root>/<Photoshoot>/Finals/              the finals; a gallery (gallery.json) only once Send finals to gallery makes one (FIN3)
<Finals root>/<Photoshoot>/picks.json           made by the first pick or flag (alpha 35)
<Finals root>/<Photoshoot>/originals.json       made by the first Add from a Card or Folder (alpha 36)
<Finals root>/<Photoshoot>/ingest-run.json      the last ingest's journal (alpha 50)
<Finals root>/<Photoshoot>/previews/            alpha 36 to 48 only; since alpha 49 previews are in LightTable's cache on this Mac and this folder is only read
<Finals root>/<Photoshoot>/LightCraft Library/  made by LightCraft at the first Edit in LightCraft (alpha 42); LightTable never writes in it
<Finals root>/<Photoshoot>/Videos/              finished videos, added in Finder, and the reels made from finals (REEL-1); shown, never played (Videos folder pass, below)
<Finals root>/<Photoshoot>/videos.json          the Videos folder's index, made by the first registration
<Finals Clients folder>/<client>/<Photoshoot>/  with a client, the same inside
<other location>/<Photoshoot>/                  alpha 39: when another location is chosen in New Photoshoot, the same inside
```

The photoshoot's folder holds no `Originals/` folder: the RAW Workbench copy is in the RAW Workbench folder, and each backup destination makes its own `Originals/` (below). **The location** (alpha 39) is the persona's Finals folder by default (for a client photoshoot, the client's folder in the Finals Clients folder, as in alpha 32), or any folder chosen with Other Location… in the sheet, which then holds `<Photoshoot>/` directly, with no client level. The RAW Workbench copy and the backups are placed as always, whatever the location.

`<Photoshoot>` is the name exactly as typed, outer spaces trimmed. Since alpha 39 a name a folder can't take is refused with a sentence, never quietly changed: empty, holding `/` or `:`, starting with a dot (a hidden folder) or holding a control character. No date prefix. Before Create, the sheet lists every folder and file Create will make, as absolute paths, in a fixed-size area; a name whose folder is already there at any place is refused and nothing is made. `<client>` is the client folder's name when the client has one, otherwise the client's name cleaned the same way. The RAW Workbench copy is `<RAW Workbench root>/<Photoshoot>/` (or under the RAW Workbench Clients folder), and each backup destination gets `<destination root>/<persona folder>/<Photoshoot>/Originals/` (or `<destination Clients folder>/<client>/<Photoshoot>/Originals/`), where `<persona folder>` is the name of the persona's Finals folder. Nothing is created below `Originals/` yet: the capture-date folders come with ingest.

## Fields (version 1)

| Key | Value |
|---|---|
| `version` | `1` |
| `id` | A random UUID, lower case. |
| `name` | The folder name as made; Photoshoot Settings (About) can change it afterwards, which renames only this record, never the folder, and not once the photoshoot has been sent to Lightroom, whose collection is named after it. |
| `kind` | `client`, `portfolio` or `press` (the gallery type; the gallery's `type` is set from it). |
| `persona` | The persona's key, as galleries carry it. |
| `client` | The client's id, or `null`. |
| `created` | ISO 8601, to the second. |
| `finalsPath` | Absolute path of the `Finals/` folder. Alpha 40: for a photoshoot added with Add an existing photoshoot, the Finals folder chosen there, whatever its name (the photoshoot folder itself or a folder inside it), or empty for none. Everything that reads Finals (the Finals side, finals picks, Batch delete's stem warning) reads this path, never `<folder>/Finals`. |
| `photoDumpPath` | Absolute path of the RAW Workbench copy's folder. Alpha 40: for an added photoshoot, the Originals folder chosen there (anywhere: RAW Workbench, an external drive), read in place, or empty for none. |
| `backups` | An array, one entry per destination: `destination` (its id in settings), `name`, `path` (absolute, the `Originals/` folder), `state` (`pending`, `copying`, `verified` or `failed`; written by the BackupJob since alpha 51: `verified` once every original is verified there, `failed` when one could not be, `pending` while stopped or not yet run; the job adds an entry for a destination the record lacks and changes only its own entry) and `folderCreated` (true once the photoshoot's folder and `Originals/` are made there; false for an offline destination, queued). |
| `previousOriginals` | Alpha 51: the originals locations this photoshoot was relinked away from, oldest first, each `{path, until}` (an ISO date). Absent or empty: `photoDumpPath` is the RAW Workbench copy. Non-empty: `photoDumpPath` is a relinked folder, read in place and read-only (no Delete, no ingest, no backup from it). Written only by Relink Originals and Relink to the Previous Location. |
| `galleries` | An array of `{folder, sidecar}`, relative to this file. FIN3 (2026-12-19): empty from Create; Send finals to gallery in the Finals view adds `{"folder": "Finals", "sidecar": "Finals/gallery.json"}` (the Finals folder relative to the photoshoot folder), keeping every entry already there. Photoshoots made before FIN3 keep the link Create wrote then. Alpha 40: from Add an existing photoshoot only when Add Finals as a gallery is ticked, relative to the photoshoot folder (`Lightroom/Exports`, or `.` with sidecar `gallery.json` when Finals is the folder itself). An array so one photoshoot can own several galleries later; an empty array is a normal state (a photoshoot needs no gallery, and a gallery need never be published). |
| `notes` | Free text, empty on Create; never cleared by a rewrite. |
| `content` | Reserved for content ratings: a plain string, one of `none`, `nudity`, `sexual`, `explicit`, or `null` (or absent) for not set. Set by hand only, never derived. Written as `null` on Create; nothing reads it yet. |
| `category` | Alpha 58, optional: `{"name": "Nova Nights", "subgroup": "Nimbus"}`, the photoshoot's category within its Type (`kind`), from its persona's list, and an optional sub-group inside it. Absent for none. Set in the photoshoot's Settings tab (About card). |
| `lightroom` | Alpha 45, optional: `{"catalog": "<absolute path of a .lrcat>"}`, the Lightroom catalog this photoshoot belongs to, set with Photoshoot Settings › Link a Lightroom catalog… on its screen and removed with Unlink. Absent when none is linked (Create does not write it). A path only: LightTable never opens, reads or writes the catalog. Other keys under `lightroom` are kept. |

Paths are stored resolved and absolute, home folder included, on purpose: the roots are settings that can change or move later, and the record must still say where this photoshoot's files went.

It never names a photo: no file names, no counts, no hashes. The originals index is a separate, rebuildable file that comes with ingest.

## Writing and reading

Written key by key from the list above (an allow-list, as the client page is in `ServerDocuments`), by coordinated write-then-rename (`JSONFile.write`), never delete-then-create, since the folder is usually in iCloud Drive. The file on disk is re-read inside the write and only the listed keys are replaced, so keys this version does not know (a later version's, or ones added by hand) survive every rewrite. The reader is tolerant: a missing or unknown value falls back (`kind` to `client`, a backup's `state` to `pending`, `content` to not set) and unknown keys are ignored. `sweep.py` and the galleries tracker do not read it (question 7).

## How LightTable finds them (alpha 34)

Only two ways, never by listing a folder: the folders Create made (and, since alpha 40, the folders added with Add an existing photoshoot) are remembered (bookmarks, like the gallery list), and for each gallery already in LightTable the one file `../photoshoot.json` beside its folder is read and taken in when it names that gallery (`folder` in `galleries`). A remembered photoshoot stays on Home after its last gallery is forgotten. Home shows each as a card; its backup line counts `verified` entries in `backups` only, and is shown only once a backup destination is set up.

## Create, in order

1. The client's folder inside the Finals Clients folder, if it is not there yet (only this one level, only when the Clients folder exists).
2. `<Photoshoot>/` and `<Photoshoot>/Finals/` (and, since alpha 62 and the Videos folder pass, the empty `Collages/` and `Videos/` beside it), then `photoshoot.json` with every backup `pending` and `folderCreated: false`, (alpha 51 also made `<Photoshoot>/Catalogue/Lightroom/` here; alpha 52 no longer does: the catalog's folder is in the RAW Workbench, below).
3. The RAW Workbench copy's folder (and its client level).
4. Alpha 51: nothing on a backup destination. (Alpha 32 to 50 made each reachable destination's photoshoot folder, `Originals/` and client level here.) The BackupJob makes the photoshoot's own folder and `Originals/` the first time it runs (below), and never the persona or client folder above them.
5. Since FIN3 ("Whole folder, stop auto") nothing more: no gallery is made or linked, and the new photoshoot's screen opens (Create and Add opens Add from a Card or Folder over it). Until FIN3 the `Finals/` folder was added as a gallery here.

## Send finals to gallery (FIN3)

A primary button in the Finals view's header, beside Send Finals to Vault… (the info column's Mark Complete send, the same action and question), both in the slot the ingest button holds elsewhere (BATCH2, 2026-12-19). In the Finals view the count reads "N exported as finals" (every file in the Finals folder is final), and the action bar's Select as Final, Deselect as Final, Reject and Un-reject are hidden (slots kept). By stage (`StageHeader`): Ingest hides the Show tabs; Cull shows them, puts Launch Decision Mode in the primary slot and drops the Lightroom catalog, Show in Finder and Clean Up RAW Workbench icons. The Send finals to gallery button is dimmed with its reason when the Finals folder holds no finals or for an example photoshoot. A gallery is always the photoshoot's **whole** Finals folder: `gallery.json` has no include list and ADR 0008 forbids copying files, so there are no per-photo ticks. It opens a confirm sheet naming the photoshoot, how many finals, and whether it will make a new linked gallery or open the one already linked; the orange button confirms, Cancel writes nothing. Confirmed, with no linked gallery listed, it adds the Finals folder's link to `galleries` in `photoshoot.json` (`PhotoshootRecord.linkGallery`, every other key and entry kept) and adds the folder as a gallery the usual way (`Library.makeGallery`, shared with Add an existing photoshoot: `gallery.json` written as for any gallery, with the photoshoot's name, type, persona and client; a `gallery.json` already there is kept as it is), then opens it. With one listed, nothing is written and it opens. Nothing in Finals is copied, moved or changed. Code: `Library.sendFinalsToGallery`, `LightTable/Model/FinalsGallery.swift`, `LightTable/Views/FinalsGallerySheet.swift`; tests `FinalsGalleryTests`. The header's Open Linked Gallery shows only when a link is there.

Each folder is made without intermediates and never over one already there. Create stops at the first failure with a plain message naming what was already made, and leaves it.

## Add an existing photoshoot (alpha 40)

For photoshoots made before LightTable, one at a time. Home's photoshoots side has a button beside New Photoshoot (a folder with a plus, icon only; also File › Add an Existing Photoshoot…). Its sheet asks for **one folder**, chosen with the folder picker (nothing else is listed or scanned), which becomes the photoshoot's folder where it is. Then: the name (the folder's name by default; it is the record's `name` only, the folder is never renamed), the kind, the persona, an optional client, and three optional choices: the **Originals** folder (anywhere, read in place, recorded as `photoDumpPath`; None allowed), the **Finals** folder (the folder itself or any folder inside it, whatever its name; a folder named `Finals` directly inside is offered first; None allowed), and **Add Finals as a gallery**.

Before anything is written the sheet lists, as absolute paths in a fixed-size area, exactly what **Add Photoshoot** will write: `photoshoot.json` in the chosen folder, and `gallery.json` in the Finals folder only when it is added as a gallery and has none. A `gallery.json` already there is kept as it is (the sheet says so, and, when that file names no persona, that the gallery therefore lists under Unassigned) and the gallery is listed with it: Add never rewrites it, not even to give it the persona (no-overwrite B). Nothing else is written: `picks.json`, `originals.json` and `previews/` come later, as for any photoshoot. Add is the only way anything is written; choosing folders writes nothing.

It never moves, renames or copies a file and makes no folder. It refuses, with one sentence and nothing written: a folder that already has `photoshoot.json`; a name a folder can't take (alpha 39's rules); an Originals or Finals folder that is not there; a Finals folder outside the chosen folder; Originals and Finals inside one another (the grids list one level down, so finals would show as originals, and could be flagged for deletion). The record is written with `backups: []` (none recorded), `notes` empty and `content` null, and the folder is remembered (`photoshootBookmarks`) like one Create made; the photoshoot's screen opens.

**Files already in the folder** are read as they are: a `picks.json` or `originals.json` (and its previews) from earlier, even one whose `photoshoot` id is another, works at once; adding never writes them. The record gets a new id, and each of those files takes it at its own next write (a pick or flag, or Add from a Card or Folder), keeping its picks, flags and unknown keys. Nothing reads that id to match files, so a different one breaks nothing in the meantime.

## The photoshoot's screen and its Originals (alpha 35)

A photoshoot card on Home opens the photoshoot's own screen: its name, persona, kind and client, the grey backup fact once a backup destination is set up, its galleries (each opens), and a grid of its originals. The originals shown are the image files (camera raw files included; video, text and hidden files left out) in the one folder the record names in `photoDumpPath`, the RAW Workbench copy Create made, and since alpha 36 in the folders directly inside it (ingest's capture-date folders), sorted by their path there. Nothing deeper, beside it or anywhere else is listed or read. Each tile is drawn from the original's preview when there is one (below; since alpha 49 from the cache, never from the original); a file nothing can decode says "No preview". If the folder is empty, unreachable or not recorded, the screen says so in one plain grey sentence. Code: `LightTable/Model/Picks.swift` (`Originals`), `LightTable/Views/PhotoshootView.swift`.

### Checking files and acting on them (alpha 41)

One selection, the **checked** files, replaces alpha 35's highlight, the tile's own pick check and the info panel's flag checkbox. A click on a tile checks it or unchecks it (a white tick on an accent circle at its top right, an accent border and tint; nothing else on the screen looks like it); ⇧-click checks every tile shown from the last one clicked; ⌘A or **Select All** checks every tile shown, under the filter; **Clear** or Esc unchecks them all. The checked files stay checked through a change of filter or sort (the bar then says how many are hidden by the filter), lose any file that has gone when the folder is read again, and are cleared on switching Originals | Finals and on leaving the photoshoot. They are never saved.

One **action bar**, always in the same place under the filter row (disabled when nothing is checked, never appearing or vanishing), says what is checked and holds Select All, Clear and four actions, each in a fixed-width slot: **Select for Editing** and **Remove from Editing** (on Finals **Select as Final** and **Deselect as Final**), **Reject** and **Un-reject** (disabled on Finals, Rejected is for originals; called Flag for Deletion and Unflag before REJ-1). Each acts on exactly the checked files and names their count in its help; it is enabled only when it would change something. The keys do the same: **P** selects, **U** removes, **X** rejects (originals only), on the checked files, or with none checked on the tile under the pointer (alpha 36). A tile's right-click menu holds the same four actions, on every checked file when the tile clicked is checked, else on that tile alone (alpha 37's rule).

Picks and flags are data, not selection: a tile shows them as small grey marks at its top left, a pencil for Selected for editing, a star for Selected as final, a trash can for Rejected (and the tile dimmed; since REJ-2 a Rejected tile shows only under the Rejected filter). The filter is as before. The info panel to the right of the grid always holds its column (so the grid never narrows) and describes the last tile clicked, read only: name, path, size, capture time, camera, and its marks; with nothing clicked it says how to check one. Code: `CheckedSet` and `CheckedAction` in `LightTable/Model/Picks.swift`, `Library.apply`.

## picks.json (alpha 35)

Picks are kept beside `photoshoot.json`, in a sibling `picks.json`, because `photoshoot.json` names no photo (above). It is written only when a pick is made or removed, by the same coordinated replace, re-read inside the write so keys and stages this version does not know survive. Readable without LightTable:

```json
{
  "photoshoot": "<photoshoot.json's id>",
  "stages": {
    "editing": {
      "files": {
        "IMG_0142.CR3": { "selected": "2026-11-15T12:00:00Z" }
      },
      "folder": "<the Originals folder the names are in, absolute>",
      "label": "Selected for editing",
      "updated": "2026-11-15T12:00:00Z"
    }
  },
  "version": 1
}
```

| Key | Value |
|---|---|
| `version` | `1` |
| `photoshoot` | The photoshoot's `id`. |
| `stages` | One object per stage, by key. Stage 1 is `editing`: the originals selected as worth editing. Stage 2 (alpha 39) is `finals`, label "Selected as final": files in the photoshoot's Finals folder chosen as finals, the ones galleries can be made from. Each stage is its own key, so stage 1 never needed migrating; stages this version does not know are kept. |
| `stages.<stage>.files` | Keyed by the file's path in the stage's folder: for `editing` the RAW Workbench copy (alpha 36: `2026-11-15/IMG_0142.CR3` for one in a capture-date folder; for a file directly in it, its file name, as alpha 35 wrote), for `finals` the Finals folder (`Rooftops-01.jpg`, or `<subfolder>/<name>` one level down). Each with `selected`, when it was first picked (ISO 8601; picking again keeps the first time). Unpicking removes the key. A pick whose file has gone is kept, not counted, and shown as missing under the stage's own filter (Selected for editing, or Selected as final), not under All (alpha 39); no write ever drops it. |
| `stages.<stage>.folder` | The folder the names refer to, when last written: the RAW Workbench copy for `editing`, the Finals folder for `finals`. |
| `stages.<stage>.label` | The stage's name as the app shows it. |
| `stages.<stage>.updated` | The last change to that stage. |

A pick never copies, moves, renames or changes a file, and `gallery.json` and `photoshoot.json` are not touched by it. A finals pick does not add a photo to a gallery or change what a gallery shows; assigning finals to galleries is a later slice. The example photoshoots' picks are kept in memory only.

### Finals on the photoshoot's screen (alpha 39)

The section under the photoshoot's header starts with a switch, **Originals | Finals**, always in the same place whatever either side holds. Originals is as before. Finals lists the image files in the folder the record names in `finalsPath` (the photoshoot's own `Finals/`) and in the folders directly inside it, by the same rule and in the same grid; `gallery.json`, deeper folders, hidden and non-image files are not listed. An empty, unreachable or unrecorded Finals folder is one grey sentence. Picking works as on Originals (checked files and the action bar, P and U, ⌘A, Esc, the filter; alpha 41), stored under `stages.finals`. Rejecting is for originals only: under Finals its action bar buttons and menu items are shown disabled, and the Rejected filter says so in a sentence.

Each tile is drawn from a preview of the final, a lossy WebP made the same way as an original's (`Previews`, alpha 38: ImageIO decode, sRGB, quality 80, 1600 px on the long edge), at `previews/finals/<path in Finals>-<first 12 hex of SHA-256 of its size and modification time>.webp` beside `photoshoot.json` (alpha 49: in the cache, `<key>/finals/`, the same name), made off the main thread when the Finals side opens for any final that has none. A final exported again (new size or date) gets a new preview; the old one stays, as any preview is a rebuildable cache. Finals files are only ever read: no preview is written inside the Finals folder (refused in code, tested), and no Finals file is changed. Code: `FinalsPreviews` in `LightTable/Model/Ingest.swift`, `PhotoshootSide` in `LightTable/Model/Picks.swift`.

### Edit in LightCraft and Export to Finals (alpha 42)

**Edit in…**, a menu in one fixed slot at the right end of the filter row (directly over the action bar's actions, which fill the bar at 960 points wide), holds **Add Selection to LightCraft** (called LightCraft until alpha 66), **Lightroom Classic** (alpha 43, below) and **Export to Finals with LightCraft…**. It acts on the checked originals that are in the RAW Workbench copy now (a missing pick has no file), and is disabled, with a tooltip saying why, when nothing is checked, on the Finals side, and for an example photoshoot. Where LightCraft and `lightcraft-cli` are, and the control port (defaults `/Applications/LightCraft.app`, `/opt/homebrew/bin/lightcraft-cli`, 7980), are the last section of Settings › Photoshoots, kept in `places.json` as `lightCraft`.

- **Never over Lightroom's sidecars** (alpha 66): when any XMP in the photoshoot's RAW Workbench folder or the folders directly in it was not written by LightCraft (any `crs:` property, no `lc:` properties, unreadable, or a folder that can't be listed), nothing is run and one line says "Lightroom has already edited some of these (<file>.xmp). Adding them to LightCraft could overwrite those edits, so nothing was added." No override yet.
- **One LightCraft library per photoshoot**, `<Photoshoot>/LightCraft Library/` beside `photoshoot.json`, made by LightCraft itself the first time. LightTable never writes inside it; LightCraft keeps its `catalog.snap`, journal and `thumbs/` preview cache there.
- **LightCraft closed**: LightTable runs `lightcraft-cli run --library <library> library.xmpPreferences autoWrite=true naming=stem` (headless; makes the library the first time and turns on automatic stem-named XMP writing, saved with the library), then `open -a <LightCraft> --args --library <library> --no-demo --control <port> <the originals>`. LightCraft adds the files where they are (nothing is copied), and every edit then leaves `<stem>.xmp` beside its original in the RAW Workbench copy.
- **LightCraft open**: LightTable asks over the port which library it has open (`lightcraft-cli run --connect 127.0.0.1:<port> library.info`). If it is this photoshoot's, it turns XMP writing on again and adds the files there (`library.import`, `mode=add`). If the port does not answer (LightCraft was opened another way) or another library is open, an alert says so and asks to quit LightCraft and try again. LightTable never quits, restarts or force-quits LightCraft.
- **Export to Finals** opens a fixed-size sheet that starts at once: for each checked original in turn, one process at a time, `lightcraft-cli render <original> -o <Finals>/.<stem>-lighttable-<8 hex>.jpg --quality 100 --opt colorSpace=srgb --opt bitDepth=8 --opt sharpen=none --opt metadata=all` (always from the original itself, full size, no `--size`; quality 100 since alpha 45, `LightCraft.jpegQuality`; since alpha 44 never `--settings`: the render reads the sidecar beside the original itself, `<stem>.xmp` then `<name>.xmp`, LightCraft's `lc:settings` first, else Adobe `crs:` settings). A sidecar that is there but can't be read (not XMP, `lc:settings` not valid) fails that photo with the reason and nothing is run for it, since LightCraft alone would quietly export it unedited; since alpha 45 a sidecar that is readable but holds no develop settings is not a failure: the photo is exported unedited with a note ("IMG_0001.JPG: no edits in IMG_0001.xmp, exported unedited"). **A raw wins** (alpha 45): when a raw (CR2, CR3, CRW, NEF, NRW, ARW, SRF, SR2, RAF, ORF, RW2, PEF, DNG, any case) and a non-raw with the same stem in the same folder are both checked, the raw makes `<stem>.jpg` and the other is skipped with a note ("IMG_1.JPG skipped: IMG_1.CR2 makes the final"). Then the hidden file is given the name `<Finals>/<stem>.jpg` (`renamex_np` with RENAME_EXCL). Nothing is ever replaced: where that name is taken, the new final gets the next free `<stem>-2.jpg`, `-3`, ..., exactly as the embedded exporter numbers (`ExportWriteGuard.publish`), with a note ("IMG_1.CR2 was exported as IMG_1-2.jpg: IMG_1.jpg was taken"), and a numbered final is not recorded in finals.json. A failed render leaves any final there as it was and deletes only its own hidden file. The count goes up as each finishes; Stop ends the run after the file in hand; the sheet then says "Exported N", adding ", M noted" and ", K failed" only when not zero, with each note, then each failure's file and reason ("Stopped. …, K not started" after Stop). Nothing is written anywhere but the photoshoot's recorded Finals folder: a final whose name is a link, a folder, or leads outside it is refused, two checked originals that would still make the same final (two raws, two non-raws, or one name in two capture-date folders) are refused for the second, and with no Finals folder (unrecorded or not there) nothing is written. The `.xmp` is never copied into Finals.
- **Back on Finals**, the folder is read again whenever the side is opened, and a final's preview is keyed by its size and modification time (alpha 39), so a re-exported final gets a new preview.

Code: `LightTable/Model/LightCraft.swift` (`LightCraft`, `FinalsExport`, `EditIn`), `LightTable/Views/ExportToFinalsSheet.swift`.

### Edit in Lightroom Classic (alpha 43)

**Edit in… › Lightroom Classic** follows the same rules (checked originals in the RAW Workbench copy, Originals only, not the examples). It writes a hand-off and starts Lightroom Classic or brings it forward with `open -a <app>` (no files; the app by name, default "Adobe Lightroom Classic", or by path: Settings › Photoshoots, **Edit in Lightroom Classic**, kept in `places.json` as `lightCraft.lightroom`). LightTable never quits Lightroom and never reads or writes anything of Adobe's. The alert says "Sent N files to Lightroom Classic. In Lightroom: Library › Plug-in Extras › Add LightTable selection."

The hand-off is plain text, one `key=value` per line, written atomically to `<photoshoot folder>/lightroom-handoff.txt` (beside `photoshoot.json`, replaced on each send) and copied to `~/Library/Application Support/LightTable/lightroom-handoff.txt`, the one the plugin reads:

```
version=2
photoshoot=<name>
id=<record id>
collection=<name> (LightTable)
finals=<absolute Finals folder, empty if none is recorded>
catalog=<the linked Lightroom catalog's absolute path, empty if none>
file=<absolute path of a checked original>   (one per file)
```

Version 2 (alpha 45) adds `catalog=` and drops version 1's `exportQuality`, `colourSpace` and `bitDepth` lines (the plugin's export settings are its own, in `Finals.lua`); a plugin from alpha 43 refuses it and asks to be updated, and the alpha 45 plugin still reads version 1.

The LightTable plugin (`tools/lightroom/LightTable.lrdevplugin`, installed by `tools/lightroom/install-plugin.sh` with Lightroom quit) adds two items under Lightroom's Library › Plug-in Extras: **Add LightTable selection** (adds the files in place to a collection with the hand-off's name inside a top-level collection set "LightTable", both made the first time, and selects them) and **Export LightTable collection to Finals** (from the original, full-size sRGB 8-bit JPEGs at Lightroom's highest quality, no sharpening added, metadata kept, `<stem>.jpg`, into the hand-off's Finals folder only, each rendered into a hidden `.lighttable-export-…` folder inside Finals and then renamed into Finals; since no-overwrite B a file already there is never replaced: a taken name gives the new final the first free `<stem>-2.jpg`, `<stem>-3.jpg`, ..., as the app's exporter numbers, and Lightroom's own collision handling is `rename`, never `overwrite`; a raw beside its camera JPEG makes the final and the JPEG is skipped with a note; two photos that would still make one final export the first by path and refuse the other; refused if the Finals folder is not there). Alpha 45: when the photoshoot is linked to a Lightroom catalog and another catalog is open, both items do nothing and say so in one sentence; with none linked they work in whatever catalog is open. The plugin never switches catalogs and never writes the catalog file. Lightroom writes `<stem>.xmp` beside raws only with its catalog's "Automatically write changes into XMP" on, or on Cmd+S.

Code: `LightTable/Model/Lightroom.swift`, `tools/lightroom/`; decisions and, for the catalog link, the raw rule and quality,

**Any collection** (E6): the export item acts on what is selected in Lightroom's Collections panel. The hand-off collection selected, or no collection at all (a folder, All Photographs), exports the hand-off collection exactly as above. Any other collection opens a folder picker every time, on the hand-off's Finals folder (no starting folder when none is there or nothing was sent); that collection is exported into the folder chosen with exactly the same JPEG settings, `<stem>.jpg` naming, no-overwrite numbering, raw-wins and clash rules and hidden staging folder; Cancel exports nothing. A smart collection, a collection set or several collections selected is refused in one sentence, nothing exported. The catalog rule is unchanged: with a linked catalog that is not open, nothing is exported for any collection. Code: `Finals.source` in `Finals.lua`.

Alpha 46 adds `catalogNFD=<the same path, Unicode-decomposed>` after `catalog=` (which is now written composed, NFC), still version 2: the plugin's Lua cannot normalise Unicode and matches the open catalog against either form. An alpha 45 plugin ignores the extra line.

### finals.json and Update finals (alpha 46)

`finals.json`, beside `photoshoot.json` and `picks.json`, records each final LightTable exports (Export to Finals with LightCraft, and Update finals), by the same coordinated, atomic replace that keeps keys it does not know, in the file and in each entry. A file from a newer LightTable (`version` above 1) is read as recording nothing and never rewritten; one that can't be read is never rewritten either.

```json
{
  "version": 1,
  "photoshoot": "<record id>",
  "finals": {
    "IMG_1.jpg": {
      "original": "2026-11-14/IMG_1.CR2", "originalSize": 25412345, "originalModified": 1763290000.25,
      "sidecar": "2026-11-14/IMG_1.xmp", "sidecarSize": 4825, "sidecarModified": 1763290100.5,
      "edits": "lightcraft", "exported": "2026-11-16T09:00:00Z", "engine": "lightcraft-cli",
      "finalSize": 9123456, "finalModified": 1763290200.125, "source": "lighttable"
    }
  }
}
```

Paths are relative to the RAW Workbench copy (as in `picks.json`), times are seconds since 1970 with their fraction, `sidecar` and its two numbers are `null` when there is none, `edits` is `lightcraft`, `lightroom` or `none` (the sidecar read by LightCraft's rule: `lc:settings` first, else Adobe `crs:` adjustments), and `source` is `lighttable` or `unknown` (a final Update finals found that LightTable did not make; recorded once, never touched).

Each final directly in Finals is **current** (LightTable made it, the final is as written, and the original and its sidecar are unchanged in size and time, the sidecar the same one), **stale** (LightTable made it and the original or its edits changed since, a sidecar appeared or went; or, for a final LightTable did not make, its original or sidecar is newer than it), or **unknown** (not made by LightTable and nothing newer, or no original found). A final LightTable did not make is matched to its original by stem, a raw first.

A stale final shows one mark, two circling arrows, last in the tile's mark row (an overlay, so nothing moves), on the Finals tile and on the original that makes it. **Update finals**, one button in a fixed 92-point slot just left of Edit in…, on both sides, disabled when nothing is out of date (and for the examples), acts on the checked files' finals, or on every final when nothing is checked. It opens the Export to Finals sheet: stale finals LightTable made, with LightCraft or no edits, are exported again exactly as Export to Finals does (from the original, quality 100), except that the old final is first kept beside it as `<name>.bak` (a second name for the same file, a hard link, made with `link`, which never takes a name already there, so the first free `.bak2`, `.bak3`, ... is used and an earlier one is never replaced), then the new final changes places with the old one in one step (`renamex_np` RENAME_SWAP), so the final's name is never empty, and a final is refused when that can't be made or when finals.json has no recorded stamp for it; finals whose edits are Lightroom's get one note ("N finals made in Lightroom are out of date: in Lightroom choose Library › Plug-in Extras › Export LightTable collection to Finals"); stale finals LightTable did not make are left as they are, each with a note. With nothing to do it says "Every final is up to date." Code: `LightTable/Model/FinalsSync.swift`, `FinalsExport.update` in `LightCraft.swift`.

Alpha 47: a final recorded by **Adopt existing finals…** (Photoshoot Settings) also has `"adopted": "<ISO 8601>"` and `"engine": "adopted"`, with `source: "lighttable"`; one that was already older than its original or edits is recorded with `originalSize: -1` so it reads as stale. The key is written only for adopted finals, so a record from alpha 46 keeps its shape.

### The finals watcher and matching (alpha 61)

While a photoshoot's screen is open and it is not archived, LightTable looks at its Finals folder every two seconds, off the main thread, by the names, sizes and times of the images the Finals side lists; once a change has held for one more look (so a final still being written is waited on), it reads both sides again as on switching Originals | Finals. Each final directly in Finals is matched to its original by FinalsSync's rule (its finals.json record; else the same path less its extension; else the same stem, any case, in one folder, a raw first), and, new in alpha 61, when two capture-date folders share the stem, by the capture time to the second that the final and exactly one folder's originals share. The findings are kept in finals.json:

```json
"matching": {
  "matched": { "IMG_1.jpg": "2026-11-14/IMG_1.CR2" },
  "finalsWithoutOriginal": ["Stray.jpg"],
  "originalsWithoutFinal": ["2026-11-14/IMG_3.CR2"],
  "updated": "2026-11-18T10:00:00Z"
}
```

found afresh only when the Finals folder can be read and the RAW Workbench copy has originals in it, written only when they change, and shown "As last found" otherwise (a drive offline, the RAW Workbench cleaned up). A raw and its camera JPEG are one photo: both are without a final, or neither. Nothing in Finals, the RAW Workbench or any sidecar is written. Code: `LightTable/Model/FinalsMatch.swift`.

### Simplified, with Lightroom's export names and Collages (alpha 62)

Alpha 62 kept the watcher and the record and changed what is shown and how names match:

- **Lightroom's export names.** After the record, the same path and the same stem, a final also matches when an original's stem is a whole token of the final's stem: a space, underscore, hyphen or either end on both sides, any case, the longest such stem winning (`Nova Nights 5DM39758.jpeg`, `Nova Nights 5DM39758-Edit.jpeg` and `5DM39758-2.jpeg` all match `5DM39758.CR2`; `IMG_1` is never found inside `IMG_10`). Two different stems of that length in one name (`IMG_0001 IMG_0002.jpg`) give no match. Then the alpha 61 folder and capture-time rules apply as before.
- **On screen.** The info column block has three fixed lines: `N originals, M exported` (by photo), `K finals could not be matched to an original` (blank when none, never removed), and the state. The Show filter's fourth segment is **Not exported yet** (originals with no final; on Finals it says it is for originals only); Select All then checks exactly those. An original's details say `Exported: <final>` or `Not exported yet`.
- **Layered masters.** A PSD or PSB in Finals is not a final: matching leaves it out (neither matched nor unmatched).
- **Collages.** New Photoshoot makes an empty `Collages` folder beside `Finals` in the photoshoot's folder, for diptychs, composites and anything else that is not one final of one original (any file type). The Finals side shows its files (and one level down, not `gallery.json`) under the grid as tiles like the videos' (a preview from the app's thumbnail cache, never beside the files; a click selects one and the info panel gives its name, format, pixel size and size; a double-click opens it large, read only: no picks, stars, flags, export, edit or delete; a file that is not an image, not downloaded or too large, over 400 MB or 100 megapixels, shows a placeholder and is never read); they are never matched, counted or shown as unmatched. The watcher looks at it too (one more listing per look, no file opened). An existing photoshoot gets the folder when its screen opens (since V2, 2026-11-25; the Create Collages Folder button is gone), only when its folder holds its photoshoot.json, Finals is a real folder inside it (never the photoshoot's own folder), nothing is at that name, and the originals are not relinked or read from the photoshoot's folder; where a guard blocks it the section stays and says nothing. Nothing in Collages is ever written, moved, renamed or deleted, except (since COL-M2) LightTable's own new collage JPEGs and their `.collage.json` recipes, written under the same guards.

### Videos folders (2026-11-24)

Two, with two jobs:

- **Card clips**: `<RAW Workbench copy>/Videos/<name>`, made by the first clip's copy. Recorded in originals.json (`Videos/<name>`) like every original, backed up to `Originals/Videos/`, checked by Clean Up and never trashed. Before copying, a clip is looked for in its old day folder and in the photoshoot's own Videos folder, so it is never copied twice.
- **Finished videos**: `<photoshoot folder>/Videos/`, beside Finals and Collages. New Photoshoot makes it; an existing photoshoot gets it when its screen first opens (never over a file, folder or link of that name, never where Finals or the originals are the photoshoot folder itself, never for an example or archived one). The user adds videos in Finder; Make Reel (REEL-1, 2026-12-23) writes its own new files there and touches nothing else. At photoshoot open and at the start of each backup, a read-only look registers each video file (any depth, any case; hidden files, links and other files left out; files iCloud has not downloaded waited for) that videos.json lacks with that size and time: hashed once, one row in originals.json's shape. The BackupJob copies each to `<destination photoshoot>/Videos/<path>`, checked against that checksum like an original. Nothing there is shown, listed, previewed, picked, matched, moved, renamed or deleted; the Finals side has one line, "Videos", with Show in Finder.

### Flags for deletion (alpha 37)

Flags for the next Batch delete run are kept in the same `picks.json`, under `flags` beside `stages`, by the same coordinated replace (re-read inside the write, so stages, other kinds of flag and keys this version does not know survive; a picks write keeps the flags the same way):

```json
  "flags": {
    "deletion": {
      "files": {
        "2026-11-14/IMG_0007.CR3": { "flagged": "2026-11-15T16:00:00Z" }
      },
      "folder": "<the RAW Workbench copy, absolute>",
      "label": "Flagged for deletion",
      "updated": "2026-11-15T16:00:00Z"
    }
  },
```

Keyed exactly as picks are (the path in the RAW Workbench copy). Flags and picks are independent: an original can be both. Unflagging removes the key. A flag whose file has gone stays, and shows as missing on the photoshoot's screen and in the run's list. Flagging moves, changes or deletes nothing; `gallery.json`, `photoshoot.json` and every original stay byte for byte the same (tested). The example photoshoots' flags are in memory only.

### Quality stars and content flags (alpha 57)

In the same `picks.json`, under `photos`, one map per side (`originals`, `finals`) by the same keys: `{"rating": 1 to 5, "content": ["nudity", "sexual", "explicit"]}`, each absent when not set. Stars are the image's quality; content flags are internal only (no flag is safe for work) and match PhotoBomb's ratings and Bluesky's self-labels. Set with the 0 to 5 keys and a tile's right-click menu; filtered at the right of the Originals | Finals row. Detail:

## Batch delete (alpha 37)

On a photoshoot's screen, originals are rejected (stored as `flags.deletion`) by checking them and pressing **Reject** in the action bar (or X, or the same item in a tile's right-click menu), and un-rejected by **Un-reject** (alpha 41, "Checking files and acting on them"; before, the info panel's checkbox and the menu's **Batch Delete - add to next run** did it). A Rejected tile is dimmed with a small grey trash mark and shows only under the filter's **Rejected (N)**. Code: `LightTable/Model/BatchDelete.swift`, `LightTable/Views/BatchDeleteSheet.swift`.

**Batch Delete…** on Home (the photoshoots side) opens the run's sheet. It lists, per photoshoot that LightTable knows (never an example), every flagged original in its RAW Workbench copy and the sidecars that go with it (`<stem>` or `<name>` with `.xmp`, `.aae`, `.pp3`, `.dop` or `.on1`, in the same folder) (alpha 49: no preview; previews stay in the cache and the old `previews/` folders are never touched), with a warning for any that is also selected for editing or has a final in the Finals folder with the same file stem (a stem match only, said so). Flagged files that are not there are listed as missing, with nothing to move. Each photoshoot and each file can be unticked. Nothing moves until **Move N Originals from M Photoshoots to the Trash** is pressed (no Return shortcut).

The run moves each ticked original, then its sidecars, to the macOS Trash (`FileManager.trashItem`), never removing anything outright. Every path is checked again at the moment of moving, whatever the list says, and refused when it is:

- outside that photoshoot's RAW Workbench copy (`photoDumpPath`), by its path and again by its real path (so `..` in a key, or a folder that is a link, cannot lead out);
- a symbolic link (never followed), or not a plain file;
- in a folder named `DCIM` (a card), on a removable volume, or inside any backup destination in settings or any backup folder the photoshoot records (Backup Drive included).

Nothing is ever made writable to move it: the read-only copies (0444) go to the Trash as they are, since moving needs only their folder to be writable. A refused or failed file is listed with its reason and the run goes on. Afterwards the summary says "Moved N files to the Trash", with the sidecars and any failures; the flags of the files moved are cleared, and their rows in `originals.json` stay, each marked `"removed": "<ISO 8601>"` (never dropped). Picks of a moved file stay and show as missing. Tests and the navigation check replace the Trash with a stand-in (`BatchDelete.trash`), and the real one refuses to work at all under the tests.

## Ingest Another Card (alpha 36; alpha 50)

Alpha 50 renamed the photoshoot's button **Ingest Another Card…** (it was Add from a Card or Folder…) and made the copy an app-level job; the rest of this section is alpha 36's, changed where marked.

The photoshoot's screen has **Ingest Another Card…**, and New Photoshoot has **Create and Add from a Card…**, which makes the photoshoot and opens its screen with the same sheet. In the sheet the user chooses a card or any folder with the folder picker (nothing else is ever listed), sees its image files (and, since the combined pass, its video clips: a film symbol and "Video" in place of a picture) grouped by day (by the files' own dates) and ticks the ones that belong to this photoshoot. A clip is copied, checked, recorded in originals.json and backed up like any original; its capture facts are not read, and since the Videos folder pass it goes in `Videos/` in the RAW Workbench copy (flat, key `Videos/<name>`) instead of a day folder (clips copied before stay in their day folders), and it gives no file-numbering warning. It is never in the grid, previewed, picked or matched with finals, and Clean Up leaves it in the RAW Workbench. Code: `LightTable/Model/Ingest.swift`, `LightTable/Views/AddOriginals.swift`.

Copy reads each ticked file once, hashing it (SHA-256) as it writes a hidden partial file (`.<name>.lighttable-partial`) into `<RAW Workbench copy>/<capture date>/`, then reads the copy back and hashes it. Only when the two match is the copy given the source's own access and modification times (to the nanosecond), made read-only (0444) and renamed to its name, by a rename that never replaces a file (alpha 50: `renamex_np` with `RENAME_EXCL`). The capture date is EXIF DateTimeOriginal, as the camera wrote it; with none, the file's own modification date.

**Alpha 50, choosing on the card** (`LightTable/Model/CardSelection.swift`; the user: no "dummy import that copies a card each time"). The sheet lists every image file of the chosen card or folder, any number of the card's folders deep, and:

- **Marks** each file originals.json already has, by the name on the card (a suffixed copy counts), the size, the modification time (to the second, as the index keeps it) and, when the row records one, the card's label, never by hashing (review fix: name and size alone marked uncompressed raw files from a second body): **Already in this photoshoot** when that copy is really there (a regular file of that size, its row not removed), **Deleted earlier** when its row is one Batch delete marked removed. Marked tiles are dimmed and start unticked; **Tick All** and **Tick This Group** leave them out; a click still ticks one on purpose. Ingest's own skips stay underneath as the backstop.
- **Ticks**: nothing is ticked to begin with. A click ticks or unticks a photo; **⇧-click** ticks every unmarked photo shown between the last one clicked and this one, and this one (the photoshoot grid's rule, alpha 41).
- **Grouping**: a fixed segmented switch at the left of the row, **By Day** (the files' own dates, newest first, as before) or **By Folder** (the card's own folders, such as `DCIM/100CANON`, in name order); each group has **Tick This Group** (it was Tick This Day).
- **Preview**: a fixed 220-point column at the right shows the last photo clicked, larger (the same thumbnail route), with its name, its folder on the card, size, capture time (EXIF, else the file's date) and its mark.
- **The footer** says how many are ticked and their total size ("12 ticked · 304 MB") in a fixed width beside Cancel and **Copy N Files**, which copies exactly those, in the order shown.

**Alpha 50, the IngestJob** (`LightTable/Model/IngestJob.swift`):

- **App-level.** The Library holds one `IngestJob` per photoshoot. Closing the sheet (its **Close** while it runs) or leaving the photoshoot's screen never stops it; opening the sheet again shows its progress, its summary, or Resume.
- **Progress by bytes**, "Copying 12.4 GB of 58.1 GB", with "about 14 min left" once it has run 3 s (from the bytes this run copied, skipped files left out of the rate), and "812 of 1,631 files · <name>". In the sheet it is one fixed-size area; on the photoshoot's screen it takes the info column's fixed 44-point status slot (alpha 49's preview slot) with **Stop**. Progress reaches the main thread at most every 0.2 s.
- **Copy first, previews after.** The copy makes no previews. Each verified file is renamed into place at once, and the screen reloads after every batch of the index, so photos are there as they are verified; once the run ends, the screen's `PreviewJob` (alpha 49) makes their previews.
- **Stop** (resumable) and **Cancel** (`IngestJob.cancel`, the run marked cancelled) are both seen between two pieces of a file (4 MB). Stop leaves the journal to **Resume**: the sheet offers it, also after a relaunch, for the same card at the same place.
- **Resume never re-reads.** A file the journal calls verified, with the same card label, size and modification time and a row in originals.json, is skipped without being opened.
- **Safety.** Before anything is read, the bytes still to copy are checked against the RAW Workbench copy's free space (`volumeAvailableCapacityForImportantUsage`); short, nothing is copied and it says how much is needed. A full disk mid-run (ENOSPC or EDQUOT) stops it cleanly: the partial file is given up, every verified file kept, and the journal left to resume ("The RAW Workbench copy's disk is full…"). A read error with the card gone, or a card gone between two files, stops it with "Card removed. Reinsert it to continue.", resumable. The read-back is opened with `F_NOCACHE` (the copy is written with it too), so verification reads the disk rather than memory; each piece is read inside an `autoreleasepool`; the index is found by name through a map, never by going through every row for each file.
- **The card is only ever read**: opened `O_RDONLY`, never written to, moved, deleted or ejected.

- **The source is only ever read.** Nothing writes to, moves or deletes anything there, and nothing offers to.
- **A mismatch** is listed as not copied, our partial file is removed, and the run goes on with the rest.
- **Adding again** skips any file whose name, size and SHA-256 match an entry in the index (even once its copy has moved off the RAW Workbench copy) or the file already at its place in the RAW Workbench copy (which is then put in the index if it was missing).
- **Re-review (alpha 50)**: an original Batch delete moved to the Trash (`removed` row) with the same name and size (and, when it is checked by hash, the same SHA-256) is skipped again, never brought back; the summary says "N skipped: you deleted these earlier" apart from "N skipped: already in this photoshoot". A row whose copy is missing from disk and not marked removed is copied again. A name free on disk whose index row is another file's (another SHA-256) is never reused: the new file takes the next suffix; with the same SHA-256 the name is reused and the row refreshed. Free space counts every file the journal has not verified and keeps 1 GB free.
- **The same name, a different file**: in another capture-date folder it is simply copied there and both are in the index (a rollover clash). Alpha 50: in the same capture-date folder (a second card with the same camera counter) it is no longer refused: it gets the first free suffix, `IMG_0142-2.CR3`, then `-3`, and its `fileNumber` comes from the name on the card. **The same name and the same SHA-256** (the card's own name or any suffixed one) is skipped as already ingested.
- **The summary** says "Copied and verified: N files.", lists what was skipped and not copied with the reason, and the numbering warnings (alpha 50: no previews, so no "no preview" list), and why it stopped. It never says the card can be formatted.
- `gallery.json` and `photoshoot.json` are not written by it.

## ingest-run.json (alpha 50)

The journal of the photoshoot's last ingest, beside `photoshoot.json`, version 1, written by the record rules (`docs/DATA-COMPATIBILITY.md`): at the start, after each originals.json batch (every 50 verified files or 5 s) and at the end, always after the index, so a row it calls verified has its index row.

```json
{
  "card": "EOS_DIGITAL",
  "files": {
    "DCIM/100CANON/IMG_0142.CR3": {
      "card": "EOS_DIGITAL", "mtime": 1781347000.25, "reason": null,
      "size": 25438112, "state": "verified", "target": "2026-11-14/IMG_0142-2.CR3"
    }
  },
  "message": null,
  "photoshoot": "<photoshoot.json's id>",
  "source": "/Volumes/EOS_DIGITAL",
  "started": "2026-11-17T10:00:00Z",
  "status": "finished",
  "updated": "2026-11-17T10:04:00Z",
  "version": 1
}
```

| Key | Value |
|---|---|
| key of `files` | The file's path on the card (relative to the chosen card or folder). |
| `state` | `planned`, `copying` (written only if a batch lands mid-file; read as planned), `verified` or `failed`. |
| `card`, `size`, `mtime` | The card's label (as `source` in originals.json), and the file's size and modification time (seconds, to the nanosecond as a double) from the card. |
| `target`, `reason` | The path in the RAW Workbench copy once verified; why a failed file failed. |
| `status` | `running` (a run that never ended: the app quit), `stopped`, `cardRemoved`, `noSpace`, `finished` or `cancelled`. The first four offer Resume. |
| `source` | Where the card was; Resume reads from it again, only when it is there with the same label. |
| `volumeUUID` | Alpha 50 review, optional: the card's volume UUID. When both runs know one and they differ, it is not the same card and nothing is skipped on the journal's word. |

## originals.json (alpha 36)

The originals index, beside `photoshoot.json`, written only by Add from a Card or Folder (every 20 files and at the end of a run; alpha 50, ingest: every 50 files or 5 s), by the same coordinated replace, re-read inside the write so keys this version does not know survive. Rebuildable by re-reading the RAW Workbench copy.

```json
{
  "originals": {
    "2026-11-14/IMG_0001.JPG": {
      "bodySerial": "032024001234",
      "captured": "2026-11-14T10:00:00.42",
      "fileNumber": 1,
      "imageUniqueID": null,
      "ingested": "2026-11-15T15:00:00Z",
      "mtime": "2026-11-14T10:00:01Z",
      "name": "IMG_0001.JPG",
      "sha256": "<64 hex>",
      "shutterCount": null,
      "size": 25412345,
      "source": "EOS_DIGITAL",
      "stem": "IMG_0001"
    }
  },
  "photoshoot": "<photoshoot.json's id>",
  "version": 1
}
```

| Key | Value |
|---|---|
| key of `originals` | The original's path in the RAW Workbench copy, the same key picks use. |
| `name`, `stem` | The file name, and without its extension. |
| `size`, `mtime` | Bytes, and the source's modification time (kept on the copy). |
| `captured` | EXIF DateTimeOriginal as the camera wrote it (its own clock, no time zone), with SubSecTimeOriginal after a dot; `null` when the file has none. |
| `bodySerial` | EXIF BodySerialNumber, else the camera's serial from ExifAux; `null` if neither. |
| `imageUniqueID` | EXIF ImageUniqueID, or `null`. |
| `fileNumber` | The last four digits of the stem, for any `<prefix><4 digits>` (IMG_0142, 5DM02203), or `null`. |
| `shutterCount` | ExifAux ImageNumber when the camera writes one, or `null`. |
| `sha256` | Of the source as read, equal to the copy's. |
| `ingested` | When it was copied and verified. |
| `source` | The card's volume name when a whole card was chosen, else the chosen folder's name. |
| `removed` | Alpha 37: when a Batch delete run moved this original to the Trash; absent otherwise. The row is kept. |

**Numbering warning**: per camera body (`bodySerial`, with files that have none counted together), the highest `fileNumber` in the index, at 9000, 9500 and 9900, in the summary of the run. It says the number and suggests changing the file prefix or resetting numbering in the camera. Not yet on Home.

## Previews: the cache on this Mac (alpha 49)

Every preview, of an original or a final, is a lossy WebP at quality 80, 1600 px on its long edge (alpha 38), kept only in LightTable's own cache on this Mac:

```
~/Library/Application Support/LightTable/Previews/<key>/manifest.json
~/Library/Application Support/LightTable/Previews/<key>/originals/<path in the RAW Workbench copy>-<12 hex>.webp
~/Library/Application Support/LightTable/Previews/<key>/finals/<path in Finals>-<12 hex>.webp
```

- **Never in iCloud.** Nothing is written in a photoshoot's folder but its records (`photoshoot.json`, `picks.json`, `originals.json`, `finals.json`, `Finals/gallery.json`, `lightroom-handoff.txt`, since alpha 50 `ingest-run.json`, and since the Videos folder pass `videos.json`); `Previews.write` refuses any target outside the cache, and a test runs Add from a Card or Folder, the screen's previews on both sides and Batch Delete on a photoshoot and finds nothing else there.
- **`<key>`** is the record's `id`. A record with no usable id (hand-written, empty, or with characters other than letters, digits, `-`, `_` and `.`) is `path-<16 hex of SHA-256 of its standardized folder path>`. If `<id>/manifest.json` already belongs to another RAW Workbench copy (two folders with the same id, say a copied photoshoot folder), this one is `<id>-<8 hex of its folder path>`. Renaming or moving the photoshoot's folder keeps its cache. No key is added to `photoshoot.json`.
- **`<12 hex>`** is the first 12 of SHA-256 of "size mtime", read while the folder is listed, so a changed file gets a new preview and no original is ever hashed (the 1,631 CR2s over SMB were the reason). The old preview stays, unused, until Clear Previews.
- **Decoding:** the camera's embedded JPEG first (`PreviewCache.image`), scaled to 1600; the file is developed only when it has none, or the one it has is smaller than the preview needs (1600 px, or the image itself if smaller). Then sRGB and libwebp, as alpha 38.
- **When it is made:** (in alpha 49 also by Add from a Card or Folder's preview phase; since alpha 50 never by the copy, only by the screen, once an ingest ends) when a photoshoot's screen opens, for each file of the side shown with none yet: `PreviewJob`, off the main thread, 3 at a time when the folder is on a network volume, half the cores when it is on this Mac, the tiles on screen first, then in path order. Its progress, "Making previews 212 of 1,631 · Stop", is in a fixed slot at the foot of the info column (asserted not to move by `--check-navigation`). It stops when the side or the screen changes, or with Stop, between two files; the rest are made the next time. Starting it again while it runs adds only work it does not have. A tile shows a plain placeholder until its preview is made, "No preview" when none can be, and is never drawn from the full-size original (the examples excepted).
- **Seeding from the old `previews/` folders** (alpha 36 to 48 kept them in the photoshoot's folder): for a file with no preview in the cache, an old one for that very file (an original's by its `originals.json` row, matching size; a final's by the same name rule) is **copied** byte for byte into the cache, a JPEG staying `.jpg`. One iCloud has not downloaded is never copied (that would download it); the preview is made from the file instead. The old folders are never written, moved or deleted by LightTable.
- **`manifest.json`** (version 1, LightTable's own cache, written by the record rules: `docs/DATA-COMPATIBILITY.md`) keeps the photoshoot's id, folder, `photoDumpPath` and `finalsPath`, and per side each file's `size`, `mtime` and `preview` (relative to that side's folder, or null). Each listing replaces that side's rows (a file gone from the folder leaves it); previews made since are added in batches.
- **Offline.** When a side's folder can't be reached (an SMB share such as Backup Drive not mounted), the grid is built from the manifest: the cached previews, each tile with a warning mark whose tooltip says "The drive with the originals is offline, preview only", and "Originals offline" in the info column's slot. Picks, flags and Use as Featured Image keep working. Edit in…, Delete, Update finals and Add from a Card or Folder are dimmed with the same tooltip. Home's card (the featured image) uses the manifest the same way.
- **One cache per tile.** Thumbnails (alpha 2's 720 px JPEG cache in `~/Library/Caches/LightTable/Thumbnails`) is not written for a file inside the preview cache: the WebP is decoded into memory only. Galleries still use Thumbnails.
- **Settings › Photoshoots › Previews** shows the cache's file count, size and folder, and **Clear Previews…** (asks first) removes only regular files whose real path is inside the cache's real root; a link is never followed or removed and is listed as left; nothing in Photography, Finals, the originals or iCloud is touched.

Code: `LightTable/Model/PreviewCache.swift` (`PreviewCache`, `PreviewManifest`, `PreviewJob`), `Previews` in `Ingest.swift`.

## Before alpha 49: previews/ (alpha 36, WebP since alpha 38)

History. Alpha 36 to 48 wrote previews into `previews/` beside `photoshoot.json`, which put them in iCloud Drive; alpha 49 only copies from them. The rest of this section describes that layout.


A preview of every original, made by the same run once every copy is verified (a second phase with its own progress, so a slow raw decode never holds up a copy) and, for any indexed original still without one (the run was stopped, or the file was put in by hand and then added), when the photoshoot's screen opens: a lossy WebP at quality 80, 1600 px on its long edge, at `previews/<capture date>/<file name>-<first 12 hex of its SHA-256>.webp` beside `photoshoot.json`, so it stays with the photoshoot when the originals move. Decoded by the system (ImageIO) first (camera raw files included), then from the JPEG the camera embedded; drawn into sRGB and encoded by the bundled libwebp (`vendor/libwebp/`), since the system reads WebP but cannot write it. A file neither can read gets none, is still copied, and shows "No preview". The photoshoot's grid, and so its Selected for editing view, draws each original from its preview first. A rebuildable cache: deleting `previews/` loses nothing, and they are made again. The photoshoot's folder is usually in iCloud Drive, so the previews take space there: about half or less of the 0.3 to 0.6 MB the alpha 36 JPEGs took (a measurement on realistic test images found 48 to 64% smaller).

A preview made before alpha 38 is a JPEG of the same name ending `.jpg` (about 1600 px, JPEG quality 0.85). It is still read: the grid looks for the `.webp` first, then the `.jpg`, and an original that has either is not given another. Nothing converts or deletes the old ones; Batch Delete takes whichever the original has. Code: `Previews` in `LightTable/Model/Ingest.swift`.

## Backup (alpha 51)

The BackupJob copies a photoshoot's originals from its **RAW Workbench copy** (never from a card) to each backup destination that is switched on. Each destination has a switch, **off by default** (a destination from an earlier places.json reads as off), in Settings › Photoshoots and in the photoshoot's Settings › Backup card; while every destination is off nothing runs. It starts with **Back Up Now** (the Backup card) and, only while a destination is on, by itself when an ingest runs to its end. One job per destination: a second photoshoot asking meanwhile waits and starts when the first is done. Code: `LightTable/Model/Backup.swift`.

- **Where**: `<destination root>/<persona folder>/<Photoshoot>/Originals/`, or `<root>/<persona folder>/<client>/<Photoshoot>/Originals/` for a client's (the user's layout; a destination's `clientsFolder` is kept readable but unused since the review). `<Photoshoot>` is the photoshoot folder's name. A client photoshoot whose client record can't be found is refused. A same-named folder already there is used only when it is this photoshoot's own backup (backups.json, or `backups[].path` with `folderCreated`) or empty; otherwise "A folder called X already exists on Backup Drive and is not this photoshoot's backup" and nothing is made. The root, the persona folder and the client folder must already be there (the user makes them): an offline drive or a missing parent is refused in one sentence and nothing is made. Only `<Photoshoot>/` and `Originals/` (and the capture-date folders inside it) are ever made, and the first time it says so: "Made the folder <path> on Backup Drive for this photoshoot's backup." (Backup Drive is no longer the assumed backup: see the Superseded note under Clean Up RAW Workbench.)
- **What**: every original in originals.json that Batch delete has not marked removed (card clips included, under `Originals/Videos/`), and, since the Videos folder pass, every finished video in videos.json, to `<photoshoot>/Videos/` beside `Originals/` (registered first, above). No finals, no Catalogue, no records.
- **How**: alpha 50's copy (`Ingest.copy`): a unique hidden partial file opened `O_CREAT|O_EXCL|O_NOFOLLOW`, hashed while written, `fsync`, read back with `F_NOCACHE` and hashed again, both compared with the SHA-256 originals.json recorded at ingest, then times, read-only and `renamex_np(RENAME_EXCL)`. A mismatch places nothing. Free space is checked first (every file not yet verified there, plus 1 GB kept). Nothing on a destination is overwritten or deleted: a file already at the place counts only when it is the recorded bytes, otherwise that one fails and is left. Only the job's own partial file (same device and inode) is given up.
- **Resumable**: Stop (the slot or the card) ends between two pieces; a file verified at its place with the recorded SHA-256 and a regular file of the right size there is never read again. Hidden partial copies an earlier run left there are listed in the summary and never touched. A row of originals.json whose path is absolute, holds `..` or passes through a link is reported and skipped, never followed.
- **On screen**: its own fixed 16-point slot in the header (the preview progress keeps its slot): Stop, the file count and bytes while it runs; otherwise the last refusal, "waiting", or the one-time made-folder sentence for this photoshoot, kept until OK or the next run. The switch reads "Back up originals to this destination" and gates Back Up Now and the automatic start, which follows only an ingest that ended cleanly (not stopped, nothing failed, no full disk, no card removed); the header's backup fact becomes Not backed up, N of M backed up to <name>, Backed up to <name>, or <name> is offline.

## backups.json (alpha 51)

Beside originals.json, version 1, written by `JSONFile.write` (coordinated, atomic, unknown keys kept at every level, a newer or unreadable file refused): `{"version": 1, "photoshoot": <id>, "destinations": {<destination id>: {"path": <its Originals folder>, "files": {<path in the RAW Workbench copy>: {"state": "verified" | "failed", "size", "sha256", "verified": <date or null>, "reason": <text or null>}}}}, "updated"}`. Written every 50 files or 5 s and at the end, off the main thread.

## Relink Originals (alpha 51)

Once finals are exported and the originals are on Backup Drive, the photoshoot can be pointed at the backup so the RAW Workbench copy can go. Never automatic: **Relink Originals…** in Settings › Folders, and one question after Export to Finals or Update finals when every final is up to date and the photoshoot is backed up ("Finals are up to date. Link this photoshoot to the backed-up originals?", Link or Not now; not asked again that session). The sheet suggests the backed-up Originals folder, shows the current and the new path, and checks every original originals.json lists (not removed) there by relative path, size and SHA-256, off the main thread with byte progress and Stop. Every path must stay inside the chosen folder with no link on the way and must not lead back into the old RAW Workbench copy; other files there are a note, not a refusal. It shows matched, missing and different, lists the problems, and offers Relink only when every one matched. At Relink the full set of originals (paths and checksums) must still be the one checked, and a copy `photoshoot.json.before-relink-<time>.bak` is kept first (`before-undo` for an undo). Relink changes photoshoot.json only (`photoDumpPath`, shown as "Originals location", and `previousOriginals`); no file is touched anywhere and the previews cache keeps its key (the same photoshoot folder). **Relink to the Previous Location** undoes the last one. A relinked location is read in place and read-only: Delete, Batch delete, ingest and backup refuse it, and Edit in LightCraft (it writes XMP files beside the originals) in one sentence. Lightroom's own links are not changed: the sheet says once to use Find Missing Folder in Lightroom. Code: `LightTable/Model/Relink.swift`.

## The Lightroom catalog folder (alpha 51; moved to the RAW Workbench in alpha 52)

Alpha 52: the folder is `<this photoshoot's RAW Workbench folder>/Catalogue/Lightroom/`, beside the photos, made only there (never in the photoshoot's iCloud folder, never on Backup Drive) when the first ingest completes, or by Make the Catalogue Folder. The header line, Copy Path and the `.lrcat` offer all point there; an older photoshoot's `Catalogue/Lightroom` in its own folder is still read as a fallback. LightTable cannot make a `.lrcat`: the user chooses File › New Catalog once in Lightroom, and the app offers to link what it finds. XMP files stay beside their RAW in the workbench (Lightroom and LightCraft write them); the listing skips the `Catalogue` folder, and Backup, Relink, Delete and Batch delete work from originals.json and leave the XMPs and the catalog alone (Batch delete moves an original's own XMP with it, as before). A relinked photoshoot has no workbench catalog folder.

Alpha 51's text:

New Photoshoot makes `<Photoshoot>/Catalogue/Lightroom/` (only ever inside the photoshoot's own folder); an existing photoshoot gets it with **Make the Catalogue Folder** in Settings › Lightroom catalog. While no catalog is linked, the photoshoot's header has one quiet line in a fixed 16-point slot: "Create your Lightroom catalog here: <path> (in Lightroom, File › New Catalog), then link it", with Copy Path. When a `.lrcat` file is in that folder (looked for on opening the photoshoot and when LightTable comes to the front; never a watcher), it asks "Link <name>.lrcat to this photoshoot?" (Link or Not now, not asked again that session for that file), and Link uses `linkLightroomCatalog`. The folder is listed by name only; the catalog is never opened, read or written.

## The RAW Workbench (alpha 52)

The local folder each photoshoot's originals are copied into and edited from. **RAW Workbench location** (Settings › Photoshoots; places.json `rawWorkbenchLocation`), chosen with the folder picker. Since alpha 63 it is the RAW Workbench drive, `/Volumes/RAW Workbench` (local NVMe); `~/Pictures/RAW Workbench` is still offered while none is set, and a location there keeps working. It must be on this Mac: a folder in `~/Library/Mobile Documents` (iCloud Drive) or on a network volume is refused in one sentence and the old setting stays. A persona with no **RAW Workbench folder** of its own uses `<location>/<persona name>`, which Create makes (that one level) when it is not there; one set by hand is never changed. While neither is set, New Photoshoot and the persona's settings show the location row in place (Use Pictures/RAW Workbench, or Choose…). Under the import progress (the sheet and the photoshoot's fixed progress slot) one line says what it is, with a link that shows the location (or the folder above this photoshoot's) in Finder. Code: `LightTable/Model/Workbench.swift`. Alpha 63: on a drive, it counts as connected only when the drive is a real mounted drive on this Mac and (once recorded, places.json `rawWorkbenchVolumeUUID`) the same one; otherwise Create, ingest, Back Up and Clean Up are refused and nothing is made under /Volumes. Move RAW Workbench to… re-points every record that names the old location after a dry run and a confirmation, moving no file. Code: `VolumeGuard.swift`, `WorkbenchMove.swift`.

## Clean Up RAW Workbench (alpha 52)

Once the finals are out, the RAW Workbench copy can go, but only once everything is safe on Backup Drive. **Superseded (2026-11-26):** the originals are backed up to the Photography Vault, the copy on Backup Drive is always left in place unless the user says otherwise, and a RAW Workbench copy is only ever removed by a command the user chooses to run (Delete, Batch delete, Clean Up or Remove the Files Too); the wording in the app now says so. Never automatic: File › Clean Up RAW Workbench…, the button in the photoshoot's header and in Settings › Folders, or one question after Export to Finals or Update finals when Finals has files and the photoshoot still has its workbench copy ("Your finals are in. Clean up the RAW Workbench for this photoshoot?", Clean Up… or Not now; asked once a session; the relink question comes only when it is not asked). Code: `LightTable/Model/Cleanup.swift`, `CleanupSheet.swift`.

- **Refused in one sentence, nothing touched**: no destination, the first switched-on one missing, switched off or offline, Lightroom Classic running (checked by its bundle identifier, never quit: "Quit Lightroom, then try again"), the photoshoot relinked, an ingest or backup running on it, no backup of it on that destination yet, any unsafe path in originals.json (alpha 51's rules), a newer cleanup-run.json.
- **Check and Copy** (the job, off the main thread, byte progress in the sheet and the header's backup slot, Stop):
  1. Every non-removed original must be on Backup Drive at its backup path with the same size and SHA-256. backups.json's verified row is trusted only while the backup drive copy and the workbench copy still have the same size and modification time; otherwise the backup drive copy is hashed again. Any missing or different file is listed and the clean-up stops there: nothing is copied or moved. A workbench copy that is not the ingested file is left. (Backup Drive is no longer the assumed backup: see the Superseded note under Clean Up RAW Workbench.)
  2. Each `<stem>.xmp` beside an original is copied beside its backup drive copy (alpha 50's verified copy: unique partial file, read back uncached, RENAME_EXCL; never over a file). A different file already there is left with ours, and reported.
  3. The files of `Catalogue/Lightroom` (the `.lrcat`, `.lrcat-data`, `.lrdata` folders, journals and locks; Lightroom is closed) go to `<backup drive photoshoot folder>/Catalogue/Lightroom`, making only those two folders (one level at a time, in a photoshoot folder already there) and the catalog's own folders inside. Every file is hashed, previews included (stronger than asked; see the decisions). The copies keep the source's permissions, so Lightroom can open the catalog there. A link inside the folder is not followed and keeps the catalog in the workbench.
- **The one confirmation**: "Move N RAW files, X XMPs and the Lightroom catalog (Y GB) from the RAW Workbench to the Trash? Everything is verified on Backup Drive." Cancel is the default. Then only what was verified, and only while each file still has the size and modification time it had when checked, goes to the Trash (the Trash seam; never removed): XMPs, the catalog (whole or not at all), then the RAW files. Folders stay. A link to the catalog in photoshoot.json follows it to Backup Drive.
- **Review fixes (alpha 52)**: each move re-checks the destination, the backup drive copy and the workbench file first; a check expires after 10 minutes, a reload, a destination change or LightTable coming back to the front; the catalog goes whole against a fresh listing, and a link, a lock or journal file or an unreadable folder keeps it in the workbench; one XMP per stem; previews (`*.lrdata`) by size and time; nothing else (ingest, backup, Relink, Batch delete) touches the folder while a clean-up is under way; the confirmation is in the sheet with no Return shortcut. Detail:
- **After**: Relink Originals… is offered (never done), and the result says once that Lightroom shows the photos as missing until Find Missing Folder is used once per folder. A summary line stays on the photoshoot until OK.

## cleanup-run.json (alpha 52)

Beside photoshoot.json, version 1, through `JSONFile.write`: `{"version": 1, "photoshoot", "destination", "status", "files": {<path in the RAW Workbench>: {"kind": "raw" | "xmp" | "catalog", "state", "size", "sha256", "reason"}}, "updated"}`. A stopped run starts again from the check (copies already on Backup Drive are recognised by their checksum, not copied twice). (Backup Drive is no longer the assumed backup: see the Superseded note under Clean Up RAW Workbench.)
