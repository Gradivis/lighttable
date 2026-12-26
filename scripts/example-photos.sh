#!/bin/bash
# Fills LightTable's three example galleries with real photos: copies of a selection from a portfolio folder,
# resized to 2000 px on the long edge, into ~/Library/Application Support/LightTable/Examples. The source folder is
# only read. The copies get neutral names (AT_2103.jpg and so on, never the original file name, which can name the
# people in it) and have their metadata stripped (exiftool, if installed). They are never committed (.gitignore).
# Without them the app draws placeholder photos instead.
#
#   scripts/example-photos.sh "<portfolio folder>" [pick list]
#
# Refuses to touch an example folder that already exists: move it aside first (the app then makes a new sidecar).
set -euo pipefail
SRC="${1:?usage: example-photos.sh <portfolio folder>}"
DEST="$HOME/Library/Application Support/LightTable/Examples"

# The pick list lives outside the repo, because source file names can name the people in the photos. One line per
# photo: gallery | set (empty for loose photos) | path within the portfolio folder. Lines starting with # are skipped.
PICKS_FILE="${2:-$HOME/Library/Application Support/LightTable/example-photos.picks}"
[ -f "$PICKS_FILE" ] || { echo "No pick list at $PICKS_FILE" >&2; exit 1; }
PICKS="$(grep -v '^#' "$PICKS_FILE")"

for gallery in "Anna & Tomás, Sintra" "Street & Protest" "Coastal Portraits"; do
  if [ -e "$DEST/$gallery" ]; then
    echo "$DEST/$gallery already exists; move it aside first." >&2
    exit 1
  fi
done

n=0
while IFS='|' read -r gallery set file; do
  [ -z "$gallery" ] && continue
  dir="$DEST/$gallery${set:+/$set}"
  mkdir -p "$dir"
  n=$((n + 1))
  case "$gallery" in Anna*) prefix=AT ;; Street*) prefix=SP ;; *) prefix=CP ;; esac
  name="$(printf '%s_%04d.jpg' "$prefix" $((2100 + n * 3)))"
  sips -s format jpeg -s formatOptions 85 -Z 2000 "$SRC/$file" --out "$dir/$name" >/dev/null
  if command -v exiftool >/dev/null; then
    exiftool -q -q -overwrite_original -all= -tagsfromfile @ -Orientation -ICC_Profile "$dir/$name"
  fi
  echo "$gallery${set:+ / $set}: $name"
done <<< "$PICKS"
