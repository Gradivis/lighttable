<p align="center"><img src="LightTable/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" alt="The LightTable icon: a ring of woven light trails, teal to amber, on black"></p>

<h1 align="center">LightTable</h1>

<p align="center">Open source* RAW editing and studio tools for Mac and iPhone. Your studio, on your terms.</p>

![The LightTable editor on macOS](docs/images/editor.png)

![Status: alpha](https://img.shields.io/badge/status-alpha-e8913a) ![Needs macOS 26 on Apple silicon](https://img.shields.io/badge/macOS_26-Apple_silicon-2f8f86) ![Licence: MIT-NO-AI](https://img.shields.io/badge/licence-MIT--NO--AI-555555)

No big-tech account, no subscription and no software to rent: just the control to push light and colour as far as your photographs can go. Most editors stop at the export. LightTable follows a shoot all the way, in from the card, through the edit, out to the client and into the records you will want years from now.

LightTable is in alpha. The Mac app needs macOS 26 on Apple silicon. LightTable Mobile is a separate iPhone app in [its own repository](https://github.com/Gradivis/lighttable-mobile). It's one photographer's project, and it's still changing. Keep a backup, and try it on copies first.

Early access: [apps.libertine.live](https://apps.libertine.live).

## What works, and what doesn't yet

**Here today**: import and culling, RAW editing with presets and camera profiles, retouching, Neural Denoise, export, and records for clients and licences.

**Not there yet**:

- There is no ready-made download. For now you build it yourself, and the install guide takes you through it.
- Masks are new and experimental.
- LightTable prepares and publishes client galleries, but the web pages that show them aren't in this repository yet.

Known issue: Vivid lights can draw a hard white edge round the sun. Use Smooth for sunsets.

Known issue: lowering exposure on a photo with a blown-out sun can turn the sun light grey, with a faint outline. Bringing Highlights and Whites nearer 0 helps.

## Roadmap

These are planned. There are no dates yet.

- A ready-made download with an easy setup.
- Choosing to overwrite a file when you export.
- Export presets for stock and licensing sites.
- An export setting for Reddit.
- Backup of your edits and finals, as well as your originals.
- Sharing presets from the app.
- Your presets and originals on the iPhone.
- Blown-out suns that stay white.

## Install

You build LightTable on your own Mac, using Terminal, the app where you type an instruction and press Return.
You need a Mac with Apple silicon, macOS 26, and about 20 GB of spare disk space.
Never used Terminal or GitHub? You're welcome here, and the guide is written for you: **[Install LightTable, step by step](docs/INSTALL.md)**.

## Your first photo

1. Copy a RAW file from your camera into a new folder, so you're working on a copy.
2. In Finder, right-click the copy and choose Open With, then LightTable. It opens straight in the editor.
3. Move a slider, such as Exposure. Double-click a name to reset it.
4. Your edit saves itself to a small `.xmp` file beside the photo. The photo itself isn't changed.
5. Press Export All at the top of the window, choose a different folder, and export.

When you're ready for a whole shoot, open LightTable from Applications and choose New Photoshoot.

## From the card to the archive

A whole studio for your work, not just an editor.

### Import and cull

Ingest straight from the card with checksum verification, and keep backups as you go. Then pick in two stages, rate and flag, and every final stays matched to the RAW it came from.

![A photoshoot of light painting studies in the culling grid, with picks and star ratings](docs/images/grid.png)

- **Files, not a database**: your photos stay in ordinary Finder folders, every record is a readable file beside them and edits are XMP sidecars.

### Edit and colour

Colour is the point. LightTable is made by a photographer who works with LED and light painting, so it is built to take light and colour further, not to tame them.

- **RAW develop**: tone, white balance, presence, a tone curve, a colour mixer, colour grading, detail, HDR, lens corrections, effects, crop and straighten.
- **Highlight style**: choose how highlights behave, photo by photo. Smooth lets bright areas fade gently to white, for sunsets and daylight; Vivid lights keeps strong colours strong, for LEDs and light trails.
- **Presets**: one-click looks with an Amount slider; rename presets and families; import Lightroom presets (XMP) and LUT profiles.
- **Camera profiles**: the engine's own profiles plus calibrated profiles fitted for specific bodies.
- **Retouch**: spot heal, a neural heal brush and red eye removal.
- **Versions and history**: several named versions of a photo, each with a persistent edit history, plus before and after.
- **Copy and paste settings**: choose exactly which edits go to which photos.
- **The engine**: every develop, preview and export runs on LightCraft, an open-source RAW engine written in Rust. Pipeline stages: RAW, Colour, Tone, Denoise, Retouch, Export.

### Masks

Linear and radial masks, each with its own light, colour and detail sliders, shown in red on request. New and experimental: not yet checked by hand on screen.

![A radial mask over part of a light painting, shown in red, with its sliders in the Masks panel](docs/images/mask.png)

### Neural Denoise

For Bayer and Fujifilm X-Trans RAWs. It runs once in the background, then you blend it by Amount, and the denoised file keeps the RAW's tone and white balance. A denoised photo is exported denoised.

![Neural Denoise switched on for a night photograph of the moon](docs/images/denoise.png)

- **Classic denoise** from the engine, plus Remove Hot Pixels.

### Export and deliver

JPEG, PNG, TIFF and JPEG XL in sRGB, Display P3 or Adobe RGB, at any size; it never overwrites a file. The photos are listed beside a preview, with each one's estimated size and a tick to leave one out.

![The export screen: the chosen photos, a preview, and the file, size, colour and name settings](docs/images/export.png)

- **Galleries and clients**: client galleries with PINs and visitor profiles, client folders, documents and contracts, published to your own web server. The web pages that show the galleries are a separate project and are not in this repository yet.
- **Licensing and editions**: licences per photo and customer, a delivery log, exclusive agencies, limited editions and sales channels. Finished work stays matched to its RAW and searchable, so years later you can still find it, and know who has it.

More detail: [docs/FEATURES.md](docs/FEATURES.md).

## Public mode

Edit in a café, cull beside a client. Switch on Public mode (View, Public Mode, or Option-Command-P) and every photo you have given a content flag is blurred on screen. Photos without a content flag stay clear. It is a privacy screen for the room you are in, not a filter on your files: exports and galleries are untouched.

## LightTable Mobile

The same engine, in your pocket. LightTable Mobile is a separate iPhone app that works with the Mac one: edit, presets, shoots (in testing) and export. Import a JPEG, RAW or HEIC on the phone and edit it with the same engine as the Mac.

## Built in the open

LightTable would not exist without LightCraft, made by the ArtCraft Team and the LightCraft contributors, licensed MIT or Apache-2.0. Their engine does the hard part: turning a RAW file into a photograph. LightTable pins one version of it and builds it with patches of its own, kept in public forks ([lightcraft](https://github.com/Gradivis/lightcraft), [craft-libs](https://github.com/Gradivis/craft-libs)) and listed in [docs/UPSTREAM.md](docs/UPSTREAM.md); fixes that suit everyone are offered back upstream. We contribute back too, with bug reports, test results and fixes to LightCraft, fixes already merged.

## Getting help

Stuck, or found something broken? Write to [hello@intrepidlibertine.com](mailto:hello@intrepidlibertine.com), or open an issue here on GitHub. If you've never used GitHub, email is fine. Say what you did, what you expected and what happened instead, and which camera the photo came from.

## Contributing

We are looking for people to help. Try it with your camera, write Swift or Rust, or tell us where it gets in your way: [hello@intrepidlibertine.com](mailto:hello@intrepidlibertine.com).

## Support LightTable

We need your support to make it a success. Give any amount through Ko-fi, linked from [apps.libertine.live](https://apps.libertine.live). Donations of $50 or more get Early, Lifetime Access.

## Early access

Early access: [apps.libertine.live](https://apps.libertine.live).

Be first in when it opens, have a say in what gets built next, and hear when we need testers. Nothing on the site or in its emails is explicit: every image is safe for work or blurred. Privacy notice: [apps.libertine.live/privacy](https://apps.libertine.live/privacy). Manage your early access at [apps.libertine.live/manage](https://apps.libertine.live/manage).

Apps for artists and models whose work stays private until they say otherwise. Contact: [hello@intrepidlibertine.com](mailto:hello@intrepidlibertine.com).

## Release history

Alpha numbers count builds. Each entry gives the first recorded build that had the change.

<details>
<summary>Alphas 201 to 223</summary>

Released 18 to 25 December 2026. There were no separate 209 or 211 releases; their work went into 210 and 212.

**Finding your way around**

- **202**: stage timeline on every photoshoot, and one shared progress display for background jobs.
- **206**: separate headers for Ingest, Cull and Finals, plus a read-only Vault page.
- **208**: tidier photoshoot header, and full-screen preview fills the display.
- **212**: the timeline folds away beside the editor, and "ingest" became "import".

**Culling**

- **203 to 205**: one rule for "culled" (picked, or 3+ stars and not rejected). Picking raises a photo to 3 stars; unpicking lowers it to 2.
- **206**: Decision mode gained undo, an Undecided filter and bulk decisions.
- **212**: marks can be set or changed at any time.

**Editing**

- **205**: the Edit stage opens the first unedited photo, with a Gallery switch inside the editor.
- **213**: Quick RAW opens a RAW file from Finder straight into the editor.
- **214**: Neural Denoise keeps the RAW's colours; PNG export has a dither option; a menu item imports Lightroom presets.
- **218**: faster photo switching, slider drags, grid and photoshoot opening.
- **220**: a first Masks panel (linear and radial masks). New and experimental: not yet checked by hand on screen.
- **221**: a new default panel layout (Edit alone on the right, the other panels on the left), and full screen shows only the photo on black.
- **221**: where part of a RAW's highlights is clipped, a blue sky no longer turns cyan. The label on edited photos now reads simply "Edited".
- **223**: a Highlight style choice for each photo, Smooth or Vivid lights. Smooth is the new starting look; it also cures a hard edge round the sun that earlier alphas drew.

**Finals and export**

- **201**: renaming a photoshoot keeps its Photos sync and folders matched.
- **204**: a proper Finals view; galleries are sent only when asked.
- **208**: export remembers its last settings for each photoshoot.
- **219**: Make Reel, and saved collages can be reopened and edited.
- **221**: exports make their own Neural Denoise file, so a denoised photo is exported denoised.
- **222**: a new export screen, with the photos listed beside a preview, each one's estimated size, a tick to leave one out and presets in one row.

**Clients and licensing**

- **210**: move a client between personas, folder included.
- **217**: licence renewals, with the ended licence kept as history.

</details>

<details>
<summary>Alphas 101 to 200</summary>

Up to 18 December 2026.

**Editing**

- **102 to 104**: a healing brush, then an on-device neural heal brush.
- **111**: tone curve by channel, a History panel and a new colour mixer picker.
- **114**: a first version of Neural Denoise.
- **120**: copy and paste settings.
- **126 and 127**: Lightroom preset and LUT import, a Fujifilm X-T2 profile, Auto straighten, hot pixel removal, JPEG XL export and AI defringe.
- **132 and 133**: a straighten ruler, red eye removal, a Canon 5D Mark III profile, and before and after.
- **141**: several named versions of a photo, lasting edit history, and Neural Denoise for Fujifilm X-Trans.
- **145 to 148**: lens profile corrections, film grain and Lens Blur.
- **153 to 162**: Histogram (later interactive) and Vectorscope panels.
- **169 to 183**: colour and tone work, including richer LED reds, an Adobe-like starting look, better highlights and sharpening.
- **176 to 179**: a much improved healing brush, a Retouch palette, and dodge and burn brushes.
- **178**: low-light stacking and trail video, and full TIFF editing.

**Workspace and speed**

- **119 and 122**: panels that dock in either sidebar, and a Navigator.
- **151 to 184**: version 1.0 at 151, then repeated speed work on photo switching and sliders.
- **170 and 175**: skins for the look of the app; it reopens where you left off.
- **182 and 183**: Public mode, and a setup sheet for new users.

**Culling and organising**

- **127**: on-device captions and keywords for finals, with search.
- **144**: a place for historical edits, kept apart from current finals.
- **148 to 150**: culling hints, search by scene and text, crop suggestions and filmstrip filters.
- **162 and 163**: V2 rounds of finals, and pinned photoshoots.
- **173 to 187**: Decision mode, one photo at a time, with Reject, stars and pick on single keys.
- **190 and 194**: check a photoshoot out to an SD card to work on it, then sync it back.
- **188 to 198**: better handling of several versions of a photo, and Match to This Frame for colour and exposure.

**Delivering, print and licensing**

- **121**: licences per photo and customer.
- **128 to 131**: soft proofing, Export for Print, and one Customers page with exclusive agencies.
- **132 and 145**: a delivery log, then limited editions.
- **155 and 171**: a Collages view, and a tray for gathering finals into one.
- **168**: licensing shown beside each photo, with finals linked to their originals.
- **199 and 200**: finals recognised by name, and rename a whole photoshoot.

</details>

<details>
<summary>Alphas 1 to 100</summary>

From 3 November 2026.

**Organising photoshoots**

- **1 to 4**: cover cards, culling and a large view, then clients, business identities and client documents.
- **32 to 41**: the photoshoot became the centre of the app, with picks, batch delete and adding existing folders.
- **56 to 58**: move or forget folders, quality stars, content flags and categories.
- **59 to 67**: settings in iCloud Drive, and archiving or removing a photoshoot.

**Import and backup**

- **36 and 50**: import from a card or folder, verified by checksum and resumable.
- **49**: previews kept on the Mac, so photoshoots can be browsed with a drive unplugged.
- **51 to 64**: backups, a separate working drive for RAWs, clean-up, and the Photography Vault copy.
- **68**: Fujifilm RAF files handled like Canon CR2.

**Galleries and clients**

- **7 to 14**: publish client galleries to your own server, with PINs and a link to the originals.
- **28 and 29**: contract templates and a page for each client.
- **30**: a simpler gallery settings screen.

**Editing**

- **42 to 46**: Lightroom Classic hand-off, and finals exported and kept up to date.
- **61 and 62**: finals matched to their RAWs, and a Collages folder.
- **70 to 72**: safer writing of edits to XMP sidecar files.
- **77 and 78**: the first built-in RAW editing panel, in the large view.
- **80**: presets, and editing photos that had no edit file yet.
- **81 to 89**: the RAW engine built into the app, becoming the default at 89.
- **84 to 88**: zoom, a camera profile menu, the macOS 26 glass look, and crop and straighten.
- **89**: JPEG, PNG and TIFF export, extra camera profiles and favourite tools.
- **98**: spot healing.

**Organising and finals**

- **90**: video clips on import, Back Up Now and larger photo tiles.
- **94 to 97**: a large view for finals and collages.

**Licensing**

- **92**: first records for licensing and sales channels.

</details>

## Building from source

You need a Mac with Apple silicon, Xcode, XcodeGen and Rust through rustup (install it from [rustup.rs](https://rustup.rs) first).

```bash
brew install xcodegen
rustup toolchain install stable
xcodegen generate
xcodebuild build -project LightTable.xcodeproj -scheme LightTable -configuration Debug \
  -destination 'platform=macOS' LT_DEBUG_SIGN_IDENTITY=-
```

The first build fetches LightCraft and its crates, so it needs the network once. The build also needs the LaMa Core ML model for the neural heal brush (about 217 MB) and stops without it. It is not in git, so get it first: [docs/BUILDING.md](docs/BUILDING.md) says where from and where to put it, and covers signing and tests. Two small shared packages come from [LightTable Mobile](https://github.com/Gradivis/lighttable-mobile), so check that out beside this repository, as `../lighttable-mobile`, first.

New to this? The [install guide](docs/INSTALL.md) goes one step at a time.

## Credits

Credits for everything LightTable stands on: [CREDITS.md](CREDITS.md).

## Licence

LightTable's own code is released under the MIT-NO-AI licence: MIT, plus one clause that bars using it to train, fine-tune, validate or benchmark AI models. Third-party components, including LightCraft and RawForge, keep their own licences; see [CREDITS.md](CREDITS.md).

\* Strictly, the Open Source Initiative's 2007 definition forbids limits on how software is used, and this licence bars AI training, so it does not qualify on paper. I consulted on the European AI Act, and I think the definition needs updating for the age of AI. LightTable's code is MIT with one added clause. Anyone can read, change and share it. Companies that want to use it with AI can send a proposal to hello@intrepidlibertine.com saying how they will use it ethically, what guardrails they will put in place, and how they will report on their use. I would rather this code serve the people building value for everyday working people than the biggest firms, which pioneered closed, rent-to-own software.
