#!/usr/bin/env python3
"""Fully automated Swoop E2E in a sandboxed login session.

Prerequisites: Swoop.app built (.build/Build/Products/Debug) and the harness built (build-harness.sh).
This script: launches the processes -> injects synthetic input (swoop-driver) -> asserts both logs -> prints a PASS/FAIL summary.
Coordinates: CG global coordinates (top-left origin, y down); harness/panel logs use cocoa coordinates (bottom-left origin) and need converting.
"""
import os, re, subprocess, sys, time

# Known hazard: a test instance launched with -SwoopEphemeralShelf looks identical to a
# normal instance; if it is left running, anything shelved afterwards in daily use silently
# fails to persist. Every exit path must kill the test instances.
import atexit
E2E = os.path.dirname(os.path.abspath(__file__))
# Only this checkout's binaries. A bare "Debug/Swoop.app" pattern would also
# kill other Debug instances of Swoop on the same Mac.
LOCAL_SWOOP_BIN = os.path.abspath(os.path.join(E2E, "..", ".build", "Build", "Products", "Debug", "Swoop.app/Contents/MacOS/Swoop"))
LOCAL_HANDTEST_BIN = os.path.abspath(os.path.join(E2E, "..", "handtest-build", "Swoop.app/Contents/MacOS/Swoop"))
LOCAL_HARNESS_BIN = os.path.abspath(os.path.join(E2E, "Harness.app/Contents/MacOS/Harness"))
def _cleanup_test_instances():
    # pkill -f takes a REGEX: a plus sign in a checkout path made every one of these match nothing,
    # so test instances were never killed and a later run silently reused a stale one
    # (found 2026-09-25). Escape the paths.
    for binary in (LOCAL_SWOOP_BIN, LOCAL_HANDTEST_BIN, LOCAL_HARNESS_BIN):
        subprocess.run(["pkill", "-f", re.escape(binary)], capture_output=True)
atexit.register(_cleanup_test_instances)

SWOOP_APP = os.path.join(E2E, "..", ".build", "Build", "Products", "Debug", "Swoop.app")
SWOOP_LOG = os.path.expanduser("~/Library/Containers/app.useswoop.swoop.dev/Data/Library/Logs/swoop.log")
HARNESS_LOG = os.path.join(E2E, "harness-run.log")
DRIVER = os.path.join(E2E, "swoop-driver")
# Test apps do not stay on disk (Spotlight should only find the
# release build); if they are missing, rebuild them in place with build-harness.sh (a few
# seconds), so an E2E run can start at any time.
if not os.path.isdir(os.path.join(E2E, "Harness.app")) or not os.path.exists(DRIVER):
    subprocess.run(["bash", os.path.join(E2E, "build-harness.sh")], check=True)
# The shelf lives on the MAIN display; every fixed coordinate below is derived from its size
# (read off the app's launch line once it is up). 745 was hard-coded for the laptop screen and
# silently sent every drag to the wrong place with an external display attached (2026-09-05).
SCREEN_W, SCREEN_H = 1147, 745

results = []

def sh(*args):
    subprocess.run(args, check=True, capture_output=True)

def drive(*args):
    subprocess.run([DRIVER, *[str(a) for a in args]], check=True, capture_output=True)

def read(path):
    try:
        with open(path) as f: return f.read()
    except FileNotFoundError:
        return ""

def swoop_log(): return read(SWOOP_LOG)
def harness_log(): return read(HARNESS_LOG)

def last_panel_frame(log):
    """Last shown/resized panel frame (cocoa) -> dict"""
    pat = re.compile(r"panel: (?:shown.*?frame|resized frame)=\{\{(-?[\d.]+), (-?[\d.]+)\}, \{([\d.]+), ([\d.]+)\}\}")
    matches = pat.findall(log)
    if not matches: return None
    x, y, w, h = map(float, matches[-1])
    return {"x": x, "y": y, "w": w, "h": h,
            "cx": x + w / 2, "cg_top": SCREEN_H - (y + h), "cg_cy": SCREEN_H - (y + h / 2)}

def assert_in(name, needle, hay, since=0):
    ok = needle in hay[since:]
    results.append((name, ok, needle))
    print(("  PASS  " if ok else "  FAIL  ") + name + ("" if ok else f"  (missing: {needle})"))
    return ok

def assert_not_in(name, needle, hay, since=0):
    ok = needle not in hay[since:]
    results.append((name, ok, needle))
    print(("  PASS  " if ok else "  FAIL  ") + name + ("" if ok else f"  (unexpected: {needle})"))
    return ok

def mark(log): return len(log)

