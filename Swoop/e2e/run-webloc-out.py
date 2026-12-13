#!/usr/bin/env python3
"""On-device E2E for snippet drops: a webloc dragged out carries a dual identity (synthetic input takes over the mouse; run only when nobody is using the Mac).

Flow: isolated instance (-SwoopEphemeralShelf) -> ⌥⌘S summons the panel -> the harness urlsrc drags a URL onto the shelf
(materialising a .webloc link card) -> the link card is dragged to the harness target -> assert the real drag session carries
file-url + public.url + url-name + plain text at once; then repeat with photo.png as a control and assert a plain file
drags out with zero added flavors (dual=0). The screen height is read dynamically from the Swoop log's screens=[WxH], not hard-coded.
"""
import os, re, subprocess, sys, time

import atexit
E2E = os.path.dirname(os.path.abspath(__file__))
# Only this checkout's binaries. A bare "Debug/Swoop.app" pattern would also
# kill other Debug instances of Swoop on the same Mac.
LOCAL_SWOOP_BIN = os.path.abspath(os.path.join(E2E, "..", ".build", "Build", "Products", "Debug", "Swoop.app/Contents/MacOS/Swoop"))
LOCAL_HANDTEST_BIN = os.path.abspath(os.path.join(E2E, "..", "handtest-build", "Swoop.app/Contents/MacOS/Swoop"))
LOCAL_HARNESS_BIN = os.path.abspath(os.path.join(E2E, "Harness.app/Contents/MacOS/Harness"))
def _cleanup_test_instances():
    subprocess.run(["pkill", "-f", LOCAL_SWOOP_BIN], capture_output=True)
    subprocess.run(["pkill", "-f", LOCAL_HANDTEST_BIN], capture_output=True)
    subprocess.run(["pkill", "-f", LOCAL_HARNESS_BIN], capture_output=True)
atexit.register(_cleanup_test_instances)

SWOOP_APP = os.path.join(E2E, "..", ".build", "Build", "Products", "Debug", "Swoop.app")
SWOOP_LOG = os.path.expanduser("~/Library/Containers/app.useswoop.swoop.dev/Data/Library/Logs/swoop.log")
HARNESS_LOG = os.path.join(E2E, "harness-run.log")
DRIVER = os.path.join(E2E, "swoop-driver")

results = []

def sh(*args): subprocess.run([str(a) for a in args], check=True, capture_output=True)
def drive(*args): sh(DRIVER, *args)

def read(path):
    try:
        with open(path) as f: return f.read()
    except FileNotFoundError:
        return ""

def swoop_log(): return read(SWOOP_LOG)
def harness_log(): return read(HARNESS_LOG)
def mark(log): return len(log)

def assert_in(name, needle, hay, since=0):
    ok = needle in hay[since:]
    results.append((name, ok))
    print(("  PASS  " if ok else "  FAIL  ") + name + ("" if ok else f"  (missing: {needle})"))
    return ok

def last_panel_frame(log, screen_h):
    pat = re.compile(r"panel: (?:shown.*?frame|resized frame)=\{\{(-?[\d.]+), (-?[\d.]+)\}, \{([\d.]+), ([\d.]+)\}\}")
    matches = pat.findall(log)
    if not matches: return None
    x, y, w, h = map(float, matches[-1])
    return {"cx": x + w / 2, "cg_top": screen_h - (y + h), "cg_cy": screen_h - (y + h / 2)}

CARD_H, LIST_TOP = 184, 10

# ── Setup ────────────────────────────────────────────────────────────────
print("== setup ==")
_cleanup_test_instances()
time.sleep(1)
open(SWOOP_LOG, "w").close()
open(HARNESS_LOG, "w").close()
sh("open", SWOOP_APP, "--args", "-SwoopEphemeralShelf", "1")
sh("open", os.path.join(E2E, "Harness.app"))
time.sleep(3)

cf = re.search(r"contentFrame=\((-?\d+),(-?\d+),(\d+),(\d+)\)", harness_log())
sc = re.search(r"screens=\[(\d+)x(\d+)\]", swoop_log())
if not cf or not sc:
    print("FATAL: harness or Swoop not ready"); sys.exit(1)
