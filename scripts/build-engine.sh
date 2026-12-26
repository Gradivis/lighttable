#!/bin/bash
# S3b: builds engine/, the LightCraft wrapper, for Xcode's pre-build phase. Cargo
# itself skips the work when nothing changed (about a quarter of a second). Always the release profile: a debug
# engine is far too slow to edit with, and one profile means one build.
#
# Needs rustup with the stable toolchain (every build of LightTable now does). Found on PATH, then in ~/.cargo/bin
# (rustup's own installer), /opt/homebrew/bin and /usr/local/bin (Homebrew), since Xcode's PATH has neither of the
# first two. The shell profile is never needed or changed.
#
# Output: LT_ENGINE_TARGET_DIR (a build setting, default ../lighttable-engine-target, beside the repository), never the repo or
# iCloud. Network: tried offline first, so once the engine and its crates have been fetched (Cargo's own caches in
# ~/.cargo) no build needs the network; only a first build, or a moved pin, fetches.
set -euo pipefail

root="${SRCROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
manifest="$root/engine/Cargo.toml"
export CARGO_TARGET_DIR="${LT_ENGINE_TARGET_DIR:-$root/../lighttable-engine-target}"

missing() {
    echo "error: $1. LightTable's develop engine is Rust and needs rustup with the stable toolchain:"
    echo "error:   brew install rustup && rustup toolchain install stable   (or the installer at https://rustup.rs)"
    echo "error: the first build after that fetches the engine's sources, so it needs the network once."
    exit 1
}

rustup=""
for candidate in "$(command -v rustup || true)" "$HOME/.cargo/bin/rustup" /opt/homebrew/bin/rustup /usr/local/bin/rustup; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        rustup="$candidate"
        break
    fi
done
[ -n "$rustup" ] || missing "rustup was not found (looked on PATH, in ~/.cargo/bin, /opt/homebrew/bin and /usr/local/bin)"
cargo="$("$rustup" which --toolchain stable cargo 2>/dev/null)" || missing "rustup has no stable toolchain"
# Cargo finds rustc beside itself only through PATH.
export PATH="$(dirname "$cargo"):$PATH"

offline_log="$(mktemp -t lighttable-engine-offline)"
if cargo build --release --locked --offline --target aarch64-apple-darwin --manifest-path "$manifest" 2>"$offline_log"; then
    rm -f "$offline_log"
    exit 0
fi
rm -f "$offline_log"
echo "note: the engine's sources are not all fetched yet; fetching them once"
cargo build --release --locked --target aarch64-apple-darwin --manifest-path "$manifest"
