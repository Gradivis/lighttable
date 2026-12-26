#!/bin/bash
# Runs LightTableEngineKit's tests on the given simulator UDID (create/delete the simulator yourself).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/engine/ios-package"
xcodebuild test -scheme LightTableEngineKit -destination "id=$1" \
    -derivedDataPath "${LT_DD:-${TMPDIR:-/tmp}/dd-lt-xcf}"