hx, hy, hw, hh = map(int, cf.groups())
SCREEN_H = int(sc.group(2))
CX = hx + hw // 2
# cocoa: target 0..100, source3 100..200, source1 200..300, promise 300..400, urlsrc 400..500
URLSRC = (CX, SCREEN_H - (hy + 450))
SRC1 = (CX, SCREEN_H - (hy + 250))
TARGET = (CX, SCREEN_H - (hy + 50))
print(f"screen_h={SCREEN_H} urlsrc={URLSRC} src1={SRC1} target={TARGET}")
assert_in("app launched in sandbox", "sandbox=true", swoop_log())

def card0_center():
    f = last_panel_frame(swoop_log(), SCREEN_H)
    assert f, "panel frame unknown"
    return (f["cx"], f["cg_top"] + LIST_TOP + CARD_H / 2)

# ── Scenario A: URL shelved -> link card dragged out = dual identity ──────
print("== A: URL shelved -> link card dragged to the target, both identities present ==")
m = mark(swoop_log())
drive("key", 1, "cmd", "opt")          # ⌥⌘S summons the panel (dragging a URL deliberately does not auto-pop it)
time.sleep(1.2)
log = swoop_log()
assert_in("A panel summoned", "panel: shown reason=toggle", log, m)
f = last_panel_frame(log, SCREEN_H)
m = mark(swoop_log())
drive("drag", URLSRC[0], URLSRC[1], f["cx"], f["cg_cy"], 40, 30)
time.sleep(2)
log = swoop_log()
assert_in("A URL lands in the panel", "panel: performDragOperation snippet=url x1", log, m)
assert_in("A link card materialised", "snippet: url materialized Swoop E2E Link.webloc", log, m)
assert_in("A one entry shelved", "entries=1", log, m)

m = mark(swoop_log())
mh = mark(harness_log())
c = card0_center()
drive("drag", c[0], c[1], TARGET[0], TARGET[1], 40, 30)
time.sleep(2)
log = swoop_log(); hlog_ = harness_log()
assert_in("A drag-out uses the dual identity", "dragout: begin 1 item(s) dual=1", log, m)
assert_in("A target received the file identity", 'target: RECEIVED ["Swoop E2E Link.webloc"]', hlog_, mh)
assert_in("A target received the web identity + title + text",
          "target: FLAVORS url=https://example.com/ urlName=Swoop E2E Link text=https://example.com/",
          hlog_, mh)
# ShelfStore logs "settle drag-out left=N stayed=M" since run-e2e.py switched over; "removed entry" is gone (2026-11-21).
assert_in("A removed on drag-out", "shelf: settle drag-out left=1 stayed=0", log, m)

# ── Scenario B: plain-file control = zero added flavors ──────────────────
print("== B: plain-file drag-out control, no phantom web identity ==")
m = mark(swoop_log())
f = last_panel_frame(swoop_log(), SCREEN_H)
drive("drag", SRC1[0], SRC1[1], f["cx"], f["cg_cy"], 40, 30)
time.sleep(2)
log = swoop_log()
assert_in("B file shelved", "shelf: added 1 file(s) [photo.png]", log, m)

m = mark(swoop_log())
mh = mark(harness_log())
c = card0_center()
drive("drag", c[0], c[1], TARGET[0], TARGET[1], 40, 30)
time.sleep(2)
log = swoop_log(); hlog_ = harness_log()
assert_in("B drag-out without dual identity", "dragout: begin 1 item(s) dual=0", log, m)
assert_in("B target received the file", 'target: RECEIVED ["photo.png"]', hlog_, mh)
assert_in("B zero phantom flavors", "target: FLAVORS url=- urlName=- text=-", hlog_, mh)

# ── Summary ──────────────────────────────────────────────────────────────
fails = [n for n, ok in results if not ok]
print(f"\n== {'ALL PASS' if not fails else 'FAIL: ' + ', '.join(fails)} ({len(results) - len(fails)}/{len(results)}) ==")
sys.exit(0 if not fails else 1)