HARNESS_ID = "app.useswoop.swoop.e2e-harness"
def front_app():
    """Bundle id of the frontmost app (the one that has keyboard focus)."""
    asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    info = subprocess.run(["lsappinfo", "info", "-only", "bundleid", asn], capture_output=True, text=True).stdout
    m = re.search(r'"CFBundleIdentifier"="([^"]+)"', info)
    return m.group(1) if m else info.strip()

def assert_front_is_harness(name):
    front = front_app()
    ok = front == HARNESS_ID
    results.append((name, ok, front))
    print(("  PASS  " if ok else "  FAIL  ") + name + ("" if ok else f"  (frontmost: {front})"))

# ── Setup ─────────────────────────────────────────────────────────────────
print("== setup ==")
_cleanup_test_instances()
time.sleep(1)
open(SWOOP_LOG, "w").close()
open(HARNESS_LOG, "w").close()
sh("open", SWOOP_APP, "--args", "-SwoopEphemeralShelf", "1")
# The backdrop (a plain window over the right half) is a safety net: a drop that misses the
# shelf lands on it and is refused, instead of falling onto the desktop, where Finder MOVES the
# payload file out of the repo (it happened to payload/photo.png on 2026-09-25).
sh("open", os.path.join(E2E, "Harness.app"), "--args", "backdrop")
time.sleep(3)

cf = re.search(r"contentFrame=\((-?\d+),(-?\d+),(\d+),(\d+)\)", harness_log())
if not cf:
    print("FATAL: harness not ready"); sys.exit(1)
hx, hy, hw, hh = map(int, cf.groups())
# cocoa: target y hy..hy+100, source3 +100..+200, source1 +200..+300
CX = hx + hw // 2
SRC1 = (CX, SCREEN_H - (hy + 250))
SRC3 = (CX, SCREEN_H - (hy + 150))
TARGET = (CX, SCREEN_H - (hy + 50))
print(f"harness ready src1={SRC1} src3={SRC3} target={TARGET}")
assert_in("app launched in sandbox", "sandbox=true", swoop_log())
_screens = re.search(r"screens=\[(\d+)x(\d+)", swoop_log())
if _screens:
    SCREEN_W, SCREEN_H = int(_screens.group(1)), int(_screens.group(2))
    # Re-derive the harness rows in the real coordinate space.
    SRC1 = (CX, SCREEN_H - (hy + 250))
    SRC3 = (CX, SCREEN_H - (hy + 150))
    TARGET = (CX, SCREEN_H - (hy + 50))
print(f"main display {SCREEN_W}x{SCREEN_H}")
# Where the empty shelf appears when summoned: vertically centred on the main display's
# right edge; 84pt in from the edge is the middle of the 168-wide upright shelf.
SHELF_X, SHELF_Y = SCREEN_W - 84, SCREEN_H // 2

# Card layout constants (kept in sync with ItemCardView/ShelfContentView):
# top padding 10, card height 184, gap 10, footer 36
CARD_H, CARD_GAP, LIST_TOP = 184, 10, 10

def row_center(row_index):
    """CG centre of the Nth card (0-based) in the current panel"""
    f = last_panel_frame(swoop_log())
    assert f, "panel frame unknown"
    return (f["cx"], f["cg_top"] + LIST_TOP + (CARD_H + CARD_GAP) * row_index + CARD_H / 2)

# ── Scenario 1: auto-appear on drag + single-file drop (incl. the drop race) ──
print("== S1: auto-appear + single-file drop ==")
m = mark(swoop_log())
# Drag to the predicted panel centre first (the panel appears vertically centred on the right edge; an empty panel is 166 tall)
drive("drag", SRC1[0], SRC1[1], SHELF_X, SHELF_Y, 40, 30)
time.sleep(2)
log = swoop_log()
assert_in("S1 file drag detected", "drag: file drag confirmed", log, m)
assert_in("S1 panel slides in automatically", "panel: shown reason=drag", log, m)
assert_in("S1 drop lands in the panel", "panel: performDragOperation urls=1", log, m)
assert_in("S1 single file shelved", "shelf: added 1 file(s) [photo.png]", log, m)
assert_not_in("S1 race fix (does not hide while it has content)", "panel: hidden", log, m)
# The drag starts in the harness, so the harness is frontmost; the shelf sliding in and taking
# the drop must not take keyboard focus from it.
assert_front_is_harness("S1 the shelf did not take keyboard focus")

# ── Scenario 2: multi-select drop becomes a stack ────────────────────────
print("== S2: three files dropped become one stack ==")
m = mark(swoop_log())
f = last_panel_frame(swoop_log())
drive("drag", SRC3[0], SRC3[1], f["cx"], f["cg_cy"], 40, 30)
time.sleep(2)
log = swoop_log()
assert_in("S2 three files form one stack", "shelf: added 3 file(s)", log, m)
assert_in("S2 two entries on the shelf", "entries=2", log, m)

