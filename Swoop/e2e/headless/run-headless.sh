#!/bin/bash
# Headless probes: compile the real sources (not copies) to verify the persistence /
# bookmark / restore / promise-receive logic.
# Isolation (fixed 2026-07-10): redirecting HOME does not affect FileManager (getpwuid reads
# the real user directory directly; measured on Darwin 25), so instead compile with -D DEBUG
# and inject a scratch root through the SWOOP_APP_SUPPORT / SWOOP_PROBE_HOME environment
# variables (SwoopPaths' DEBUG-only test seam).
# After the run, a canary checks that the real ~/Library/Application Support was not touched;
# if it was, the whole suite FAILs.
# Nothing appears on screen and no permission dialog is needed, so it can run at any time.
set -e
cd "$(dirname "$0")"
SRC=../../Sources
WORK=$(mktemp -d)
export SWOOP_APP_SUPPORT="$WORK/Application Support"
export SWOOP_PROBE_HOME="$WORK"
mkdir -p "$SWOOP_APP_SUPPORT"

# Canary baseline: the current state of these two paths in the real user directory
REAL_AS="$HOME/Library/Application Support"
CANARY_SHELF_BEFORE=$(stat -f '%m' "$REAL_AS/shelf.json" 2>/dev/null || echo "absent")
CANARY_DROPS_BEFORE=$(stat -f '%m' "$REAL_AS/Drops" 2>/dev/null || echo "absent")

# probe6's drag-pasteboard stub bumps the global drag pasteboard changeCount: if a release
# or development Swoop is running, its DragMonitor would see the synthetic session and really
# pop the panel (polluting edge-trigger telemetry and interrupting the user).
# When a live instance is detected, probe6 self-skips that stub (all other assertions still run).
if pgrep -xq Swoop; then export SWOOP_PROBE_SKIP_DRAGPB=1; fi

for p in probe1-persistence probe2-store probe3-symlink probe4-promise probe5-snippet probe6-panelstate probe7-pin; do
  case $p in
    probe1-persistence) FILES="$SRC/Shelf/ShelfEntry.swift $SRC/Shelf/ShelfPersistence.swift $SRC/Support/SwoopLog.swift";;
    # probe5 drives the real ShelfPanel (receive-priority assertions) — Panel layer included
    probe5-snippet) FILES="$SRC/Support/SwoopSettings.swift $SRC/Shelf/ShelfEntry.swift $SRC/Shelf/ShelfPersistence.swift $SRC/Shelf/ShelfStore.swift $SRC/Shelf/PromiseDrop.swift $SRC/Shelf/SnippetDrop.swift $SRC/Shelf/ShelfDrop.swift $SRC/Panel/ShelfPanel.swift $SRC/Support/ShelfScale.swift $SRC/Support/ShelfMotion.swift $SRC/Panel/QuickLookCoordinator.swift $SRC/Support/SwoopLog.swift";;
    # probe6 drives the real PanelController + DragMonitor (state-machine edges,
    # self-drag guard, telemetry) — everything except App/ (App/ imports SPM packages)
    probe6-panelstate) FILES="$SRC/Support/PictureSize.swift $SRC/App/Settings/LoginItem.swift $SRC/App/SingleInstance.swift $SRC/App/StatusDropBeacon.swift $SRC/App/StatusItemGlyph.swift $SRC/Support/ShelfScale.swift $SRC/Drag/DragMonitor.swift $SRC/Panel/PanelController.swift $SRC/Panel/ShelfPanel.swift $SRC/Panel/DropCatcherPanel.swift $SRC/Support/ShelfMotion.swift $SRC/Panel/QuickLookCoordinator.swift $SRC/Shelf/ShelfEntry.swift $SRC/Shelf/ShelfPersistence.swift $SRC/Shelf/ShelfStore.swift $SRC/Shelf/PromiseDrop.swift $SRC/Shelf/SnippetDrop.swift $SRC/Shelf/ShelfDrop.swift $SRC/Support/SwoopLog.swift $SRC/Support/SwoopSettings.swift $SRC/Support/OnboardingCard.swift $SRC/Views/ItemCardView.swift $SRC/Views/ShelfContentView.swift $SRC/Views/ShelfItemCell.swift $SRC/Views/TriggerDiagram.swift $SRC/Views/TriggerRuleSection.swift";;
    probe7-pin) FILES="$SRC/Shelf/ShelfEntry.swift $SRC/Shelf/ShelfPersistence.swift $SRC/Shelf/ShelfStore.swift $SRC/Shelf/PromiseDrop.swift $SRC/Shelf/SnippetDrop.swift $SRC/Support/SwoopLog.swift";;
    *) FILES="$SRC/Shelf/ShelfEntry.swift $SRC/Shelf/ShelfPersistence.swift $SRC/Shelf/ShelfStore.swift $SRC/Shelf/PromiseDrop.swift $SRC/Shelf/SnippetDrop.swift $SRC/Support/SwoopLog.swift";;
  esac
  swiftc -D DEBUG -parse-as-library -o "$WORK/$p" "$p.swift" $FILES
  "$WORK/$p"
done

CANARY_SHELF_AFTER=$(stat -f '%m' "$REAL_AS/shelf.json" 2>/dev/null || echo "absent")
CANARY_DROPS_AFTER=$(stat -f '%m' "$REAL_AS/Drops" 2>/dev/null || echo "absent")
if [ "$CANARY_SHELF_BEFORE" != "$CANARY_SHELF_AFTER" ] || [ "$CANARY_DROPS_BEFORE" != "$CANARY_DROPS_AFTER" ]; then
  echo "FAIL  canary: real ~/Library/Application Support was touched (shelf.json $CANARY_SHELF_BEFORE->$CANARY_SHELF_AFTER, Drops $CANARY_DROPS_BEFORE->$CANARY_DROPS_AFTER)"
  exit 1
fi
echo "PASS  canary: real user directory untouched"

rm -rf "$WORK"
echo "== ALL PROBES PASS =="
