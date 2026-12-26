#!/bin/bash
# Tests release-install.sh's preflight and --dry-run paths against a fake repo, fake app bundle, fake Trash and a
# fake pgrep, all in a fresh folder under $TMPDIR. Never builds, installs, moves or deletes anything real, and
# leaves its $TMPDIR folder behind (no deletes in tests). Usage: scripts/test-release-install.sh
set -u

SCRIPT="$(cd "$(dirname "$0")" && pwd)/release-install.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/lt-release-test.XXXXXX")"
FAILS=0

mkdir -p "$T/scratch" "$T/Applications/LightTable.app/Contents/MacOS" "$T/Trash" "$T/bin"
printf 'old binary\n' > "$T/Applications/LightTable.app/Contents/MacOS/LightTable"

cat > "$T/bin/pgrep" <<'EOF'
#!/bin/bash
# Fake pgrep: FAKE_RUNNING is a |-separated list of the patterns that count as running.
pattern="${!#}"
[ "${FAKE_BLIND:-0}" = 1 ] && { echo "pgrep: Cannot get process list" >&2; exit 3; }
[ "$pattern" = loginwindow ] && { echo 123; exit 0; }
case "|${FAKE_RUNNING:-}|" in *"|$pattern|"*) echo 4242; exit 0 ;; esac
exit 1
EOF
chmod +x "$T/bin/pgrep"

git init -q -b main "$T/repo"
git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
git -C "$T/repo" -c user.name=t -c user.email=t@t checkout -q -b side
git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m off-main
SIDE_SHA="$(git -C "$T/repo" rev-parse side)"
git -C "$T/repo" checkout -q main
mkdir -p "$T/repo/LightTable/Model" "$T/repo/LightTable.xcodeproj"
touch "$T/repo/LightTable/Model/Present.swift" "$T/repo/LightTable/Model/Missing.swift"
printf 'file Present.swift\n' > "$T/repo/LightTable.xcodeproj/project.pbxproj"
git -C "$T/repo" add -A
git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q -m sources
git -C "$T/repo" worktree add -q --detach "$T/scratch/clean-wt" main
git -C "$T/repo" worktree add -q --detach "$T/scratch/dirty-wt" main
touch "$T/scratch/dirty-wt/untracked-file"

export LT_REPO="$T/repo" LT_SCRATCH="$T/scratch" LT_APPS_DIR="$T/Applications" LT_TRASH="$T/Trash"
export LT_PGREP="$T/bin/pgrep" LT_MIN_FREE_GB=0

# expect <name> <exit code> <text the output must contain> -- <args...>
expect() {
  local name="$1" want_code="$2" want_text="$3"; shift 4
  local out code
  out="$("$SCRIPT" "$@" 2>&1)"; code=$?
  if [ "$code" = "$want_code" ] && printf '%s' "$out" | grep -qF -- "$want_text"; then
    echo "ok   $name"
  else
    echo "FAIL $name (exit $code, wanted $want_code and '$want_text')"; printf '%s\n' "$out" | sed 's/^/     /'
    FAILS=$((FAILS + 1))
  fi
}

expect "dry run, new worktree" 0 "DRY RUN OK" -- --alpha 70 --dry-run
expect "dry run prints the build" 0 "+ xcodebuild build -project $T/scratch/lt-a70-rel/LightTable.xcodeproj" -- --alpha 70 --dry-run
expect "dry run prints the trash move" 0 "+ mv $T/Applications/LightTable.app $T/Trash/LightTable-before-alpha70-" -- --alpha 70 --dry-run
expect "dry run prints the ditto to a hidden name" 0 "+ ditto $T/scratch/dd-a70-rel/Build/Products/Release/LightTable.app $T/Applications/.LightTable-new-" -- --alpha 70 --dry-run
expect "dry run swaps the new app into place" 0 "+ mv $T/Applications/.LightTable-new-" -- --alpha 70 --dry-run
expect "warns about a source missing from the pbxproj" 0 "WARNING: these sources are not in project.pbxproj" -- --alpha 70 --dry-run
expect "names the missing source" 0 "LightTable/Model/Missing.swift" -- --alpha 70 --dry-run
FAKE_RUNNING=LightCraft expect "LightCraft running is a warning, not a refusal" 0 "WARNING: LightCraft is running" -- --alpha 70 --dry-run
expect "dry run, given clean worktree" 0 "left your worktree in place" -- --alpha 70 --dry-run --worktree "$T/scratch/clean-wt"
expect "missing alpha" 1 "--alpha NN is required" -- --dry-run
expect "sha and worktree together" 1 "not both" -- --alpha 70 --dry-run --sha main --worktree "$T/scratch/clean-wt"
FAKE_RUNNING=LightTable expect "LightTable running" 1 "LightTable is running" -- --alpha 70 --dry-run
FAKE_RUNNING='Adobe Lightroom Classic.app/Contents/MacOS/' expect "Lightroom running" 1 "Lightroom Classic is running" -- --alpha 70 --dry-run
FAKE_BLIND=1 expect "sandboxed pgrep" 1 "cannot see loginwindow" -- --alpha 70 --dry-run
expect "dirty worktree" 1 "uncommitted changes" -- --alpha 70 --dry-run --worktree "$T/scratch/dirty-wt"
expect "commit not on main" 1 "is not on main" -- --alpha 70 --dry-run --sha "$SIDE_SHA"
LT_MIN_FREE_GB=999999 expect "low disk" 1 "GB free" -- --alpha 70 --dry-run
mkdir -p "$T/scratch/dd-a71-rel"
expect "derived data path taken" 1 "dd-a71-rel already exists" -- --alpha 71 --dry-run

unchanged=1
[ "$(cat "$T/Applications/LightTable.app/Contents/MacOS/LightTable")" = "old binary" ] || unchanged=0
[ -z "$(ls -A "$T/Trash")" ] || unchanged=0
[ ! -e "$T/scratch/lt-a70-rel" ] || unchanged=0
if [ "$unchanged" = 1 ]; then echo "ok   dry runs changed nothing"; else echo "FAIL dry runs changed something"; FAILS=$((FAILS + 1)); fi

echo "test folder left in place: $T"
[ "$FAILS" = 0 ] && echo "ALL PASSED" || echo "$FAILS FAILED"
[ "$FAILS" = 0 ]