# ── Scenario 3: hotkey show/hide (⌥⌘S, keycode of S = 1) ────────────────
print("== S3: hotkey toggle ==")
m = mark(swoop_log())
drive("key", 1, "cmd", "opt")
time.sleep(1.2)
log = swoop_log()
assert_in("S3 hotkey fired", "hotkey: toggle", log, m)
assert_in("S3 panel hidden", "panel: hidden reason=toggle", log, m)
m = mark(swoop_log())
drive("key", 1, "cmd", "opt")
time.sleep(1.2)
log = swoop_log()
assert_in("S3 panel shown again", "panel: shown reason=toggle", log, m)

# ── Scenario 4: single-item drag-out + remove on drag-out ────────────────
# Since 2026-09-30 a plain drag on an unselected card takes the whole shelf, so taking just
# one card out of two is click first, then drag.
print("== S4: click, then drag one card out of two -> only it leaves + auto-remove ==")
m = mark(swoop_log()); hm = mark(harness_log())
r = row_center(0)  # first row = the single-file entry
drive("click", r[0], r[1])
time.sleep(0.8)
drive("drag", r[0], r[1], TARGET[0], TARGET[1], 40, 30)
time.sleep(2)
log = swoop_log(); hlog = harness_log()
assert_in("S4 the click selected the card", "item: selected 1 (click)", log, m)
assert_front_is_harness("S4 clicking and dragging a card did not take keyboard focus")
assert_in("S4 dragged out 1 item", "dragout: begin 1 item(s)", log, m)
assert_not_in("S4 a selected card does not take the whole shelf", "whole shelf", log, m)
assert_in("S4 target received the file", 'target: RECEIVED ["photo.png"]', hlog, hm)
assert_in("S4 removed on drag-out, the stack stays", "shelf: settle drag-out left=1 stayed=1", log, m)

# ── Scenario 5: whole-stack drag-out + empty shelf auto-hides ────────────
print("== S5: whole stack dragged out at once + empty shelf auto-hides ==")
m = mark(swoop_log()); hm = mark(harness_log())
r = row_center(0)  # now first row = the three-file stack
drive("drag", r[0], r[1], TARGET[0], TARGET[1], 40, 30)
time.sleep(2.5)
log = swoop_log(); hlog = harness_log()
assert_in("S5 whole stack dragged out, 3 items", "dragout: begin 3 item(s)", log, m)
assert_in("S5 target received 3 files", 'target: RECEIVED ["a.txt", "b.md", "c.log"]', hlog, hm)
assert_in("S5 empty shelf auto-hides", "panel: hidden", log, m)

# ── Scenario 6: manual remove (hover ✕) + clear all ──────────────────────
print("== S6: hover ✕ manual remove ==")
m = mark(swoop_log())
drive("drag", SRC1[0], SRC1[1], SHELF_X, SHELF_Y, 40, 30)
time.sleep(2)
r = row_center(0)
drive("move", r[0], r[1])
time.sleep(0.8)
f = last_panel_frame(swoop_log())
btn = (f["x"] + 12 + 2 + 10, r[1] - CARD_H / 2 + 12)  # ✕ at the card's top-left: list left inset 12 + button x 2 + radius 10
drive("click", btn[0], btn[1])
time.sleep(1.5)
log = swoop_log()
assert_in("S6 ✕ button hit", "item: remove button clicked", log, m)
assert_in("S6 manual remove took effect", "shelf: removed 1 entr", log, m)

print("== S7: clear all (footer Clear) ==")
m = mark(swoop_log())
drive("drag", SRC3[0], SRC3[1], SHELF_X, SHELF_Y, 40, 30)
time.sleep(2)
f = last_panel_frame(swoop_log())
clear_btn = (f["x"] + f["w"] - 29, f["cg_top"] + f["h"] - 18)
drive("click", clear_btn[0], clear_btn[1])
time.sleep(1.5)
log = swoop_log()
assert_in("S7 clear all", "shelf: cleared", log, m)

# ── Scenario 8: modifier semantics (mask filtering: ⌥->copy=1, ⌘->generic=4, default includes move) ──
print("== S8: modifier semantics (source mask filtering) ==")
m = mark(swoop_log()); hm = mark(harness_log())
drive("drag", SRC1[0], SRC1[1], SHELF_X, SHELF_Y, 40, 30)
time.sleep(2)
r = row_center(0)
drive("drag", r[0], r[1], TARGET[0], TARGET[1], 40, 30)   # no modifier
time.sleep(2)
hlog = harness_log()
# For a sandboxed source dragging across apps, the system strips move/link/delete; Finder
# semantics ride on generic(4) (Finder performs its default on generic: move within a volume,
# copy across volumes), and copy(1) is what ⌥ builds on.
default_mask = re.findall(r"target: draggingEntered mask=(\d+)", hlog[hm:])
ok = bool(default_mask) and int(default_mask[-1]) & 4 and int(default_mask[-1]) & 1
results.append(("S8 default mask includes generic+copy", bool(ok), "mask"))
print(("  PASS  " if ok else "  FAIL  ") + f"S8 default mask includes generic+copy (mask={default_mask[-1] if default_mask else '?'})")

