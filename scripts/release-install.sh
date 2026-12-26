#!/bin/bash
# Release build of LightTable and install into /Applications/LightTable.app. A fixed procedure, so no agent is needed.
#
# Usage:
#   scripts/release-install.sh --alpha 70                  # build main's tip in a new detached worktree
#   scripts/release-install.sh --alpha 70 --sha 1a2b3c4    # build that commit (must be on main)
#   scripts/release-install.sh --alpha 70 --worktree $LT_SCRATCH/lt-a70-rel   # build an existing clean worktree
#   add --dry-run to any of them: runs the read-only preflight, prints every changing step, changes nothing.
#
# Run it with any command sandbox OFF: inside one pgrep cannot see LightTable or Lightroom, git cannot
# write the repo's worktree list, and /Applications is not writable. It refuses when it cannot see loginwindow.
#
# What it does, in order:
#   1. Preflight: LightTable and Lightroom Classic closed (never quits them), the commit is on main, the worktree
#      (if given) is clean and at that commit, the worktree/derived-data paths are free, enough disk space.
#   2. Build: detached worktree $LT_SCRATCH/lt-a<NN>-rel (unless --worktree), xcodebuild Release, arm64 only,
#      derived data $LT_SCRATCH/dd-a<NN>-rel.
#   3. Verify the build: codesign --verify --deep --strict, TeamIdentifier=CFWYNR2SLG (dies before installing if not),
#      lipo -archs includes arm64, sha256.
#   4. Install: apps re-checked closed, old app mv'd to ~/.Trash/LightTable-before-alpha<NN>-<stamp>.app, ditto,
#      lsregister -f the new one, lsregister -u the trashed one (its -10814 is harmless). Never launches the app.
#   5. Verify the install: codesign again, cmp of the installed binary against the build.
#   6. Cleanup: lsregister -u the built copy, mv the dd folder and (only if the script made it) the worktree to
#      ~/.Trash, then git worktree prune. Never rm. A --worktree you passed is left where it is.
#   7. Report: one block; also in the log $LT_SCRATCH/lt-release-a<NN>-<stamp>.log.
#
# Test seams (scripts/test-release-install.sh uses them; leave unset for real use):
#   LT_REPO, LT_SCRATCH, LT_APPS_DIR, LT_TRASH, LT_PGREP (a pgrep stand-in), LT_MIN_FREE_GB (default 15).
set -u

REPO="${LT_REPO:-$(cd "$(dirname "$0")/.." && pwd)}"
SCRATCH="${LT_SCRATCH:-${TMPDIR:-/tmp}/lighttable-release}"
mkdir -p "$SCRATCH"
APPS_DIR="${LT_APPS_DIR:-/Applications}"
TRASH="${LT_TRASH:-$HOME/.Trash}"
PGREP="${LT_PGREP:-pgrep}"
MIN_FREE_GB="${LT_MIN_FREE_GB:-15}"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

DRY_RUN=0
ALPHA=""
SHA=""
WORKTREE=""

die() { echo "REFUSED: $*" >&2; exit 1; }

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --alpha) ALPHA="${2:-}"; shift ;;
    --sha) SHA="${2:-}"; shift ;;
    --worktree) WORKTREE="${2:-}"; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1" >&2; usage ;;
  esac
  shift
done

case "$ALPHA" in ''|*[!0-9]*) die "--alpha NN is required (digits only)" ;; esac
[ -n "$SHA" ] && [ -n "$WORKTREE" ] && die "give --sha or --worktree, not both"

STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$SCRATCH/lt-release-a$ALPHA-$STAMP.log"
[ "$DRY_RUN" = 1 ] && LOG="${TMPDIR:-/tmp}/lt-release-a$ALPHA-$STAMP-dry-run.log"
exec > >(tee -a "$LOG") 2>&1

run() {
  echo "+ $*"
  [ "$DRY_RUN" = 1 ] && return 0
  "$@"
}

say() { echo "== $*"; }

apps_closed() {
  # pgrep never lists launchd, and inside the sandbox it cannot list anything; loginwindow is always there.
  "$PGREP" -x loginwindow >/dev/null 2>&1 || die "cannot see loginwindow: process list is hidden (sandboxed?), so app checks would be blind. Run with the sandbox off."
  check_closed -x LightTable "LightTable"
  # The app's own executable only: Adobe's crash processor lives inside the bundle and outlives the app.
  check_closed -f 'Adobe Lightroom Classic.app/Contents/MacOS/' "Lightroom Classic"
}

check_closed() {
  "$PGREP" "$1" "$2" >/dev/null 2>&1
  case $? in
    0) die "$3 is running. Close it yourself; this script never quits it." ;;
    1) ;;
    *) die "pgrep could not check for $3" ;;
  esac
}

