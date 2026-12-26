# engine

LightTable's develop engine: a small Rust crate that wraps [LightCraft](https://github.com/storytold/lightcraft) behind a C interface. It is built as a static library and linked into the Mac app, and as an xcframework for LightTable Mobile.

- `src/`: the wrapper. A minimal `extern "C"` surface, JSON commands in and images out, every panic caught at the boundary.
- `include/`, `include-ios/`: the C headers and module maps Swift imports.
- `ios-package/`: the Swift package around the iOS xcframework.
- `ios-harness/`: a small harness for trying the engine on iOS.

LightCraft is pinned by revision in `Cargo.toml` and built with LightTable's own patches, from the public forks [Gradivis/lightcraft](https://github.com/Gradivis/lightcraft) and [Gradivis/craft-libs](https://github.com/Gradivis/craft-libs) (what each patch does: [../docs/UPSTREAM.md](../docs/UPSTREAM.md)). Its source is not copied into this repository. The Mac build runs `../scripts/build-engine.sh`, and the iOS build runs `../scripts/build-engine-xcframework.sh`.

```bash
rustup run stable cargo test --manifest-path engine/Cargo.toml
```

This crate is LightTable's own code, under the repository's [LICENSE](../LICENSE). LightCraft and the other crates it links keep their own licences.

Credits for the crates this pulls in: [../CREDITS.md](../CREDITS.md).
