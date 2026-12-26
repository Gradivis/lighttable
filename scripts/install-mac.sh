#!/bin/bash
# Builds LightTable (Release) and installs it in /Applications, replacing any copy there, then opens it in the
# background (-g) so it never takes the foreground from whatever you are doing.
set -euo pipefail
cd "$(dirname "$0")/.."
DD="${TMPDIR:-/tmp}/dd-lighttable"
SIGN_ID="Apple Development: info@gradivis.com"
TEAM_ID="CFWYNR2SLG"
BUILT="$DD/Build/Products/Release/LightTable.app"
STAMP="$(date +%Y%m%d-%H%M%S)"
command -v xcodegen >/dev/null && xcodegen generate --quiet
# Every build is signed with the Team-ID identity in project.yml (docs/SIGNING.md). Valid identities only (certificate
# plus private key, not expired).
security find-identity -v -p codesigning | grep -qF "\"$SIGN_ID" \
  || { echo "The signing identity \"$SIGN_ID\" is not a valid code-signing identity in the keychain (missing, no private key, or expired)." >&2; exit 1; }
# ARCHS here as well as in project.yml: the Swift packages ignore the project's, and PhotoSense (Float16) has no x86_64 build.
xcodebuild build -project LightTable.xcodeproj -scheme LightTable -configuration Release -destination 'platform=macOS' ARCHS=arm64 \
  -derivedDataPath "$DD" -quiet
# Not grep -q: it quits at the match, codesign then dies of SIGPIPE, and pipefail calls a good signature bad.
codesign -dv "$BUILT" 2>&1 | grep -x "TeamIdentifier=$TEAM_ID" >/dev/null || { echo "not Team-ID signed" >&2; exit 1; }
pkill -x LightTable 2>/dev/null || true
sleep 1
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Copy and check under a hidden name first, so a failed copy never leaves /Applications empty.
NEW_APP="/Applications/.LightTable-new-$STAMP.app"
ditto "$BUILT" "$NEW_APP" || { echo "ditto failed; the old app is untouched. Leftover copy: $NEW_APP" >&2; exit 1; }
codesign --verify --deep --strict "$NEW_APP" || { echo "the copy failed codesign; the old app is untouched. Leftover copy: $NEW_APP" >&2; exit 1; }
if [ -d /Applications/LightTable.app ]; then
  "$LSREGISTER" -u /Applications/LightTable.app 2>/dev/null || true
  mv /Applications/LightTable.app "$HOME/.Trash/LightTable-$STAMP.app"
fi
mv "$NEW_APP" /Applications/LightTable.app
for config in Debug Release; do "$LSREGISTER" -u "$DD/Build/Products/$config/LightTable.app" 2>/dev/null || true; done
"$LSREGISTER" -f /Applications/LightTable.app 2>/dev/null || true
open -g /Applications/LightTable.app
echo "Installed /Applications/LightTable.app"
