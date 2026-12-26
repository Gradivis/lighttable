#!/bin/bash
# Copies the LaMa Core ML model into the app bundle's Resources and checks its SHA-256. The model is about 217 MB and
# lives outside git, at the path below. The build fails, with one clear message,
# if it is missing or its hash differs.
#
#   scripts/copy-model.sh            Xcode build phase (needs TARGET_BUILD_DIR and UNLOCALIZED_RESOURCES_FOLDER_PATH)
#   scripts/copy-model.sh --check    only verify the source and print its hash; touches nothing
#
# Test hook: LT_LAMA_MODEL_SOURCE replaces the source path.
#
# Package hash: every regular file under the package becomes one line "relative/path<TAB>file-sha256"; the lines are
# sorted (byte order), joined with newlines (no trailing newline), and the SHA-256 of that text is the package hash.
set -euo pipefail

EXPECTED_SHA256="9a73cc353319d146f08f906e94b84350481089e3d75787b7957856f53133eb4b"
DEFAULT_SOURCE="$HOME/Library/Application Support/LightTable/Models/LaMa.mlpackage"
SOURCE="${LT_LAMA_MODEL_SOURCE:-$DEFAULT_SOURCE}"
PACKAGE_NAME="LaMa.mlpackage"
MODEL_ORIGIN="Hugging Face mlboydaisuke/LaMa-CoreML (a Core ML conversion of advimman/lama, Apache-2.0)"

package_hash() {
  local manifest
  manifest="$(
    cd "$1"
    find . -type f -print | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r file; do
      printf '%s\t%s\n' "$file" "$(shasum -a 256 < "$file" | awk '{print $1}')"
    done | LC_ALL=C sort
  )"
  printf '%s' "$manifest" | shasum -a 256 | awk '{print $1}'
}

fail() {
  echo "error: LightTable needs the LaMa model for the neural heal brush and cannot build without it. $1 Expected $PACKAGE_NAME at '$SOURCE' with package SHA-256 $EXPECTED_SHA256. The model comes from $MODEL_ORIGIN, is kept outside git, and is copied from that path into the app's Resources. Nothing was changed or deleted." >&2
  exit 1
}

[ -d "$SOURCE" ] || fail "The model is missing: '$SOURCE' is not a folder."
ACTUAL="$(package_hash "$SOURCE")"
[ "$ACTUAL" = "$EXPECTED_SHA256" ] || fail "The model at that path is not the expected one: its package SHA-256 is $ACTUAL."

if [ "${1:-}" = "--check" ]; then
  echo "$ACTUAL  $SOURCE"
  echo "ok: matches the expected hash"
  exit 0
fi

: "${TARGET_BUILD_DIR:?run this from an Xcode build phase, or use --check}"
: "${UNLOCALIZED_RESOURCES_FOLDER_PATH:?run this from an Xcode build phase, or use --check}"
RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
DESTINATION="$RESOURCES/$PACKAGE_NAME"

if [ -d "$DESTINATION" ] && [ "$(package_hash "$DESTINATION")" = "$EXPECTED_SHA256" ]; then
  echo "$PACKAGE_NAME is already in the bundle with the right hash"
  exit 0
fi

mkdir -p "$RESOURCES"
# Only ever the out-of-date copy inside the build products; the source is never touched.
[ -e "$DESTINATION" ] && rm -rf "$DESTINATION"
ditto "$SOURCE" "$DESTINATION"
COPIED="$(package_hash "$DESTINATION")"
[ "$COPIED" = "$EXPECTED_SHA256" ] || fail "The copy in the bundle ('$DESTINATION') has SHA-256 $COPIED, so the copy went wrong."
echo "$PACKAGE_NAME copied into the bundle, hash verified"
