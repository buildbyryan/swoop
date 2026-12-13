#!/bin/bash
# Compile and run the on-screen verification of the menu-bar glyph once, then compare.
# bash, not zsh: zsh does not word-split unquoted variables.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/../../screenshots/statusitem-glyph-live}"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$OUT"

echo "== compile =="
swiftc -parse-as-library -o "$SCRATCH/verify-statusitem-glyph" \
  "$HERE/verify-statusitem-glyph.swift" "$HERE/../Sources/App/StatusItemGlyph.swift"

echo "== run (an extra tray icon briefly appears in the menu bar, about 2 s) =="
"$SCRATCH/verify-statusitem-glyph" "$OUT"

echo "== compare =="
python3 "$HERE/compare-statusitem-glyph.py" "$OUT"