hm = mark(harness_log())
drive("drag", SRC1[0], SRC1[1], SHELF_X, SHELF_Y, 40, 30)
time.sleep(2)
r = row_center(0)
drive("drag", r[0], r[1], TARGET[0], TARGET[1], 40, 30, "opt")  # ⌥ forces copy
time.sleep(2)
hlog = harness_log()
opt_mask = re.findall(r"target: draggingEntered mask=(\d+)", hlog[hm:])
ok = bool(opt_mask) and int(opt_mask[-1]) == 1
results.append(("S8 ⌥ filters the mask to copy", bool(ok), "mask"))
print(("  PASS  " if ok else "  FAIL  ") + f"S8 ⌥ filters the mask to copy (mask={opt_mask[-1] if opt_mask else '?'})")

# ── Scenario 9: a plain drag on an unselected card takes the whole shelf (2026-09-30) ──
print("== S9: plain drag on an unselected card takes the whole shelf ==")
m = mark(swoop_log()); hm = mark(harness_log())
drive("drag", SRC1[0], SRC1[1], SHELF_X, SHELF_Y, 40, 30)
time.sleep(2)
f = last_panel_frame(swoop_log())
drive("drag", SRC3[0], SRC3[1], f["cx"], f["cg_cy"], 40, 30)
time.sleep(2)
log = swoop_log()
assert_in("S9 two entries aboard", "entries=2", log, m)
r = row_center(0)
hm = mark(harness_log()); m2 = mark(swoop_log())
drive("drag", r[0], r[1], TARGET[0], TARGET[1], 40, 30)
time.sleep(2.5)
log = swoop_log(); hlog = harness_log()
assert_in("S9 the unselected card took the whole shelf", "dragout: unselected card — whole shelf (2 entries)", log, m2)
assert_in("S9 target received all four files", 'target: RECEIVED ["a.txt", "b.md", "c.log", "photo.png"]', hlog, hm)
assert_in("S9 everything left the shelf", "shelf: settle drag-out left=4 stayed=0", log, m2)
assert_in("S9 empty shelf auto-hides", "panel: hidden", log, m2)

# ── Scenario 10: a drop of a file already aboard is answered, not skipped silently (2026-09-25) ──
print("== S10: duplicate drop names the card it hit ==")
m = mark(swoop_log())
drive("drag", SRC1[0], SRC1[1], SHELF_X, SHELF_Y, 40, 30)
time.sleep(2)
f = last_panel_frame(swoop_log())
drive("drag", SRC1[0], SRC1[1], f["cx"], f["cg_cy"], 40, 30)
time.sleep(2)
log = swoop_log()
assert_in("S10 first drop shelved", "shelf: added 1 file(s) [photo.png] entries=1", log, m)
assert_in("S10 each arrival logs how old its file is", "shelf: file age [", log, m)
assert_in("S10 the second drop names the card it hit", 'already on shelf — matched #1 of 1 "photo.png"', log, m)

# ── Scenario 12: the catch band — a near miss left of the shelf still lands (2026-09-25) ──
print("== S12: catch band beside the shelf ==")
f = last_panel_frame(swoop_log())
m = mark(swoop_log()); hm = mark(harness_log())
# 20pt short of the shelf's left edge: inside the 28pt band (baseline screen).
drive("drag", SRC3[0], SRC3[1], f["x"] - 20, f["cg_cy"], 40, 30)
time.sleep(2)
log = swoop_log()
assert_in("S12 a drop 20pt left of the shelf is caught by the band", "panel: caught in band", log, m)
assert_in("S12 and it lands on the shelf", "shelf: added 3 file(s)", log, m)
# Control: 70pt short is outside the band and must NOT be caught (it lands on the backdrop,
# which refuses it).
f = last_panel_frame(swoop_log())
m = mark(swoop_log())
drive("drag", SRC1[0], SRC1[1], f["x"] - 70, f["cg_cy"], 40, 30)
time.sleep(2)
log = swoop_log()
assert_not_in("S12 control: 70pt short is not caught", "panel: caught in band", log, m)
assert_not_in("S12 control: and nothing is dropped on the shelf", "panel: performDragOperation", log, m)

# ── Summary ──────────────────────────────────────────────────────────────
print("\n== SUMMARY ==")
failed = [name for name, ok, _ in results if not ok]
print(f"{len(results) - len(failed)}/{len(results)} PASS")
if failed:
    print("FAILED: " + "; ".join(failed))
    sys.exit(1)
print("ALL PASS")
