#!/usr/bin/env python3
"""Does the menu-bar icon really highlight while its menu is open?

Comparison rule: no ImageChops.getbbox(); numpy, per channel.
Criterion: the per-channel mean difference of the icon's cell between the "highlighted" and "idle" captures.

The threshold of 10 is bracketed by real readings from both ends (2026-08-26, macOS 26, light appearance):
  highlighted     -> 21.30, two thirds of the pixels changed
  not highlighted -> 0.00 (mutation test: highlight(true) in the harness changed to false)
The first version set the threshold to 40 and claimed it was measured; that was wrong — it was estimated from a
"white glyph inverted on a blue background" model, whereas on macOS 26 the actual highlight style is **a light rounded
backing that appears behind the icon**; the glyph itself does not invert, so the difference is milder than imagined.
The readings came later, and only then did the threshold have a basis.
"""
import sys, pathlib, re
import numpy as np
from PIL import Image

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
INVERT_MIN = 10.0        # minimum per-channel mean difference of the changed cell
MAX_BAND_PT = 70         # a changed region wider than this means something else on screen moved (the clock ticking a minute, etc.)

geo = dict(re.findall(r"^(\w+)=(.+)$", (out / "geometry.txt").read_text(), re.M))
cap_w = int(geo["capture_size"].split(",")[0])

idle = np.asarray(Image.open(out / "menubar-idle.png").convert("RGB"), dtype=np.int16)
hot = np.asarray(Image.open(out / "menubar-highlighted.png").convert("RGB"), dtype=np.int16)
if idle.shape != hot.shape:
    sys.exit(f"capture sizes differ: {idle.shape} vs {hot.shape}")
scale = round(idle.shape[1] / cap_w)

diff = np.abs(idle - hot).max(axis=2)
cols = diff.max(axis=0)                       # max difference per column
changed = np.where(cols > 20)[0]

fail = []
if geo.get("is_template") != "true":
    fail.append("the glyph is not a template image, so the system will not render a highlighted state for it")

if changed.size == 0:
    print("no column in the whole menu bar changed — the icon did not highlight while the menu was open")
    fail.append("the whole menu bar is pixel-identical before and after highlighting")
    band_mean = 0.0
else:
    x0, x1 = int(changed.min()), int(changed.max()) + 1
    band = diff[:, x0:x1]
    band_mean = float(band.mean())
    band_pt = (x1 - x0) / scale
    print(f"changed cell: x {x0 // scale}–{x1 // scale} points within the capture, {band_pt:.0f}pt wide")
    print(f"per-channel mean difference of that cell {band_mean:.2f}; pixels differing by >20: {100.0 * (band > 20).mean():.1f}%")
    if band_pt > MAX_BAND_PT:
        fail.append(f"changed region is {band_pt:.0f}pt wide, more than one icon should be"
                    f" — something else on screen moved; this reading does not count, rerun")
    elif band_mean < INVERT_MIN:
        fail.append(f"the changed cell differs by only {band_mean:.2f} (need ≥{INVERT_MIN:.0f})"
                    f" — the icon did not highlight while the menu was open")

print(f"glyph isTemplate = {geo.get('is_template')}")
if fail:
    print("\nFAIL")
    for f in fail:
        print("  -", f)
    sys.exit(1)
print("\nPASS — the icon really highlighted while the menu was open")
