# Building and testing

New to Terminal or Xcode? [INSTALL.md](INSTALL.md) goes one step at a time. This page is the short version for developers.

## What you need

- A Mac with Apple silicon, on macOS 26.
- Xcode (current release).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`. The project file is generated from `project.yml`.
- [LightTable Mobile](https://github.com/Gradivis/lighttable-mobile) checked out beside this repository, as `../lighttable-mobile`: the Mac app takes two shared packages from it (`Packages/PhotoSense`, `Packages/CollageKit`).
- Rust through rustup, installed with the official installer from [rustup.rs](https://rustup.rs), then `rustup toolchain install stable`. The engine needs Rust 1.95 or newer. `scripts/build-engine.sh` finds the installer's rustup in `~/.cargo/bin`, even though Xcode's `PATH` does not include it. Homebrew's `rustup` formula is keg-only, so the build does not find it without extra setup.
- The LaMa Core ML model (about 217 MB, for the neural heal brush). It is not in git. Put `LaMa.mlpackage` (from [mlboydaisuke/LaMa-CoreML](https://huggingface.co/mlboydaisuke/LaMa-CoreML)) at `~/Library/Application Support/LightTable/Models/LaMa.mlpackage`, or point `LT_LAMA_MODEL_SOURCE` at it. The build checks its package hash and stops with a clear message if it is missing or different. `scripts/copy-model.sh --check` checks it on its own.

## Build

```bash
xcodegen generate
xcodebuild build -project LightTable.xcodeproj -scheme LightTable -configuration Debug \
  -destination 'platform=macOS' LT_DEBUG_SIGN_IDENTITY=-
```

Build from Terminal, as above. Running the scheme in Xcode looks for the maintainer's signing certificate and stops with "No certificate matching" on any other Mac.

- **The engine** is built by a pre-build phase (`scripts/build-engine.sh`). Its output goes to `LT_ENGINE_TARGET_DIR` (default `../lighttable-engine-target`), beside the repository. The first build fetches LightCraft and its crates; later builds work offline.
- **Signing**: `project.yml` names the maintainer's signing identity. `LT_DEBUG_SIGN_IDENTITY=-` signs a Debug build ad hoc instead, which is all you need to run it. A Release build needs an identity of your own (`CODE_SIGN_IDENTITY`). Why a stable identity matters for the Keychain: [SIGNING.md](SIGNING.md).
- `scripts/install-mac.sh` and `scripts/release-install.sh` are the maintainer's install scripts and expect that identity.

## Tests

```bash
xcodebuild test -project LightTable.xcodeproj -scheme LightTable -destination 'platform=macOS'
swift test --package-path LightTableKit
PATH="$(dirname "$(rustup which cargo)"):$PATH" cargo test --release --manifest-path engine/Cargo.toml
```

The app's tests compile the model code straight in with no host app, so they never open a window or touch your galleries, Keychain or network. Stored-format compatibility fixtures live in `LightTableTests/Fixtures/compat/`: a change to a stored format adds a fixture and a migration test ([DATA-COMPATIBILITY.md](DATA-COMPATIBILITY.md)).

Some tests need real camera files, which are not in the repository. Without them those tests are skipped, and the rest still run. To run them, set these variables (with `xcodebuild`, put `TEST_RUNNER_` in front of the name, for example `TEST_RUNNER_LT_RAW_SAMPLE`):

- `LT_RAW_SAMPLE`: a Canon CR2 file. Default: `lt-raw-sample/5DM39758.CR2` in the samples folder.
- `LT_RAF_SAMPLE`: a Fujifilm RAF file. Default: `lt-raf-sample/DSCF6996.RAF` in the samples folder.
- `LT_SAMPLES`: the samples folder itself, for these and the other sample files and models the tests name. Default: `~/LightTable-samples`.
- `LT_RAWFORGE_ENGINE`: a folder with RawForge already set up in it, for the one test that runs Neural Denoise for real. No default. It is only read.

The tests only read these files or copy them to a temporary folder. A few check values measured on the original samples, so another file can make them fail.

The engine's tests (`cargo test`, with `--release`, as a debug engine is far slower) read the same variables, without the prefix. Two of them also need four files in `lt-camcheck/samples` in the samples folder, named in `engine/src/stack.rs`. Once `LT_SAMPLES` or a file's own variable is set, a file the engine's tests don't find is a failure, not a skip. Add `-- --nocapture` to see which files were read.

A Debug build also has built-in checks: `--check-navigation` walks every screen and key in [NAVIGATION.md](NAVIGATION.md) off screen, and `--snapshot <folder>` draws the main screens off screen into that folder.

## The iPhone engine

Add the two iOS targets first: `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`. `scripts/build-engine-xcframework.sh` builds the engine as an xcframework for LightTable Mobile, and `engine/ios-package` wraps it as a Swift package. `scripts/test-engine-package.sh` tests that package.

## Optional extras

- **Neural Denoise** needs Python 3.11 or 3.12. On first use the app makes its own virtual environment and installs a pinned RawForge into it. ExifTool, if installed, is used to copy EXIF onto the denoised file.
- **Publishing galleries** needs `cwebp` (`brew install webp`) and SSH access to your own web server.
- **AI defringe** needs an ONNX model you supply.
- **Lightroom Classic plugin**: `tools/lightroom/install-plugin.sh`.
