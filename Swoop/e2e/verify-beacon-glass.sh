#!/bin/bash
# Compile and run the on-screen material verification of the drop plate once, then compare.
# bash, not zsh: zsh does not word-split unquoted variables, so a compile list written as
# "one variable holding several paths" is treated as a single file name in zsh.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../Sources"
OUT="${1:-$HERE/../../screenshots/beacon-glass-live}"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

mkdir -p "$OUT"

# Whole folders, not a hand-kept list: the list here missed Support/ShelfScale.swift the day
# after this script was written (DragMonitor started using it), and the tool stayed broken for
# a month without anyone noticing (found 2026-09-25). Everything except App/, which imports
# packages bare swiftc cannot resolve; the two App/ files the plate needs are named.
SOURCES=(
  "$HERE/verify-beacon-glass.swift"
  "$SRC/App/StatusDropBeacon.swift"
  "$SRC/App/StatusItemGlyph.swift"
  "$SRC"/Drag/*.swift
  "$SRC"/Panel/*.swift
  "$SRC"/Shelf/*.swift
  "$SRC"/Support/*.swift
  "$SRC"/Views/*.swift
)

echo "== compile =="
swiftc -D DEBUG -parse-as-library -o "$SCRATCH/verify-beacon-glass" "${SOURCES[@]}"

echo "== run (a plate briefly appears in the bottom-right corner of the screen, about 2 s) =="
SWOOP_APP_SUPPORT="$SCRATCH/appsupport" "$SCRATCH/verify-beacon-glass" "$OUT"

echo "== compare =="
python3 "$HERE/compare-beacon-glass.py" "$OUT"
