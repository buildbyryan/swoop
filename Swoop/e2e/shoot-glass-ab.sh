#!/bin/bash
# A/B renders for glass/highlight changes: capture one set from the current working tree and one
# from HEAD, both compiled with the same render script.
#
# Why capture this way (2026-08-05): judging whether a visual change works needs before-change
# images of the same kind for comparison, and "before" cannot come from memory or old files — old
# images may have been produced by an older render script with a different scene matrix, so
# comparing them proves nothing. Instead, open an unmodified copy of the source in a git worktree
# and compile it with **this** render script: the measuring instrument is identical on both sides,
# and only production code is the variable.
#
# Output always lands inside the project (screenshots/ is excluded by .gitignore: not committed,
# but persistent). It used to go to the system temp directory, where the baseline and the scripts
# vanished as soon as the process exited, and rebuilding took minutes of compiling plus 40 captures.
set -e
cd "$(dirname "$0")/../.."          # project root

AFTER_DIR="screenshots/panel-168/glass"
BEFORE_DIR="screenshots/panel-168/glass-baseline"
WT=".git/swoop-ab-worktree"         # kept inside .git so it neither clutters the working tree nor gets committed by mistake
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

export SWOOP_APP_SUPPORT="$WORK/Application Support"
export SWOOP_PROBE_HOME="$WORK"
mkdir -p "$SWOOP_APP_SUPPORT"

rm -rf "$WT"; git worktree prune
git worktree add --detach "$WT" HEAD >/dev/null 2>&1
echo "baseline worktree @ HEAD ✓"

build() {   # $1 = source root (containing Sources/), $2 = output binary
  local S="$1/Sources"
  # Globs, not a hand-kept list (see shoot-scale-ab.sh, 2026-09-05).
  swiftc -D DEBUG -parse-as-library -o "$2" Swoop/e2e/render-glass-audit.swift \
    "$S"/Drag/*.swift "$S"/Panel/*.swift "$S"/Shelf/*.swift "$S"/Support/*.swift "$S"/Views/*.swift 2>&1 \
    | grep -E "error:" && exit 1 || true
}

echo "== compile after (current working tree) =="; build "Swoop" "$WORK/after"
echo "== compile before (HEAD) =="            ; build "$WT/Swoop" "$WORK/before"

rm -f "$AFTER_DIR"/*.png "$BEFORE_DIR"/*.png 2>/dev/null || true
mkdir -p "$AFTER_DIR" "$BEFORE_DIR"
"$WORK/after"  "$AFTER_DIR"
"$WORK/before" "$BEFORE_DIR"

rm -rf "$WT"; git worktree prune
echo
python3 Swoop/e2e/diff-highlight.py "$AFTER_DIR" "$BEFORE_DIR"
