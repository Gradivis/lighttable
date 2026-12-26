# Features in depth

What LightTable does today, area by area. Some on-screen wording is still placeholder.

## Editing RAW photos

- **The editor** opens from a photo with E. Panels for Basic (tone, white balance, presence), Tone Curve, Color Mixer, Color Grading, Detail, Lens Corrections, Transform, Effects and Calibration. Each control is a slider with a number field; double-click a name to reset it. Panels can be reordered and docked.
- **Masks** (new, experimental, not yet checked by hand on screen): linear and radial masks with their own light, colour and detail sliders, shown in red on request, in the Masks panel.
- **Crop and straighten**: aspect presets, Level, a straighten ruler and Auto straighten ([CROP-PLAN.md](CROP-PLAN.md)).
- **Before and after** with a switch, as in other editors.
- **Zoom**: Fit and 1:1, pinch or scroll to zoom at the pointer, and an optional magnifier.
- **Focus points**: where the camera focused, read from Canon and Fujifilm maker notes.
- **Autosave**: edits are saved to the RAW's XMP sidecar shortly after each change. If the sidecar changes underneath, a banner offers Keep Mine or Load Theirs.

## Presets and profiles

- **Presets** (`.lcpreset`) in a scrolling, grouped box with thumbnails and an Amount slider.
- **Import Lightroom presets** (XMP) and **LUT profiles**.
- **Profiles**: a picker over the engine's profiles, with a Profile Amount. Untouched photos start from the Color profile.
- **Calibrated camera profiles** for the Canon EOS 5D Mark III and the Fujifilm X-T2, fitted to each camera's own JPEGs, on top of LightCraft's built-in ones.
- **Shared with the iPhone**: presets live in one iCloud Drive folder that LightTable Mobile reads.

## Denoise and retouching

- **Classic denoise** from the engine, plus Remove Hot Pixels.
- **Neural Denoise** with RawForge: run once in the background into a hidden DNG beside the RAW, then blended by Amount. It covers Bayer RAWs (Light and High quality) and Fujifilm X-Trans RAFs, and the denoised file keeps the RAW's tone and white balance.
- **Heal**: engine spot heal and a neural heal brush (LaMa, on device through Core ML) ([NEURAL-PATCHES.md](NEURAL-PATCHES.md)).
- **Red eye removal**.
- **AI defringe**, with a model you supply.

AI steps are kept out of presets, because they are slow across many photos.

## Versions and history

- **Versions**: two or more named versions of one photo, each with its own edit and crop, shown in a strip; version 1 is the sidecar.
- **History**: a persistent edit history per version, kept between launches, with Reset to Original.
- **Copy and paste settings**, choosing which groups of edits to paste, to one photo or many.

## Export and print

- **Export**: JPEG, PNG, TIFF or JPEG XL; sRGB, Display P3 or Adobe RGB; full size, by longest edge, by width or height, or as a percentage. The sheet shows each photo as it will be exported, and a tick leaves one out. A name that already exists gets a number, so nothing is overwritten ([COLOUR.md](COLOUR.md)).
- **Export to Finals** writes a photoshoot's finals.
- **Print**: soft proofing against a printer profile, a print-only settings layer that never touches the main edit, and Export for Print.

![The export screen: the chosen photos, a preview, and the file, size, colour and name settings](images/export.png)

## Photoshoots

- **New Photoshoot** and **Add an Existing Photoshoot**: a record beside the Finals folder, with Originals and Finals side by side ([PHOTOSHOOT.md](PHOTOSHOOT.md)).
- **Ingest** from a card or folder, verified by checksum, into a working folder and to backup destinations ([adr/0008-ingest-copies-and-verifies.md](adr/0008-ingest-copies-and-verifies.md)).
- **Picks** in two stages (selected for editing, selected as final), quality stars, content flags, flags for deletion and a Batch Delete to the Trash.
- **Finals matched to their originals**, plus Collages, Videos and Historical Edits folders kept apart from the current finals.
- **Archive, backup and clean up**: archive a photoshoot, copy finals to a long-term backup drive, and clean up the working folder once everything is safe.
- **Categories and tags** for filtering, and one search across photoshoots, galleries, clients and tags.
- **Captions**: optional on-device captions and keywords for finals, searchable, all on your Mac.
- **Lightroom Classic**: Edit in Lightroom Classic as a hand-off, and a plugin in `tools/lightroom/`.

## Galleries, clients and customers

- **Galleries** of a photoshoot's finals (or any folder): sets from subfolders, culling, ratings, ordering and a cover.
- **Personas**: several business identities, each with its own branding and web server ([adr/0004-personas-in-the-app-galleries-name-them.md](adr/0004-personas-in-the-app-galleries-name-them.md)).
- **Visitor profiles** with their own PIN or link, a master PIN, and PINs kept in the Keychain.
- **Publishing** to your own server: web-sized WebP copies, uploaded over SSH and rsync, to a development folder or, after a confirmation, live ([CONTRACT.md](CONTRACT.md)).
- **Clients** as Finder folders, with documents (contracts, releases, consents), contracts from templates and a client page that shows all of a client's galleries ([adr/0005-clients-are-finder-folders.md](adr/0005-clients-are-finder-folders.md)).
- **Customers**: one page for clients and buyers, with categories.

## Licensing and editions

- **Licences** per photo and customer: type, dates, territory, exclusivity, fee and a link to the release, kept in one central file and following the photo by its original's hash.
- **Delivery log**: exports record what was delivered under which licence.
- **Exclusive agencies** and royalty-free placements that rule out free sites.
- **Limited editions and channels**: edition size and allocation, rights (print, digital, commercial) and a record per sales channel.

## Safety

- Photos are never moved, renamed or rewritten without an explicit action; deletion goes to the Trash.
- Every record is written by coordinated replace and keeps fields another tool added.
- Stored formats are versioned and covered by compatibility fixtures ([DATA-COMPATIBILITY.md](DATA-COMPATIBILITY.md)).
- No file reads on the main thread, and iCloud files that are not downloaded yet are waited for, never read as empty.
