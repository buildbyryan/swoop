#!/usr/bin/env python3
"""Subtract the screen captures from verify-beacon-glass channel by channel to decide whether the drop plate is really translucent.

Comparison rule: never use PIL's ImageChops.getbbox() to test equality — since Pillow 10 it looks only at the alpha
channel of RGBA images by default and reports two clearly different images as "identical". Everything here is numpy, per channel.

Criterion 1 · translucency: the **mean difference** of the blank band inside the plate (below the caret, above the text)
between the warm-backdrop and cool-backdrop captures. Both thresholds come from measurements, not guesses:
  the custom-drawn plate of v0.8.0 build 35 (NSColor(white:alpha: 0.96)) read 6.2–7.2 — exactly 4% of the 176 backdrop
  difference, i.e. the little that alpha 0.96 lets through; to the eye it is white plastic sitting on a coloured background.
  With system glass the same ruler reads 69–117. The mutation test compiled an unmodified copy of the sources from a
  git worktree against the same harness; all four groups went red.
Criterion 2 · the plate is really in the picture: plate and surroundings must differ clearly. This guards against
"a junk capture taken as evidence" — two versions of the plate's off-screen render script each produced images with
nothing but a line of text, and the built-in probe read "the two junk images are identical" as a conclusion.
"""
import sys, pathlib, re
import numpy as np
from PIL import Image

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")

OPAQUE_MAX = 10.0     # mean difference at or below this = an opaque colour plate
GLASS_MIN = 30.0      # mean difference reaching this = the backdrop colour really shows through
PLATE_VS_BACKDROP_MIN = 25.0   # minimum absolute colour difference between plate and surroundings = the plate is really in the picture

text = (out / "geometry.txt").read_text()
common = dict(re.findall(r"^(\w+)=(.+)$", text.split("[")[0], re.M))
caret = int(common["caret_height"])
scale = int(float(common["backdrop_scale"]))

sections = {}
for name, body in re.findall(r"^\[(\w+)\]\n((?:\w+=.+\n?)+)", text, re.M):
    sections[name] = dict(re.findall(r"^(\w+)=(.+)$", body, re.M))
if not sections:
    sys.exit("geometry.txt has no position sections; run verify-beacon-glass.sh first")

failures, rows = [], []
for path in sorted(out.glob("live-*-on-warm.png")):
    stem = path.name[: -len("-on-warm.png")]
    pos = stem.split("-")[1]
    if pos not in sections:
        failures.append(f"{stem}: geometry.txt has no [{pos}] section")
        continue
    cool_path = out / f"{stem}-on-cool.png"
    if not cool_path.exists():
        failures.append(f"{stem}: the cool-backdrop capture is missing, no pair")
        continue

    px, py, pw, ph = (int(v) for v in sections[pos]["plate_in_capture"].split(","))
    warm = np.asarray(Image.open(path).convert("RGB"), dtype=np.int16)
    cool = np.asarray(Image.open(cool_path).convert("RGB"), dtype=np.int16)
    if warm.shape != cool.shape:
        failures.append(f"{stem}: capture sizes differ {warm.shape} vs {cool.shape}")
        continue
    diff = np.abs(warm - cool).max(axis=2)

    def crop(img, x0, y0, x1, y1):
        a = img[(py + y0) * scale:(py + y1) * scale, (px + x0) * scale:(px + x1) * scale]
        return a if a.size else np.zeros((1, 1) + img.shape[2:], dtype=img.dtype)

    inner = crop(diff, 12, caret + 2, pw - 12, ph - 26)     # main criterion: the blank band inside the plate
    whole = crop(diff, 2, caret + 1, pw - 2, ph - 1)
    outside = crop(diff, -30, -20, -6, ph + 20)             # pure backdrop, must differ a lot

    # Criterion 2: within one capture, the plate's blank band vs the pure backdrop strip just left of it.
    plate_rgb = crop(warm, 12, caret + 2, pw - 12, ph - 26).reshape(-1, 3).mean(axis=0)
    back_rgb = crop(warm, -30, -20, -6, ph + 20).reshape(-1, 3).mean(axis=0)
    presence = float(np.abs(plate_rgb - back_rgb).max())

    mean = float(inner.mean())
    verdict = ("opaque (known visual pitfall)" if mean <= OPAQUE_MAX
               else "translucent (glass)" if mean >= GLASS_MIN else "inconclusive")
    rows.append(f"{stem:34s} band {mean:6.2f} | plate {whole.mean():6.2f} "
                f"| backdrop {outside.mean():6.2f} | presence {presence:5.1f} | {verdict}")

    # The backdrop control is this ruler's own sanity check: if the two captures never changed backdrop, no reading means anything.
    if outside.mean() < 100:
        failures.append(f"{stem}: backdrop differs by only {outside.mean():.1f}; the two captures never really changed backdrop, this group is void")
    if presence < PLATE_VS_BACKDROP_MIN:
        failures.append(f"{stem}: plate and backdrop differ by only {presence:.1f}; there is no plate in the picture, this group is junk")
    elif mean < GLASS_MIN:
        failures.append(f"{stem}: the plate's blank band differs by only {mean:.2f} (need ≥{GLASS_MIN:.0f}); this plate is opaque")

print("\n".join(rows))
print()
for name, sec in sections.items():
    print(f"[{name}] plate width {sec['plate_width']}, caret offset {sec['caret_offset']}")
print()
if failures:
    print("FAIL")
    for f in failures:
        print("  -", f)
    sys.exit(1)
print(f"PASS — all {len(rows)} groups are translucent, and every capture really contains the plate")