free_gb() { df -Pk "$1" | awk 'NR==2 {print int($4 / 1048576)}'; }

say "LightTable release, alpha $ALPHA$([ "$DRY_RUN" = 1 ] && echo ' (DRY RUN: nothing will change)')"
say "Log: $LOG"

say "Preflight"
[ -d "$REPO/.git" ] || [ -f "$REPO/.git" ] || die "no git repo at $REPO"
apps_closed
echo "apps closed: LightTable and Lightroom Classic not running"

MAIN_SHA="$(git -C "$REPO" rev-parse --verify -q refs/heads/main)" || die "no main branch in $REPO"
if [ -n "$WORKTREE" ]; then
  [ -d "$WORKTREE" ] || die "worktree $WORKTREE does not exist"
  TARGET="$(git -C "$WORKTREE" rev-parse --verify -q HEAD)" || die "$WORKTREE is not a git checkout"
  [ -z "$(git -C "$WORKTREE" status --porcelain)" ] || die "$WORKTREE has uncommitted changes"
  MADE_WORKTREE=0
else
  TARGET="$(git -C "$REPO" rev-parse --verify -q "${SHA:-$MAIN_SHA}^{commit}")" || die "unknown commit ${SHA}"
  WORKTREE="$SCRATCH/lt-a$ALPHA-rel"
  [ -e "$WORKTREE" ] && die "$WORKTREE already exists; pass it with --worktree or move it away"
  MADE_WORKTREE=1
fi
git -C "$REPO" merge-base --is-ancestor "$TARGET" "$MAIN_SHA" || die "commit $TARGET is not on main ($MAIN_SHA)"
echo "commit: $TARGET (on main; main is $MAIN_SHA)"

DD="$SCRATCH/dd-a$ALPHA-rel"
[ -e "$DD" ] && die "$DD already exists; move it away first"
INSTALLED="$APPS_DIR/LightTable.app"
TRASHED_OLD="$TRASH/LightTable-before-alpha$ALPHA-$STAMP.app"
[ -d "$TRASH" ] || die "no Trash folder at $TRASH"

GB_SCRATCH="$(free_gb "$SCRATCH")"
GB_APPS="$(free_gb "$APPS_DIR")"
[ "$GB_SCRATCH" -ge "$MIN_FREE_GB" ] || die "only $GB_SCRATCH GB free for $SCRATCH (need $MIN_FREE_GB)"
[ "$GB_APPS" -ge 1 ] || die "only $GB_APPS GB free for $APPS_DIR"
echo "disk: $GB_SCRATCH GB free (need $MIN_FREE_GB)"

# Warnings only, never a refusal.
if "$PGREP" -x LightCraft >/dev/null 2>&1; then
  echo "WARNING: LightCraft is running. The install does not need it closed, but close it if you want a clean slate."
fi
MISSING=""
PBX="$(git -C "$REPO" show "$TARGET:LightTable.xcodeproj/project.pbxproj" 2>/dev/null)"
if [ -n "$PBX" ]; then
  while IFS= read -r f; do
    printf '%s' "$PBX" | grep -qF -- "$(basename "$f")" || MISSING="$MISSING $f"
  done < <(git -C "$REPO" ls-tree -r --name-only "$TARGET" -- LightTable | grep '\.swift$')
fi
if [ -n "$MISSING" ]; then
  echo "WARNING: these sources are not in project.pbxproj, so the build will leave them out (run xcodegen and commit):$MISSING"
fi

# Every build is signed with this Team-ID identity (project.yml); the Team ID keeps the Keychain partition stable (docs/SIGNING.md).
SIGN_ID="Apple Development: info@gradivis.com"
TEAM_ID="CFWYNR2SLG"
# Valid identities only (certificate plus private key, not expired).
if ! security find-identity -v -p codesigning | grep -qF "\"$SIGN_ID"; then
  [ "$DRY_RUN" = 1 ] || die "the signing identity \"$SIGN_ID\" is not a valid code-signing identity in the keychain (missing, no private key, or expired). Nothing built"
  echo "WARNING: the signing identity \"$SIGN_ID\" is not a valid code-signing identity in the keychain; a real run stops here."
fi

say "Build"
if [ "$MADE_WORKTREE" = 1 ]; then
  run git -C "$REPO" worktree add --detach "$WORKTREE" "$TARGET" || die "could not make the worktree $WORKTREE; nothing built"
fi
run xcodebuild build -project "$WORKTREE/LightTable.xcodeproj" -scheme LightTable -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DD" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CURRENT_PROJECT_VERSION="$ALPHA" -quiet \
  || die "xcodebuild failed; nothing installed"
