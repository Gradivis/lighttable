# Architecture

A short map of how LightTable fits together.

## The pieces

```
LightTable (Mac app, SwiftUI)        LightTable Mobile (iPhone, separate repo)
        │                                      │
        └──────────── LightTableKit ───────────┘   shared Swift: edit state, sidecars,
                          │                         presets, camera profiles, crop
                 engine/ (Rust, C ABI)
                          │
                 LightCraft (pinned revision)
```

- **The Mac app** (`LightTable/`): `App/` (entry point and the built-in check harnesses), `Model/` (everything that is not drawing), `Views/` (SwiftUI) and `Artemis/` (code for a local automation bridge that is not part of this version: nothing starts it).
- **LightTableKit** (`LightTableKit/`): the code that must not know about AppKit, UIKit or SwiftUI, so both apps can share it. It holds the edit model, the XMP sidecar reader and the only sidecar writer, presets, the edit history file format, bundled camera profiles and the render engine contract.
- **The engine** (`engine/`): a small Rust crate in its own Cargo workspace. It wraps LightCraft behind a minimal `extern "C"` interface (JSON commands in, images out), catches every panic at the boundary and is linked into the app as a static library. `engine/ios-package` wraps the same engine as an xcframework for the iPhone.
- **LightCraft** is pinned by revision in `engine/Cargo.toml` and built with LightTable's own patches, from the public forks `Gradivis/lightcraft` and `Gradivis/craft-libs`. Its source is not copied into this repository. See [UPSTREAM.md](UPSTREAM.md) for how the pin is tracked.

The app talks to the engine through a `RenderEngine` protocol, so tests can use a fake engine and a golden-image harness. A command-line engine (`lightcraft-cli`) remains as an alternative behind the same protocol.

## Data: files, not a database

LightTable keeps no central database. Your photos stay where they are and every record is a human-readable file:

- **Edits**: the RAW's XMP sidecar, written only by `SidecarWriter` (compare-and-swap, a `.bak`, never a half-written file). The engine never writes sidecars.
- **Versions and history**: version 1 is the sidecar; further versions live in the photoshoot's `versions.json`. Each version's history is a compressed `.lthistory` file.
- **Photoshoots**: `photoshoot.json`, `picks.json`, `originals.json`, `finals.json` and `analysis.json`.
- **Galleries and clients**: `gallery.json` in each Finals folder, and `client.json` and `documents.json` in each client folder.
- **App-wide**: `personas.json`, `licences.json` and preferences, in Application Support or a chosen iCloud Drive folder.
- **Records store**: per-folder records move into one local store and are mirrored to iCloud Drive.
- **Presets**: `.lcpreset` files in one iCloud Drive folder, which LightTable Mobile reads.
- **Secrets**: gallery PINs, links and server keys live in the Keychain, never in files.

Every stored format is versioned. A reader keeps keys it does not know and never rewrites a file from a newer version. Fixtures guard this ([DATA-COMPATIBILITY.md](DATA-COMPATIBILITY.md)).

## The web side

Publishing a gallery makes web-sized WebP copies, a `manifest.json` and a `config.json`, and uploads them over SSH and rsync to a separate PHP display engine on your own server. That engine is not in this repository. The interface between the two is [CONTRACT.md](CONTRACT.md). There are two targets, a development folder and the live one; publishing live is a separate button that always asks first.

## Where decisions live

- [adr/](adr/): architecture decision records for the big, lasting choices.
