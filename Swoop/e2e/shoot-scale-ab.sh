#!/bin/bash
# A/B comparison renders for the shelf scaling with the screen (feedback from daily use,
# 2026-08-25: the shelf is too small on an external display).
#
# Both sides compile **the same source and the same render script**; the only variable is
# SWOOP_SCALE — i.e. "how big is this screen". The base tier is the laptop screen (1147×719,
# factor 1.0; every number ever verified from a capture was accepted at this tier and must not
# change by a single pixel); the external tier is the external display (1920×1050, factor 1.6166).
#
# Why not open a baseline in a git worktree: this time the variable is not the code but the
# screen. Capturing the base tier with old code would introduce a second variable. The point of
# the base tier is precisely "new code on the old screen must match old code pixel for pixel", so
# it must be captured by the **new code** and then compared against the old baseline images.
#
# bash, not zsh: zsh does not word-split unquoted variables.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
S="$HERE/../Sources"
OUT="${1:-$ROOT/screenshots/scale-ab}"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

# Every non-App source (App/ pulls in SPM packages bare swiftc cannot resolve) plus the one
# App file the panel needs. Globs, not a hand-kept list: the list missed two new files on
# 2026-09-05 and the script died at compile time.
COMMON=("$S/App/StatusItemGlyph.swift" "$S"/Drag/*.swift "$S"/Panel/*.swift "$S"/Shelf/*.swift "$S"/Support/*.swift "$S"/Views/*.swift)

for script in render-panel-audit render-horizontal-audit; do
  echo "== compile $script =="
  swiftc -D DEBUG -parse-as-library -o "$SCRATCH/$script" "$HERE/$script.swift" "${COMMON[@]}" \
    2>&1 | grep -E "error:" && exit 1 || true
  for tier in base:1.0 external:1.6166; do
    name="${tier%%:*}"; factor="${tier##*:}"
    echo "-- $script @ $name (factor $factor)"
    mkdir -p "$OUT/$name/$script"
    SWOOP_SCALE="$factor" SWOOP_APP_SUPPORT="$SCRATCH/as-$name-$script" \
      "$SCRATCH/$script" "$OUT/$name/$script" 2>&1 | tail -2
  done
done

echo
echo "== size comparison =="
python3 - "$OUT" <<'PY'
import sys, pathlib
from PIL import Image
out = pathlib.Path(sys.argv[1])
for script in ["render-panel-audit", "render-horizontal-audit"]:
    for stem in sorted((out / "base" / script).glob("*.png"))[:3]:
        other = out / "external" / script / stem.name
        if not other.exists():
            continue
        a, b = Image.open(stem).size, Image.open(other).size
        print(f"{script}/{stem.name:38s} base {a[0]}×{a[1]}  →  external {b[0]}×{b[1]}")
PY
PY_DONE=1
