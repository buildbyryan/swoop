#!/usr/bin/env python3
"""Quantify the signal strength of the drop highlight.

Answers a question an off-screen render cannot, but a decision depends on: **is this state cue actually visible?**
Compares the off / on renders of the same scene pixel by pixel and reports the luminance difference (0–255 levels).
Rule of thumb: on large smooth areas the eye picks up about 1–2 levels; on thin edges it is more sensitive.

Promoted to a permanent tool on 2026-08-05 (it used to be a throwaway script in the system temp directory that
vanished together with the baseline renders when the process exited; rebuilding it cost minutes of compiling
plus 40 captures).

Usage:
    python3 diff-highlight.py <after-dir> [before-baseline-dir]

One directory = measure that directory alone; two = print a side-by-side before/after table.
Images must come in ...-off.png / ...-on.png pairs.
"""
import json
import os
import sys

import numpy as np
from PIL import Image

RIM_PT = 3.0          # width of the "rim" band, in points


def geometry(directory):
    """Canvas and panel sizes as the render script wrote them (panel-sizes.json, 2026-09-25).

    This file used to carry its own copy of the panel heights and missed the build 49 change
    (one card 194 → 166), so the crop took in backdrop and the rim numbers were diluted.
    Renders from before the sidecar existed fall back to the old constants, with a warning.
    """
    path = os.path.join(directory, "panel-sizes.json")
    if os.path.exists(path):
        with open(path) as f:
            g = json.load(f)
        return g["canvas"][0], g["canvas"][1], g["panelW"], g["panelH"]
    print(f"warning: {directory} has no panel-sizes.json — assuming pre-build-49 sizes", file=sys.stderr)
    return 460.0, 300.0, 168.0, {"empty": 166.0, "onecard": 194.0}


def luminance(path):
    a = np.asarray(Image.open(path).convert("RGB"), dtype=np.float64)
    return 0.2126 * a[:, :, 0] + 0.7152 * a[:, :, 1] + 0.0722 * a[:, :, 2]


def panel_box(img_h, img_w, seat, geo):
    """Pixel extent of the panel within the render.

    Key point (learned 2026-08-05): the panel height changes with the shelf state
    (empty 166 / one card 194), so the crop must follow. Cropping at a fixed height
    lets the empty shelf include backdrop outside the panel, which distorts the rim
    numbers outright — it once led to the false conclusion that the empty shelf's
    rim signal was only half of the one-card case.
    """
    canvas_w, canvas_h, panel_w, panel_h = geo
    s = img_w / canvas_w                      # pixels per point (2 on retina)
    h = panel_h[seat]
    x0 = int(round((canvas_w - panel_w) * s))
    y0 = int(round((canvas_h - h) / 2 * s))
    y1 = int(round(((canvas_h - h) / 2 + h) * s))
    return slice(y0, y1), slice(x0, img_w), s


def seat_of(name):
    for seat in ("empty", "onecard"):
        if f"-{seat}-" in name:
            return seat
    return "onecard"                          # legacy names (no seat segment) are always one card


def measure(directory):
    out = {}
    if not os.path.isdir(directory):
        return out
    geo = geometry(directory)
    for f in sorted(os.listdir(directory)):
        if not f.endswith("-off.png"):
            continue
        on = os.path.join(directory, f[:-8] + "-on.png")
        if not os.path.exists(on):
            continue
        off_lum, on_lum = luminance(os.path.join(directory, f)), luminance(on)
        ys, xs, s = panel_box(*off_lum.shape, seat_of(f), geo)
        diff = np.abs(on_lum[ys, xs] - off_lum[ys, xs])
        r = max(1, int(round(RIM_PT * s)))
        rim = np.ones(diff.shape, bool)
        rim[r:-r, r:-r] = False
        key = f[:-8].replace("glass-", "")
        out[key] = (diff.mean(), diff.max(), diff[rim].mean())
    return out


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    after = measure(sys.argv[1])
    before = measure(sys.argv[2]) if len(sys.argv) > 2 else {}
    if not after:
        sys.exit(f"no off/on image pairs to compare: {sys.argv[1]}")

    if before:
        print(f"{'scene':<26} | {'pre mean':>9} {'rim':>7} | {'post mean':>9} {'rim':>7} | change")
        print("-" * 88)
        for k in sorted(set(before) | set(after)):
            am, _, ar = after.get(k, (float("nan"),) * 3)
            if k not in before:
                print(f"{k:<26} | {'(new scene)':>18} | {am:9.2f} {ar:7.2f} | —")
                continue
            bm, _, br = before[k]
            print(f"{k:<26} | {bm:9.2f} {br:7.2f} | {am:9.2f} {ar:7.2f} |"
                  f" mean ×{am / bm:.1f} rim ×{ar / br:.1f}")
    else:
        print(f"{'scene':<26} | {'mean':>8} {'max':>8} {'rim':>9}")
        print("-" * 58)
        for k in sorted(after):
            m, mx, rim = after[k]
            print(f"{k:<26} | {m:8.2f} {mx:8.2f} {rim:9.2f}")

    print("\nUnit = 0–255 luminance levels. On large smooth areas the eye picks up about 1–2 levels; thin edges are more sensitive.")


if __name__ == "__main__":
    main()
