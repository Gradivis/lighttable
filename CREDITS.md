# Credits

LightTable's own code is MIT with one added clause ([LICENSE](LICENSE)). That covers everything in this repository except what is listed here as someone else's: the lensfun database, the libwebp library and LightCraft's built-in presets in one test file. No code here is copied or derived from LightCraft. It is built on other people's open-source work. This page names it, says how LightTable uses it and gives its licence. If you spot a gap or a mistake, please say so.

## The engine: LightCraft

[LightCraft](https://github.com/storytold/lightcraft) is the RAW engine behind every develop, preview and export in LightTable: decoding, demosaicing (Bayer and X-Trans), colour, tone, the develop pipeline, spot healing, lens and geometry, classic denoise and the codecs. LightTable pins it to one revision and builds it with patches, taken from the public forks [Gradivis/lightcraft](https://github.com/Gradivis/lightcraft) and [Gradivis/craft-libs](https://github.com/Gradivis/craft-libs) (the `[patch]` sections of `engine/Cargo.toml`). Its source is not copied into this repository. What each patch does, and which are offered upstream: [docs/UPSTREAM.md](docs/UPSTREAM.md).

- **Authors**: the ArtCraft Team and the LightCraft contributors ([contributors](https://github.com/storytold/lightcraft/graphs/contributors)).
- **Licence**: MIT OR Apache-2.0. The licence texts and notices of the pinned revisions are in [docs/licences/](docs/licences/) (`lightcraft`, `craft-libs`).
- **Its own third-party material**: LightCraft's `NOTICE` and `assets/ATTRIBUTION.md` list what it builds in. The parts that end up in LightTable's engine library include:
  - camera colour matrices derived from [rawtoaces-data](https://github.com/AcademySoftwareFoundation/rawtoaces-data) (Academy Software Foundation, Apache-2.0; CIE 1931 colour-matching functions, CC-BY-4.0);
  - camera colour profiles and tone curves fitted by LightCraft contributors (MIT OR Apache-2.0);
  - inpainting code ported from [PhotoCraft](https://github.com/storytold/photocraft) (MIT OR Apache-2.0).
- The ArtCraft name and logos are trademarks of the ArtCraft Team and are not used by LightTable.
- LightCraft's [craft-libs](https://github.com/storytold/craft-libs) crates (image codecs, RAW, colour, metadata) come with it, also from the patched fork, under MIT OR Apache-2.0 (one, `craft-http-url`, Apache-2.0 only).

## Rust crates

The engine wrapper in `engine/` depends directly on:

| Crate | Use | Licence |
|---|---|---|
| [lightcraft-engine](https://github.com/storytold/lightcraft), `lightcraft-meta`, `lightcraft-codecs` | the engine, XMP reading, ICC writing | MIT OR Apache-2.0 |
| [serde_json](https://github.com/serde-rs/json) | the JSON command interface | MIT OR Apache-2.0 |
| [libc](https://github.com/rust-lang/libc) | no-replace file renames on export | MIT OR Apache-2.0 |
| [jpeg-encoder](https://github.com/vstroebel/jpeg-encoder) | dithered 8-bit JPEG export | (MIT OR Apache-2.0) AND IJG |
| [tiff](https://github.com/image-rs/image-tiff) | reading back 16-bit intermediates | MIT |

Through LightCraft, 379 crates are linked in on macOS (365 different ones; some come in two versions). All declare permissive licences (mostly MIT and/or Apache-2.0, plus BSD, ISC, Zlib, Unlicense, Unicode-3.0, IJG and, for `webpki-roots`, CDLA-Permissive-2.0). Some of note: [wgpu](https://github.com/gfx-rs/wgpu) and naga (GPU), [rayon](https://github.com/rayon-rs/rayon) (parallelism), [image](https://github.com/image-rs/image), [png](https://github.com/image-rs/image-png), [zune-jpeg](https://github.com/etemesi254/zune-image), [jxl-oxide](https://github.com/tirr-c/jxl-oxide), [rav1e](https://github.com/xiph/rav1e) and [ravif](https://github.com/kornelski/cavif-rs) (codecs), [moxcms](https://github.com/awxkee/moxcms) (colour management), [faer](https://github.com/sarah-ek/faer-rs) and [gemm](https://github.com/sarah-ek/gemm) (linear algebra), [rustls](https://github.com/rustls/rustls) and [ring](https://github.com/briansmith/ring) (TLS), [serde](https://github.com/serde-rs/serde).

The full list, with versions, licences and sources: [docs/THIRD-PARTY-RUST.md](docs/THIRD-PARTY-RUST.md).

## Swift packages

The Mac app uses no third-party Swift packages. `LightTableKit` and the engine's iOS package (`engine/ios-package`) are part of this repository. LightTable Mobile's own packages are credited in its repository.

## AI models and their tools

| Name | Use | How it ships | Licence |
|---|---|---|---|
| [LaMa](https://github.com/advimman/lama), as the Core ML conversion [mlboydaisuke/LaMa-CoreML](https://huggingface.co/mlboydaisuke/LaMa-CoreML) | the neural heal brush | bundled in the app, hash-checked at build | Apache-2.0 (stated on the model card; the Hugging Face repo has no LICENSE file) |
| [RawForge](https://github.com/rymuelle/RawForge) (`rawforgeonnx` on PyPI) | Neural Denoise | not bundled: the app installs a pinned version into its own Python environment on first use | MIT |
| RawForge's TreeNet denoise models (`TreeNetDenoiseLight`, `TreeNetDenoise`, `TreeNetDenoiseXTrans`) | Neural Denoise, Bayer and X-Trans | not bundled: RawForge downloads them into its own cache | **not confirmed** (see below) |
| AI defringe model | Optics › Defringe | not bundled: the user supplies an ONNX file | the user's model's own licence |
| [Depth Anything V2 Small](https://huggingface.co/apple/coreml-depth-anything-v2-small), Apple's Core ML conversion | Lens Blur's depth | not bundled: downloaded from Hugging Face when you ask, at a pinned revision, hash-checked | Apache-2.0 |
| Apple Foundation Models | on-device captions for finals | part of macOS | Apple's terms |

LightTable bundles only LaMa. It downloads one model itself, Depth Anything V2 Small, and only when you press Download in Settings.

## Libraries and tools

| Name | Use | How it ships | Licence |
|---|---|---|---|
| [libwebp](https://chromium.googlesource.com/webm/libwebp) 1.6.0 | WebP previews | vendored static library, `vendor/libwebp` | BSD-3-Clause, with Google's patent grant (`vendor/libwebp/COPYING` and `PATENTS`) |
| `cwebp` (Homebrew `webp`) | encoding web images when publishing a gallery | not bundled, used if installed | BSD-3-Clause |
| [rawpy](https://github.com/letmaik/rawpy) | Neural Denoise helper script | installed with RawForge | MIT |
| [LibRaw](https://www.libraw.org) | demosaicing X-Trans before the denoise model, inside rawpy | comes with rawpy, not linked into LightTable | LGPL-2.1 or CDDL-1.0 |
| [NumPy](https://numpy.org), [tifffile](https://github.com/cgohlke/tifffile), [ONNX Runtime](https://onnxruntime.ai) | Neural Denoise helper and RawForge | installed with RawForge | BSD-3-Clause, BSD-3-Clause, MIT |
| [ExifTool](https://exiftool.org) | copying EXIF onto denoised DNGs | not bundled, used if installed | Perl licence (Artistic or GPL) |
| `ssh`, `rsync`, `htpasswd` | publishing galleries to your server | part of macOS | their own |
| [lensfun](https://github.com/lensfun/lensfun) lens database (`data/db`, commit 43f9e001ab66c4fcdd4f400463f13b72f94b2288, 56 files, unchanged) | lens profile corrections in the embedded engine | bundled data, `LightTableKit/Sources/LightTableKit/Lensfun/`, with the licence text (`COPYING.CC_BY-SA_3.0`) and `SOURCE.txt`; copied to the engine's folder at start (LENS1) | CC BY-SA 3.0, by the lensfun contributors (the database only; lensfun's LGPL-3.0 library code is not used) |

## Fonts, icons and images

- **Fonts**: the system fonts only. No font files are bundled.
- **Icons**: Apple's SF Symbols, used through SwiftUI under Apple's terms. App icon: original artwork drawn in code by `lighttable_ring_icon.py` (Python 3, rendered with Google Chrome headless and Pillow); no stock art, photographs, fonts or image services ([docs/icon/README.md](docs/icon/README.md)).
- **Camera profiles**: `Canon_EOS_5D_Mark_III.json` and `X-T2.json` in `LightTableKit` are original work, fitted with LightCraft's calibrate tool to the project's own photos.
- **Presets**: the bundled example presets, and the presets in the tests, are original work. One test file, `LightTableTests/Fixtures/recipe-audit/lightcraft-builtins-0.21.1.lcpreset`, holds LightCraft's own built-in presets (MIT OR Apache-2.0).

## Not yet confirmed

- **RawForge model weights**: RawForge's code is MIT, but the licence of the weights is unconfirmed. They are not in this repository or in the app: RawForge downloads them itself, on the user's Mac, the first time Neural Denoise runs.
- **LaMa Core ML conversion**: Apache-2.0 is taken from the model card, as the repository has no LICENSE file.
- **The Python packages** (rawpy, LibRaw, NumPy, tifffile, ONNX Runtime) are listed with their upstream licences; they are installed on the user's Mac, not shipped in the app.