BUILT="$DD/Build/Products/Release/LightTable.app"
BUILT_BIN="$BUILT/Contents/MacOS/LightTable"
INSTALLED_BIN="$INSTALLED/Contents/MacOS/LightTable"

say "Verify build"
run codesign --verify --deep --strict "$BUILT" || die "codesign failed on the build; nothing installed"
if [ "$DRY_RUN" = 1 ]; then
  echo "+ codesign -dv $BUILT   (must show TeamIdentifier=$TEAM_ID)"
else
  # Not grep -q: it quits at the match, codesign then dies of SIGPIPE, and pipefail calls a good signature bad.
  codesign -dv "$BUILT" 2>&1 | grep -x "TeamIdentifier=$TEAM_ID" >/dev/null || die "the build is not signed with Team ID $TEAM_ID (ad hoc or self-signed?); nothing installed"
fi
if [ "$DRY_RUN" = 1 ]; then
  echo "+ lipo -archs $BUILT_BIN   (must include arm64)"
  echo "+ shasum -a 256 $BUILT_BIN"
  ARCHS="(dry run)"; SHA256="(dry run)"
else
  ARCHS="$(lipo -archs "$BUILT_BIN")" || die "lipo failed on $BUILT_BIN"
  case " $ARCHS " in *" arm64 "*) ;; *) die "build has archs '$ARCHS', no arm64" ;; esac
  SHA256="$(shasum -a 256 "$BUILT_BIN" | awk '{print $1}')"
fi

say "Install"
apps_closed
# The new app is copied and checked under a hidden name first, so a failed ditto never leaves /Applications empty.
NEW_APP="$APPS_DIR/.LightTable-new-$STAMP.app"
run ditto "$BUILT" "$NEW_APP" || die "ditto failed; the old app is untouched. Leftover copy: $NEW_APP (move it to the Trash by hand)."
run codesign --verify --deep --strict "$NEW_APP" || die "the copy failed codesign; the old app is untouched. Leftover copy: $NEW_APP"
if [ -d "$INSTALLED" ]; then
  run mv "$INSTALLED" "$TRASHED_OLD" || die "could not move the old app to the Trash; nothing installed. Leftover copy: $NEW_APP"
else
  echo "no app at $INSTALLED yet"
  TRASHED_OLD=""
fi
run mv "$NEW_APP" "$INSTALLED" || die "could not move the new app into place. Old app: ${TRASHED_OLD:-none}; new app: $NEW_APP. Put it in place with mv by hand."
run "$LSREGISTER" -f "$INSTALLED"
if [ -n "$TRASHED_OLD" ]; then
  run "$LSREGISTER" -u "$TRASHED_OLD" || echo "(lsregister -u on the trashed copy returned non-zero; harmless)"
fi

say "Verify install"
CODESIGN_RESULT="ok"
run codesign --verify --deep --strict "$INSTALLED" || CODESIGN_RESULT="FAILED"
CMP_RESULT="identical"
run cmp "$BUILT_BIN" "$INSTALLED_BIN" || CMP_RESULT="DIFFERENT"
[ "$DRY_RUN" = 1 ] && { CODESIGN_RESULT="(dry run)"; CMP_RESULT="(dry run)"; }

say "Cleanup (mv to Trash, never rm)"
run "$LSREGISTER" -u "$BUILT" || true
run mv "$DD" "$TRASH/dd-a$ALPHA-rel-$STAMP"
if [ "$MADE_WORKTREE" = 1 ]; then
  run mv "$WORKTREE" "$TRASH/lt-a$ALPHA-rel-$STAMP"
  run git -C "$REPO" worktree prune
else
  echo "left your worktree in place: $WORKTREE"
fi

[ "$DRY_RUN" = 1 ] && STATUS="DRY RUN OK (nothing changed)" || STATUS="INSTALLED"
[ "$CODESIGN_RESULT" = FAILED ] || [ "$CMP_RESULT" = DIFFERENT ] && STATUS="INSTALLED BUT VERIFY FAILED"
cat <<EOF

---- LightTable release report ----
alpha $ALPHA: $STATUS
commit:   $TARGET (main $MAIN_SHA)
app:      $INSTALLED (not launched)
sha256:   $SHA256
arch:     $ARCHS
codesign: $CODESIGN_RESULT
cmp:      $CMP_RESULT
old app:  ${TRASHED_OLD:-none}
scratch:  $(free_gb "$SCRATCH") GB free; dd and script-made worktree moved to the Trash
log:      $LOG
-----------------------------------
EOF
case "$STATUS" in *FAILED*) exit 1 ;; esac
exit 0
