#!/bin/bash
# Builds engine/ for iOS device and simulator (profile ios-release) and wraps both in LightTableEngine.xcframework.
# Output: LT_ENGINE_TARGET_DIR (default ../lighttable-engine-target, beside the repository). The Mac script build-engine.sh is separate.
# No Mac slice: the Mac app keeps using build-engine.sh and engine/include.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
manifest="$root/engine/Cargo.toml"
export CARGO_TARGET_DIR="${LT_ENGINE_TARGET_DIR:-$root/../lighttable-engine-target}"
out="$CARGO_TARGET_DIR/LightTableEngine.xcframework"

rustup="$(command -v rustup || echo /opt/homebrew/bin/rustup)"
cargo_bin="$("$rustup" which --toolchain stable cargo)"
# Cargo finds rustc beside itself only through PATH.
export PATH="$(dirname "$cargo_bin"):$PATH"

targets=(aarch64-apple-ios aarch64-apple-ios-sim)
args=()
for t in "${targets[@]}"; do
    cargo build --profile ios-release --locked --target "$t" --manifest-path "$manifest"
    args+=(-library "$CARGO_TARGET_DIR/$t/ios-release/liblighttable_engine.a" -headers "$root/engine/include-ios")
done

rm -rf "$out"
xcodebuild -create-xcframework "${args[@]}" -output "$out"
ls -l "$CARGO_TARGET_DIR"/*/ios-release/liblighttable_engine.a
echo "built $out"
