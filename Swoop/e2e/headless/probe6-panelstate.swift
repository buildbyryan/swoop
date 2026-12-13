import AppKit
import CoreGraphics
import SwiftUI   // Axis / NSHostingView, for the metrics-wiring assertions

// Headless probe for the panel state-machine edge fixes (three edge cases) and
// the DragMonitor self-drag guard + edge-trigger telemetry line, compiled against the REAL
// sources minus App/ (App/ imports SPM packages bare swiftc cannot resolve).
//
// Isolation: SWOOP_APP_SUPPORT + SWOOP_PROBE_HOME as elsewhere; additionally the
// PanelController probe seam skips orderFrontRegardless under SWOOP_PROBE_HOME,
// so no window ever flashes on the user's screen. NSWindow animations still
// write real frame values on unordered windows — frame assertions stay valid.
//
// The drag-pasteboard stanza SELF-SKIPS when it could interfere with the real
// machine: a held mouse button (a physical drag may be in flight — clearing the
// shared drag pasteboard would clobber it) or SWOOP_PROBE_SKIP_DRAGPB=1
// (exported by run-headless.sh when a live Swoop instance is running, whose
// DragMonitor would see our synthetic changeCount and pop the real panel).

@main @MainActor struct Probe {
    static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Wait for a condition instead of sleeping a fixed amount.
    ///
    /// The three hide-animation assertions below used to be plain `spin(0.1)` /
    /// `spin(0.4)` waits, and they FAILED whenever the machine was busy — proven
    /// 2026-07-31 by running the untouched code at HEAD under load and watching
    /// the same three go red. A probe that reports red because a build happened
    /// to be running is worse than no probe: these runs are the record we debug
    /// from, so a false alarm costs more than the assertion is worth.
    /// Polling keeps exactly what is asserted and only removes the guess about
    /// how fast the machine is.
    @discardableResult
    static func waitUntil(_ timeout: TimeInterval = 3.0,
                          _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    static func main() {
        var failures = 0
        func check(_ cond: Bool, _ name: String) {
            print((cond ? "PASS" : "FAIL") + "  " + name)
            if !cond { failures += 1 }
        }

        let env = ProcessInfo.processInfo.environment
        guard let injectedRoot = env["SWOOP_APP_SUPPORT"],
              SwoopPaths.applicationSupport.path == injectedRoot else {
            print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect — aborting before touching real files")
            exit(1)
        }
        check(true, "isolation: persistence root is the injected scratch dir")
        let logURL = URL(fileURLWithPath: injectedRoot)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("swoop.log")
        func logText() -> String { (try? String(contentsOf: logURL, encoding: .utf8)) ?? "" }

        guard let screen = NSScreen.main else {
            print("FAIL  environment: no screen available — panel geometry needs one")
            exit(1)
        }

        // The whole probe runs pinned to the BASELINE screen tier (1147×719, factor 1.0).
        // The dozens of assertions below pin numbers such as 148 / 116 / 140 / 168 that were
        // picked tier by tier on the baseline screen; since 2026-08-25 the shelf scales with
        // the screen, so without the pin they would go red depending on which display the
        // test machine happens to have attached — plugging in an external display turned a dozen
        // of them red at once while the code was entirely correct.
        // The scaling assertions further down unlock this themselves, go through the real
        // adopt path, and lock it back afterwards.
        ShelfScale.probeOverride(1.0)

        // ---- Section A: panel geometry, screen-change reposition, mid-hide takeover
        let store = ShelfStore()
        let pc = PanelController(store: store)
        let target = pc.probeTargetFrame(on: screen)
        check(target.origin.x == target.origin.x.rounded()
                && target.origin.y == target.origin.y.rounded()
                && target.width == target.width.rounded()
                && target.height == target.height.rounded(),
              "targetFrame all four dimensions are whole points (fractional frames render hairlines blurry)")
        check(target.maxX >= screen.visibleFrame.maxX,
              "targetFrame flush: no sub-point slit at the screen edge")

        // ---- Bottom-edge frame (decided 2026-08-07). The trigger rule for this edge
        // is asserted further down; this stanza covers the FRAME, which is the
        // other half and the more expensive half to get wrong: the panel is not
        // just a picture, it is the drop target, and the lesson from 2026-08-05 is the
        // record of a purely visual change quietly shrinking it until roughly 9%
        // of real drops missed. Screenshots and eyeballing both missed that.
        SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge] =
            SwoopSettings.DockEdge.bottom.rawValue
        let bottom = pc.probeTargetFrame(on: screen)
        check(bottom.origin.x == bottom.origin.x.rounded()
                && bottom.origin.y == bottom.origin.y.rounded()
                && bottom.width == bottom.width.rounded()
                && bottom.height == bottom.height.rounded(),
              "bottom edge: targetFrame all four dimensions are whole points")
        check(bottom.height == PanelController.barHeight,
              "bottom edge: height is one card tall (barHeight)")
        // The two edges stopped sharing a card shape on 2026-08-08 (the bar
        // was eating too much room). Pin BOTH numbers, and pin them literally:
        // the whole risk of that change is the bar's card silently leaking into
        // the upright shelf, which would undo the 2026-08-05 tuning that is meant
        // to stay. Derived assertions would move together and catch nothing.
        check(ItemCardView.CardMetrics.upright.cardHeight == 148,
              "upright card is still 148 — the bar's shorter card must not leak across")
        check(ItemCardView.CardMetrics.upright.thumbnailHeight == 88
                && ItemCardView.CardMetrics.upright.nameLines == 2,
              "upright card keeps its 88 thumbnail and two-line name")
        check(ItemCardView.CardMetrics.bar.cardHeight == 116,
              "bar card is 116")
        // Pin HOW the 116 is spent, not just the total. The two splits that reach
        // it are visually very different and one was chosen deliberately:
        // a one-line name slot re-opens the middle-truncation bug that two lines
        // were introduced to fix, and nothing about the total height would catch
        // that swap.
        check(ItemCardView.CardMetrics.bar.thumbnailHeight == 56
                && ItemCardView.CardMetrics.bar.nameLines == 2,
              "bar card spends its 116 as 56 thumbnail + two-line name (decided 2026-08-08)")
        check(bottom.height == 140,
              "bottom edge: bar stands 140 (decided 2026-08-08, picked from six candidates)")
        // The ten immediate landing heights from the 2026-08-08 log — sessions
        // that summoned with edge=bottom AND reached performDragOperation. This
        // is a SNAPSHOT, not a live read: anything that trims the bar further has
        // to answer to these, and to fresher ones once they exist.
        //
        // 123 is deliberately absent (a right-edge session that never landed, and
        // the first pass wrongly counted it), and so is 139 (its telemetry was
        // written after the drop, so it is an upper bound, not a release height).
        // See ItemCardView.CardMetrics.bar.
        check([32.0, 72.0, 73.0, 77.0, 101.0, 105.0, 108.0, 116.0, 119.0, 125.0]
                .allSatisfy { $0 <= bottom.height },
              "bottom edge: all ten logged 2026-08-08 landings still fall inside the bar")
        check(ItemCardView.cardWidth == 144,
              "card width is shared by both edges — only height differs")
        // Lock used to sit at (2, 2) and painted over the filename. Pin the
        // replacement chrome: above the name slot, on the thumbnail, for
        // every card the app can actually select.
        for (metrics, label) in [(ItemCardView.CardMetrics.upright, "upright"),
                                 (ItemCardView.CardMetrics.bar, "bar")] {
            let bounds = NSRect(x: 0, y: 0, width: ItemCardView.cardWidth, height: metrics.cardHeight)
            let lock = ItemCardView.CardChrome.lockFrame(in: bounds, metrics: metrics)
            let name = ItemCardView.CardChrome.nameSlotFrame(in: bounds, metrics: metrics)
            let thumb = ItemCardView.CardChrome.thumbnailFrame(in: bounds, metrics: metrics)
            check(!lock.intersects(name),
                  "chrome/\(label): lock frame does not intersect the filename slot")
            check(lock.minY >= name.maxY,
                  "chrome/\(label): lock sits entirely above the filename")
            check(thumb.contains(lock) || thumb.intersects(lock),
                  "chrome/\(label): lock sits on the thumbnail, not the name row")

            // Coordinates written down independently, NOT re-derived from CardChrome.
            // The three checks above compare CardChrome against itself and stay green
            // wherever the lock moves — found 2026-08-16, and it is the
            // exact shape to avoid: expected values have to be hard-coded independently,
            // never derived from the output of the code under test. These
            // numbers are the corner picked from the candidate
            // sheet; moving it must turn this red and force a fresh look at that sheet.
            let remove = ItemCardView.CardChrome.removeFrame(in: bounds)
            check(abs(lock.minX - 124) < 0.5,
                  "chrome/\(label): lock sits at x=124 — card width 144 less 2pt inset less 18pt disc")
            check(abs(lock.minY - 52) < 0.5,
                  "chrome/\(label): lock sits at y=52 — 2pt above the thumbnail's bottom edge")
            check(abs(lock.width - 18) < 0.5 && abs(lock.height - 18) < 0.5,
                  "chrome/\(label): lock is 18×18, the established mouse-target floor")
            check(lock.minX > remove.maxX,
                  "chrome/\(label): lock and ✕ are diagonally opposite, not stacked in one column")
        }

        // ---- the WIRING, not just the constants -------------------------------
        //
        // Every assertion above reads CardMetrics.upright / .bar / barHeight, and
        // all three are pure constants. So they all stayed green under four
        // separate mutations of the machinery that is supposed to CHOOSE between
        // them: forAxis always returning .bar, its two branches swapped,
        // ShelfContentView always asking for .upright, and ShelfItemCell silently
        // dropping the metrics handed to it (2026-08-08 — running the
        // mutations gave 68/68 PASS on each). Constants pinned, mechanism
        // unguarded, so the checks below pin the wiring itself.
        check(ItemCardView.CardMetrics.forAxis(.vertical) == .upright,
              "wiring: the vertical axis selects the upright card")
        check(ItemCardView.CardMetrics.forAxis(.horizontal) == .bar,
              "wiring: the horizontal axis selects the bar card")

        // End to end, through the four hops the constants cannot see:
        // ShelfContentView → ShelfItemCell → ShelfItemNSView → ItemCardView.
        // Lay the real content view out at the real bar size and measure the card
        // ---- The shelf scales with the screen (ShelfScale, 2026-08-25) --------------
        //
        // Origin: after an external 4K display was attached, the shelf looked too small.
        // Logs confirmed the shelf frame was 168×166 on both a 1920×1080 and a 1147×745
        // screen, to the point — every layout number was hard-coded.
        //
        // This block feeds SYNTHETIC visible areas only and never asks the current screen
        // (assertions on clamping logic must take the screen size as a parameter and feed
        // both the "clamped" and "not clamped" sides; expected values are hard-coded
        // independently, never derived from the output of the code under test). Every
        // expected value below is computed by hand:
        //   baseline diagonal = √(1147² + 719²) = 1353.72
        //   1920×1050  → √(1920² + 1050²) = 2188.36 → factor 1.6166
        do {
            let baseVisible = NSRect(x: 0, y: 0, width: 1147, height: 719)
            let externalVisible = NSRect(x: 0, y: 0, width: 1920, height: 1050)

            // The most important one. On the baseline screen the factor must be EXACTLY 1,
            // otherwise the hand-picked 168 / 148 / 140 / 116 all drift, and the 15pt landing
            // margin of the horizontal bar is void with them — those real landing points were
            // sampled on this very screen.
            check(ShelfScale.factor(for: baseVisible) == 1.0,
                  "scale: factor is exactly 1.0 on the baseline 1147×719 screen (none of the settled numbers may move)")
            check(abs(ShelfScale.factor(for: externalVisible) - 1.6166) < 0.001,
                  "scale: factor is 1.6166 on the external 1920×1050 screen (hand-computed 2188.36/1353.72)")
            // Scale up only, never down. Shrinking the panel frame is this project's number-one cause of lost drops.
            check(ShelfScale.factor(for: NSRect(x: 0, y: 0, width: 800, height: 600)) == 1.0,
                  "scale: a screen smaller than the baseline is clamped to 1.0, the shelf never shrinks")
            check(ShelfScale.factor(for: NSRect(x: 0, y: 0, width: 6000, height: 4000)) == 2.0,
                  "scale: a huge screen is clamped to the 2.0 ceiling")

            // This block must go through the real adopt path (rather than injecting a factor
            // and letting it prove itself), so unlock first; on leaving the block, lock back to
            // the baseline tier so the later assertions are unaffected.
            ShelfScale.probeUnlock()
            defer { ShelfScale.probeOverride(1.0) }

            ShelfScale.adopt(baseVisible)
            check(PanelController.width == 168,
                  "scale/base: upright shelf is still 168 wide (got \(PanelController.width))")
            check(PanelController.barHeight == 140,
                  "scale/base: horizontal bar is still 140 tall (got \(PanelController.barHeight))")
            check(DragMonitor.edgeZoneWidth == 320,
                  "scale/base: edge zone is still 320 (got \(DragMonitor.edgeZoneWidth))")

            ShelfScale.adopt(externalVisible)
            // All expected values computed by hand: 168×1.6166=271.6→272, 144×1.6166=232.8→233,
            // 88×1.6166=142.3→142, 320×1.6166=517.3→517.
            check(PanelController.width == 272,
                  "scale/external: upright shelf grows to 272 wide (got \(PanelController.width))")
            check(ItemCardView.cardWidth == 233,
                  "scale/external: card grows to 233 wide (got \(ItemCardView.cardWidth))")
            check(ItemCardView.CardMetrics.upright.thumbnailHeight == 142,
                  "scale/external: thumbnail area grows to 142 tall (got \(ItemCardView.CardMetrics.upright.thumbnailHeight))")
            check(DragMonitor.edgeZoneWidth == 517,
                  "scale/external: edge zone grows to 517 (got \(DragMonitor.edgeZoneWidth))")

            // The shared length formula itself: every term has to scale, and a missed term is a
            // silent misalignment. All expected values computed by hand, listed term by term
            // (never let the code under test prove itself):
            //   upright, 2 cards = leading pad scaled(10)=16 + 2×card height 239 + gap scaled(10)=16
            //                      + scaled(4)=6 + footer scaled(32)=52 = 568
            //   bar, 3 cards     = 16 + 3×card width 233 + 2×16 + 6 + footer scaled(72)=116 = 869
            // The card counts are chosen so that neither side gets clamped — once clamped, the
            // assertion cannot see any term of the formula. Upright takes 2 cards (3 would hit
            // the 75% cap of 787); the bar takes 3 (2 is only 620, below the empty-shelf floor
            // of scaled(480)=776, and would be pushed up by the floor).
            check(PanelController.contentLength(cards: 2, edge: .right, cap: 787) == 568,
                  "scale/formula: upright with 2 cards is 568 long (got "
                  + "\(PanelController.contentLength(cards: 2, edge: .right, cap: 787)))")
            check(PanelController.contentLength(cards: 3, edge: .bottom, cap: 1440) == 869,
                  "scale/formula: bar with 3 cards is 869 long (got "
                  + "\(PanelController.contentLength(cards: 3, edge: .bottom, cap: 1440)))")
            // The empty-shelf floor has to scale too. 166×1.6166=268.4→268.
            check(PanelController.contentLength(cards: 0, edge: .right, cap: 787) == 268,
                  "scale/formula: empty-shelf floor grows to 268 (got "
                  + "\(PanelController.contentLength(cards: 0, edge: .right, cap: 787)))")

            // The share of screen width is the real complaint: with fixed numbers the shelf
            // takes only 8.75% of the external screen.
            let ratio = PanelController.width / externalVisible.width
            check(ratio > 0.13 && ratio < 0.16,
                  "scale/external: shelf takes \(Int(ratio * 1000))‰ of the screen width, back to the tier familiar from the laptop screen")

            // Structural contract: the edge zone must be deeper than the shelf's own thickness,
            // or "anything landing on the shelf has crossed the zone first" no longer holds.
            // Both sides are multiplied by the same factor, so it must hold on every screen.
            for visible in [baseVisible, externalVisible,
                            NSRect(x: 0, y: 0, width: 6000, height: 4000)] {
                ShelfScale.adopt(visible)
                check(DragMonitor.edgeZoneWidth >= PanelController.width,
                      "scale: edge zone (\(Int(DragMonitor.edgeZoneWidth))) is still deeper than the upright shelf"
                      + "(\(Int(PanelController.width)))")
                check(DragMonitor.edgeZoneWidth >= PanelController.barHeight,
                      "scale: edge zone (\(Int(DragMonitor.edgeZoneWidth))) is still deeper than the horizontal bar"
                      + "(\(Int(PanelController.barHeight)))")
            }

            // End to end: correct constants do not prove correct wiring. Mount the real view in
            // an off-screen NSHostingView and measure how wide the card it ACTUALLY builds is —
            // if any hop in between drops the factor, this goes red (pinning constants alone
            // cannot catch that; only this measured step can).
            ShelfScale.adopt(externalVisible)
            let scaleStore = ShelfStore()
            let scaleFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("probe6-scale.txt")
            try? "x".write(to: scaleFile, atomically: true, encoding: .utf8)
            scaleStore.add(urls: [scaleFile])
            let scaleHost = NSHostingView(rootView: ShelfContentView(
                store: scaleStore, ui: ShelfUIState(), showsRim: false, axis: .vertical))
            scaleHost.sizingOptions = []
            scaleHost.frame = NSRect(x: 0, y: 0, width: PanelController.width, height: 320)
            scaleHost.layoutSubtreeIfNeeded()
            spin(0.25)
            func findScaledCard(_ v: NSView) -> ShelfItemNSView? {
                if let c = v as? ShelfItemNSView { return c }
                for sub in v.subviews { if let f = findScaledCard(sub) { return f } }
                return nil
            }
            let scaledCard = findScaledCard(scaleHost)
            check(scaledCard != nil, "scale/wiring: the real card view was built")

            // The gap BETWEEN cards. The check above only measures one card's size and cannot
            // see the distance between cards — that is exactly how 2026-08-26 slipped through:
            // `LazyVStack(spacing:)` was still a hard-coded 10 while `contentLength` already
            // computed with scaled(10)=16, leaving 20pt of unexplained blank at the bottom of
            // the shelf with every assertion green. Expected value hard-coded independently:
            // 10×1.6166=16.17→16.
            let spacingStore = ShelfStore()
            // Clear first. A ShelfStore created in the same process restore()s whatever the
            // previous case persisted, stacking up case by case — the scale/wiring card above
            // leaked in that way, and the first version measured 3 cards here.
            spacingStore.removeAll()
            var spacingFiles: [URL] = []
            for i in 0..<2 {
                let f = FileManager.default.temporaryDirectory
                    .appendingPathComponent("probe6-spacing-\(i).txt")
                try? "x".write(to: f, atomically: true, encoding: .utf8)
                spacingFiles.append(f)
                spacingStore.add(urls: [f])
            }
            let spacingHost = NSHostingView(rootView: ShelfContentView(
                store: spacingStore, ui: ShelfUIState(), showsRim: false, axis: .vertical))
            spacingHost.sizingOptions = []
            spacingHost.frame = NSRect(x: 0, y: 0, width: PanelController.width, height: 700)
            spacingHost.layoutSubtreeIfNeeded()
            spin(0.25)
            func collectCards(_ v: NSView, into found: inout [ShelfItemNSView]) {
                if let c = v as? ShelfItemNSView { found.append(c) }
                for sub in v.subviews { collectCards(sub, into: &found) }
            }
            var builtCards: [ShelfItemNSView] = []
            collectCards(spacingHost, into: &builtCards)
            check(builtCards.count == 2,
                  "scale/spacing: both cards were built (got \(builtCards.count))")
            if builtCards.count == 2 {
                // Each card's frame is relative to its own superview; convert to one coordinate
                // system before comparing (the first version subtracted directly and measured
                // an impossible -239).
                let boxes = builtCards
                    .map { $0.convert($0.bounds, to: spacingHost) }
                    .sorted { $0.minY > $1.minY }
                let gap = boxes[0].minY - boxes[1].maxY
                check(abs(gap - 16) < 0.5,
                      "scale/spacing: cards are 16 apart (got \(gap); unscaled would be 10)")
            }
            for f in spacingFiles { try? FileManager.default.removeItem(at: f) }
            if let scaledCard {
                // An upright card fills the shelf width minus the 12pt gutters on both sides,
                // and the gutters scale too: 272 − 2×19 = 234.
                check(scaledCard.bounds.width > 200,
                      "scale/wiring: the built card is \(Int(scaledCard.bounds.width)) wide, "
                      + "so the factor really reached the view tree (unscaled would be 144)")
                check(scaledCard.bounds.height > 200,
                      "scale/wiring: the built card is \(Int(scaledCard.bounds.height)) tall"
                      + " (unscaled would be 148)")
            }

            // ---- The glass sheet's own corner follows the factor too (2026-09-07) --------
            //
            // Everything above measures numbers the view tree recomputes on every render. The
            // sheet's corner is not one of those: it is a stored property on the effect view,
            // written once when the content view is built — and the content view is built from
            // `init`, before any screen has been adopted, so it took the 1.0 floor and kept it.
            // On the external display the drop wash pulled in at 23 while the sheet under it was
            // still cut at 14, and the crescent between the two curves lit up at every corner
            // as soon as a drag hovered. Reported from the external display; invisible on the
            // baseline screen, where both numbers are 14.
            //
            // Staged in the order the app actually goes through — built on the baseline tier,
            // then positioned on a screen that scales up — because that ORDER is the defect.
            // The factor is pinned throughout, so what display the test machine has attached
            // changes nothing, and `adopt` inside `targetFrame` is a no-op
            // while pinned.
            ShelfScale.probeOverride(1.0)
            let cornerStore = ShelfStore()
            cornerStore.removeAll()
            let cornerPC = PanelController(store: cornerStore)
            // Note what this reads: `init` positions the panel once itself, so by the time the
            // controller hands back, the sheet has already been through `syncGlassCorner`. It is
            // NOT the value `configureContent()` wrote (2026-09-07).
            check(cornerPC.probeGlassCornerRadius == 14,
                  "corner/base: a controller built on the baseline tier ends up with a 14 sheet "
                  + "(got \(String(describing: cornerPC.probeGlassCornerRadius)))")

            ShelfScale.probeOverride(1.617)
            // Hard-coded independently: 14×1.617=22.6→23.
            check(PanelController.cornerRadius == 23,
                  "corner/external: the constant grows to 23 (got \(PanelController.cornerRadius))")
            check(cornerPC.probeGlassCornerRadius == 14,
                  "corner/external: changing the tier alone does NOT move the sheet — this is the "
                  + "trap (got \(String(describing: cornerPC.probeGlassCornerRadius)))")

            // The end-to-end half: positioning is where the factor settles, so positioning is
            // where the sheet has to be re-cut. Asserting the two against EACH OTHER rather than
            // against 23 keeps this alive on any screen and still goes red if the sync call is
            // dropped from the positioning path (mutation-tested 2026-09-07).
            _ = cornerPC.probeTargetFrame(on: screen)
            check(cornerPC.probeGlassCornerRadius == PanelController.cornerRadius,
                  "corner/external: after positioning the sheet is cut at the current radius "
                  + "(sheet \(String(describing: cornerPC.probeGlassCornerRadius)) vs "
                  + "constant \(PanelController.cornerRadius))")

            // ---- and the ORDER of those two statements, which the four above cannot see ----
            //
            // Everything so far runs with the factor pinned, so `adopt` inside `targetFrame` is a
            // no-op and "sync before adopt" and "sync after adopt" produce the same number. A
            // mutation moved the call above the adopt on 2026-09-07 and all four stayed green
            // while the sheet really did keep the outgoing radius. To see it, the factor has to
            // actually MOVE inside `targetFrame`: start on a decoy tier, unlock, and position.
            // Synced first, the sheet keeps the decoy's radius; synced after, it gets this
            // screen's. The decoy is chosen against the screen in hand so the two radii can never
            // coincide — which is also what keeps this assertion screen-independent.
            ShelfScale.probeUnlock()
            let hereFactor = ShelfScale.factor(for: screen.visibleFrame)
            let decoy: CGFloat = hereFactor > 1.4 ? 1.0 : 1.9
            ShelfScale.probeOverride(decoy)
            let decoyRadius = PanelController.cornerRadius
            ShelfScale.probeUnlock()
            _ = cornerPC.probeTargetFrame(on: screen)
            check(PanelController.cornerRadius != decoyRadius,
                  "corner/order: the decoy tier really is a different radius from this screen's "
                  + "(decoy \(decoyRadius) vs \(PanelController.cornerRadius)) — without this the "
                  + "assertion below would pass for the wrong reason")
            check(cornerPC.probeGlassCornerRadius == PanelController.cornerRadius,
                  "corner/order: across a real tier change the sheet lands on the NEW radius, not "
                  + "the outgoing one (sheet \(String(describing: cornerPC.probeGlassCornerRadius)) "
                  + "vs constant \(PanelController.cornerRadius), decoy was \(decoyRadius))")

            // Both docked edges, because `syncGlassCorner` sits before the edge switch in
            // `targetFrame` and nothing about it should depend on which edge is in use — but
            // "should not" is not evidence, and the four assertions above only ever ran on the
            // right edge, which is the default (2026-09-07).
            // Put the edge back exactly as it was found, not to a guessed default: this block
            // sits between two other stanzas that each pick their own edge, and forcing `.right`
            // here silently broke two of their assertions on the first try.
            let edgeBefore = SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge]
            SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge] =
                SwoopSettings.DockEdge.bottom.rawValue
            ShelfScale.probeOverride(decoy)
            ShelfScale.probeUnlock()
            _ = cornerPC.probeTargetFrame(on: screen)
            check(cornerPC.probeGlassCornerRadius == PanelController.cornerRadius,
                  "corner/bottom edge: the sheet follows the tier on the bottom edge too "
                  + "(sheet \(String(describing: cornerPC.probeGlassCornerRadius)) vs "
                  + "constant \(PanelController.cornerRadius))")
            SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge] = edgeBefore

            // ---- A screen change while the panel is HIDDEN must adopt the tier at once ----
            //
            // The handler used to bail on `isShown` before adopting, so the common case —
            // plug in the external display with the shelf tucked away — left the whole view
            // tree on the old tier until the next show. Same recipe as corner/order: start on a
            // decoy tier, unlock, fire the handler on a controller that was never shown, and
            // the factor must land on THIS screen's, with the content tree rebuilt to match.
            ShelfScale.probeOverride(decoy)
            let hiddenStore = ShelfStore()
            hiddenStore.removeAll()
            let hiddenPC = PanelController(store: hiddenStore)
            let treeBefore = hiddenPC.probeContentView
            ShelfScale.probeUnlock()
            check(!hiddenPC.isShown, "screen-change/hidden: the controller under test really is hidden")
            // The handler reads the zero screen, not `NSScreen.main`; on a two-display rig the
            // two can differ, so the expectation is derived from the same screen it reads.
            let liveFactor = ShelfScale.factor(for: (NSScreen.mainDisplay() ?? screen).visibleFrame)
            check(abs(liveFactor - decoy) > 0.01,
                  "screen-change/hidden: the decoy tier differs from the live one, or the next "
                  + "assertion would pass for the wrong reason")
            hiddenPC.probeScreenParametersChanged()
            check(abs(ShelfScale.current - liveFactor) < 0.001,
                  "screen-change/hidden: a hidden panel adopts the new tier immediately "
                  + "(factor \(ShelfScale.current), expected \(liveFactor), decoy was \(decoy))")
            check(hiddenPC.probeContentView !== treeBefore,
                  "screen-change/hidden: the content tree was rebuilt for the new tier")
            check(hiddenPC.probeGlassCornerRadius == PanelController.cornerRadius,
                  "screen-change/hidden: the rebuilt sheet is cut at the new radius "
                  + "(sheet \(String(describing: hiddenPC.probeGlassCornerRadius)) vs \(PanelController.cornerRadius))")
            // Same tier again: no rebuild — every rebuild throws away scroll position and
            // in-flight thumbnails, so it must only happen when the factor moved.
            let treeAfter = hiddenPC.probeContentView
            hiddenPC.probeScreenParametersChanged()
            check(hiddenPC.probeContentView === treeAfter,
                  "screen-change/hidden: an unchanged tier does not rebuild the tree")

            ShelfScale.probeUnlock()
            ShelfScale.adopt(externalVisible)

            // ---- The three 2026-09-07 decisions: no badge on a narrow picture, the fading
            // ---- end, and option-drag taking the whole shelf ---------------------------
            ShelfScale.probeOverride(1.0)
            check(CardHeroThumbnail.minimumWidthForBadge == 42,
                  "badge/base: a picture under 42pt wide carries no type badge (got \(CardHeroThumbnail.minimumWidthForBadge))")
            check(ShelfContentView.endFadeSpan == 40,
                  "fade/base: the end fade reaches back 40pt (got \(ShelfContentView.endFadeSpan))")
            // Tied to real geometry, not just to the constant: a phone screenshot in the bar
            // card's 56pt zone fits to 26pt and must lose its badge, while a 3:4 photo fits to
            // 42 and must keep it. Both widths come from the production fit function.
            let barZone = CGSize(width: CardHeroThumbnail.width,
                                 height: ItemCardView.CardMetrics.bar.thumbnailHeight)
            let phone = CardHeroThumbnail.fittedSize(of: CGSize(width: 1170, height: 2532), in: barZone)
            let barPhoto = CardHeroThumbnail.fittedSize(of: CGSize(width: 3024, height: 4032), in: barZone)
            let uprightZone = CGSize(width: CardHeroThumbnail.width,
                                     height: ItemCardView.CardMetrics.upright.thumbnailHeight)
            _ = uprightZone
            let uprightPhoto = CardHeroThumbnail.fittedSize(of: CGSize(width: 3024, height: 4032), in: uprightZone)
            check(phone.width < CardHeroThumbnail.minimumWidthForBadge,
                  "badge/base: a phone screenshot fits to \(phone.width)pt in the bar zone and loses its badge")
            check(barPhoto.width >= CardHeroThumbnail.minimumWidthForBadge,
                  "badge/base: an upright photo in the BAR zone fits to \(barPhoto.width)pt and still keeps "
                  + "its badge — the threshold must not swallow the bottom-edge shelf's documents (43pt) either")
            // The other side of the same cut, and the reason the threshold is not lower: a phone
            // screenshot is 41pt wide even in the roomier upright zone, and 41 is under 42.
            let uprightPhone = CardHeroThumbnail.fittedSize(of: CGSize(width: 1170, height: 2532), in: uprightZone)
            check(uprightPhone.width < CardHeroThumbnail.minimumWidthForBadge,
                  "badge/base: a phone screenshot is \(uprightPhone.width)pt even upright, so it loses its "
                  + "badge on BOTH edges (a threshold of 38 would have let it back)")
            check(uprightPhoto.width >= CardHeroThumbnail.minimumWidthForBadge,
                  "badge/base: the same photo in the upright zone fits to \(uprightPhoto.width)pt and keeps its badge")

            ShelfScale.probeOverride(1.617)
            // Hard-coded independently: 50×1.617=80.9→81, 40×1.617=64.7→65.
            // Hard-coded independently: 42×1.617=67.9→68.
            check(CardHeroThumbnail.minimumWidthForBadge == 68,
                  "badge/external: the threshold scales to 68 (got \(CardHeroThumbnail.minimumWidthForBadge))")
            check(ShelfContentView.endFadeSpan == 65,
                  "fade/external: the fade scales to 65 (got \(ShelfContentView.endFadeSpan))")
            ShelfScale.probeOverride(1.0)

            // ---- The fade follows the scroll position, both ends (2026-09-07 evening) ------
            //
            // The first version answered "do the cards fit?"; what the fade means is "there is
            // more this way". The two part company as soon as the user scrolls: at the end the
            // far edge kept fading over nothing while the cut-off start did not fade at all.
            // Now each side fades by how much of the list is hidden past it, and nothing else.
            // Geometry first — pure function, synthetic frames, both axes.
            let fitViewport = CGSize(width: 168, height: 558)
            let atTop = ShelfContentView.overhang(contentFrame: CGRect(x: 0, y: 0, width: 144, height: 1000),
                                                   viewport: fitViewport, axis: .vertical)
            check(atTop == ScrollOverhang(leading: 0, trailing: 442),
                  "fade/geometry: at the top nothing is hidden above and 442 below (got \(atTop))")
            let midway = ShelfContentView.overhang(contentFrame: CGRect(x: 0, y: -100, width: 144, height: 1000),
                                                   viewport: fitViewport, axis: .vertical)
            check(midway == ScrollOverhang(leading: 100, trailing: 342),
                  "fade/geometry: scrolled 100, both sides hide something (got \(midway))")
            let atEnd = ShelfContentView.overhang(contentFrame: CGRect(x: 0, y: -442, width: 144, height: 1000),
                                                  viewport: fitViewport, axis: .vertical)
            check(atEnd == ScrollOverhang(leading: 442, trailing: 0),
                  "fade/geometry: at the end nothing is hidden below (got \(atEnd))")
            let fits = ShelfContentView.overhang(contentFrame: CGRect(x: 0, y: 0, width: 144, height: 300),
                                                 viewport: fitViewport, axis: .vertical)
            check(fits == ScrollOverhang(leading: 0, trailing: 0),
                  "fade/geometry: a list that fits hides nothing on either side (got \(fits))")
            let barMid = ShelfContentView.overhang(contentFrame: CGRect(x: -60, y: 0, width: 900, height: 116),
                                                   viewport: CGSize(width: 600, height: 140), axis: .horizontal)
            check(barMid == ScrollOverhang(leading: 60, trailing: 240),
                  "fade/geometry: the bar reads x instead of y (got \(barMid))")
            // The fade is as long as the hidden stretch, capped at the span, and withdraws to
            // nothing at the end — not a 40pt band that snaps off.
            check(ShelfContentView.fadeLength(for: 0) == 0 && ShelfContentView.fadeLength(for: 0.3) == 0,
                  "fade/length: nothing hidden (or a rounding sliver) means no fade")
            check(ShelfContentView.fadeLength(for: 8) == 8,
                  "fade/length: eight points hidden fade eight points")
            check(ShelfContentView.fadeLength(for: 442) == ShelfContentView.endFadeSpan,
                  "fade/length: a long overhang is capped at the span")

            // The resting viewport: while the panel animates its frame the content has already
            // grown, and the mask must measure against the settled length or the end fades for
            // 100 ms on every drop (2026-09-07).
            let settling = ShelfContentView.overhang(contentFrame: CGRect(x: 0, y: 0, width: 168, height: 600),
                                                     viewport: CGSize(width: 168, height: 526), axis: .vertical,
                                                     restingViewport: 700)
            check(settling.trailing == 0,
                  "fade/resting: against a resting length that fits, a mid-animation viewport hides nothing (got \(settling))")
            let noRest = ShelfContentView.overhang(contentFrame: CGRect(x: 0, y: 0, width: 168, height: 600),
                                                   viewport: CGSize(width: 168, height: 526), axis: .vertical)
            check(noRest.trailing == 74,
                  "fade/resting: with nothing written, the live viewport rules (got \(noRest))")

            // Wiring: the real view must report its geometry into `ui.scrollEdges`, a real
            // scroll must move it, and the mask must actually dim the right side, the right
            // way round. A correct rule nobody feeds is the failure mode this whole day was
            // about. Hosted offscreen, both axes, two upright heights (a viewport hard-coded
            // in the mask would pass at one size).
            var fadeFiles: [URL] = []
            for i in 0..<9 {
                let f = FileManager.default.temporaryDirectory.appendingPathComponent("probe6-fade-\(i).txt")
                try? "x".write(to: f, atomically: true, encoding: .utf8)
                fadeFiles.append(f)
            }
            func findScrollView(_ view: NSView) -> NSScrollView? {
                if let sv = view as? NSScrollView { return sv }
                for sub in view.subviews { if let sv = findScrollView(sub) { return sv } }
                return nil
            }
            /// Mean alpha over a rect given in host points (top-left origin; the host is flipped).
            func meanAlpha(_ rep: NSBitmapImageRep, _ r: CGRect, hostWidth: CGFloat) -> Double {
                let s = CGFloat(rep.pixelsWide) / hostWidth
                var sum = 0.0, n = 0
                for y in Int(r.minY * s)..<Int(r.maxY * s) {
                    for x in Int(r.minX * s)..<Int(r.maxX * s) {
                        guard let c = rep.colorAt(x: x, y: y) else { continue }
                        sum += Double(c.alphaComponent); n += 1
                    }
                }
                return n == 0 ? 0 : sum / Double(n)
            }
            func fadeStanza(axis: Axis, host size: CGSize) {
                let tag = axis == .vertical ? "upright \(Int(size.height))" : "bar \(Int(size.width))"
                let fadeStore = ShelfStore()
                fadeStore.removeAll()
                // One add per file: adding nine at once makes one stack card, not nine cards.
                for f in fadeFiles { fadeStore.add(urls: [f]) }
                let fadeUI = ShelfUIState()
                let fadeHost = NSHostingView(rootView: ShelfContentView(store: fadeStore, ui: fadeUI, axis: axis))
                fadeHost.frame = NSRect(origin: .zero, size: size)
                fadeHost.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let reported = fadeUI.scrollEdges.contentFrame
                // Nine upright cards: 10 + 9×148 + 8×10 + 4 = 1426. Nine bar cards: 10 + 9×144 + 8×10 + 4 = 1390.
                let expected: CGFloat = axis == .vertical ? 1426 : 1390
                let length = axis == .vertical ? reported.height : reported.width
                let start = axis == .vertical ? reported.minY : reported.minX
                check(length == expected && start == 0,
                      "fade/wiring [\(tag)]: the list reports its frame — \(Int(expected)) long, at the start (got \(reported))")
                guard let scroll = findScrollView(fadeHost) else {
                    check(false, "fade/wiring [\(tag)]: no NSScrollView under the hosting view — nothing to drive")
                    return
                }
                // Pixels. `cacheDisplay` renders the mask; the fade lives in ALPHA (the view has no
                // opaque backdrop — a card fading into nothing keeps its colour and loses alpha;
                // an RGB-only comparison once read the two shots as identical, 2026-09-07).
                func grab() -> NSBitmapImageRep {
                    let rep = fadeHost.bitmapImageRepForCachingDisplay(in: fadeHost.bounds)!
                    fadeHost.cacheDisplay(in: fadeHost.bounds, to: rep)
                    return rep
                }
                // Band geometry in host points. The list is the host minus its footer (32 under
                // the upright list, 72 right of the bar); bands inset 6 from the sides.
                let listEnd = axis == .vertical ? size.height - 32 : size.width - 72
                func band(_ from: CGFloat, _ to: CGFloat) -> CGRect {
                    axis == .vertical
                        ? CGRect(x: 6, y: from, width: size.width - 12, height: to - from)
                        : CGRect(x: from, y: 6, width: to - from, height: size.height - 12)
                }
                let w = size.width
                /// Live is dimmer than the control across `full`, dimmest in `edge`, recovered in
                /// `inner`. Each strip judged as its own live/control ratio — the strips hold
                /// different content (a card here, the gap between two cards there).
                func judgeFaded(_ live: NSBitmapImageRep, _ control: NSBitmapImageRep,
                                full: CGRect, edge: CGRect, inner: CGRect, _ what: String) {
                    let fullLive = meanAlpha(live, full, hostWidth: w), fullCtrl = meanAlpha(control, full, hostWidth: w)
                    let edgeLive = meanAlpha(live, edge, hostWidth: w), edgeCtrl = meanAlpha(control, edge, hostWidth: w)
                    let innerLive = meanAlpha(live, inner, hostWidth: w), innerCtrl = meanAlpha(control, inner, hostWidth: w)
                    check(fullLive < fullCtrl * 0.8,
                          "fade/pixels [\(tag)]: \(what) is dimmer live than in the control "
                          + "(mean alpha \(String(format: "%.3f", fullLive)) vs \(String(format: "%.3f", fullCtrl)))")
                    let edgeRatio = edgeCtrl > 0.005 ? edgeLive / edgeCtrl : 1
                    let innerRatio = innerCtrl > 0.005 ? innerLive / innerCtrl : 1
                    check(edgeRatio < 0.4 && (innerCtrl < 0.005 || (innerRatio > 0.6 && edgeRatio < innerRatio)),
                          "fade/pixels [\(tag)]: \(what) is deepest at the edge and recovers inward "
                          + "(edge keeps \(String(format: "%.2f", edgeRatio)) of its alpha, 32–40pt in keeps \(String(format: "%.2f", innerRatio)))")
                }
                // At the START: the trailing band fades (this is the only position where the
                // trailing gradient has any length, so a trailing gradient drawn the wrong way
                // can only be seen here), the leading band does not.
                let startLive = grab()
                fadeUI.scrollEdges.probeDisabled = true
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let startCtrl = grab()
                fadeUI.scrollEdges.probeDisabled = false
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                judgeFaded(startLive, startCtrl, full: band(listEnd - 40, listEnd),
                           edge: band(listEnd - 8, listEnd), inner: band(listEnd - 40, listEnd - 32),
                           "at the start, the trailing band")
                check(abs(meanAlpha(startLive, band(0, 40), hostWidth: w) - meanAlpha(startCtrl, band(0, 40), hostWidth: w)) < 0.01,
                      "fade/pixels [\(tag)]: at the start, the leading band is untouched")
                // The document view SwiftUI puts in there reports a zero frame; the reported
                // content length is the real one. The clip does not clamp, so clamp here.
                let clip = scroll.contentView
                let viewport = axis == .vertical ? clip.bounds.height : clip.bounds.width
                let maxOffset = length - viewport
                clip.scroll(to: axis == .vertical ? NSPoint(x: 0, y: maxOffset) : NSPoint(x: maxOffset, y: 0))
                scroll.reflectScrolledClipView(clip)
                fadeHost.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let scrolled = fadeUI.scrollEdges.contentFrame
                let end = ShelfContentView.overhang(contentFrame: scrolled, viewport: clip.bounds.size, axis: axis)
                check(end.trailing < 0.5 && end.leading > 500,
                      "fade/wiring [\(tag)]: after a real scroll to the end nothing is hidden past it and the rest is "
                      + "before it (frame \(scrolled), overhang \(end))")

                // At the END: the leading band fades, the trailing one is untouched.
                let live = grab()
                fadeUI.scrollEdges.probeDisabled = true // same mask, both lengths zero
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let control = grab()
                judgeFaded(live, control, full: band(0, 40), edge: band(0, 8), inner: band(32, 40),
                           "at the end, the leading band")
                let trailLive = meanAlpha(live, band(listEnd - 40, listEnd), hostWidth: w)
                let trailCtrl = meanAlpha(control, band(listEnd - 40, listEnd), hostWidth: w)
                check(abs(trailLive - trailCtrl) < 0.01,
                      "fade/pixels [\(tag)]: and the trailing band is untouched — nothing is hidden past it "
                      + "(\(String(format: "%.3f", trailLive)) vs \(String(format: "%.3f", trailCtrl)))")
                // Absolute, on the live shot alone: the last card's tail is as opaque as the strip
                // just before it. Catches a mask that is short of the end in BOTH shots (a spacing
                // slipped into the mask stack, say), which a live-vs-control comparison cannot see.
                let tail = meanAlpha(live, band(listEnd - 12, listEnd - 4), hostWidth: w)
                let beforeTail = meanAlpha(live, band(listEnd - 20, listEnd - 12), hostWidth: w)
                // Card body is a faint fill (alpha ≈ 0.03), so the tolerance is relative.
                check(tail > 0.01 && abs(tail - beforeTail) < beforeTail * 0.2,
                      "fade/pixels [\(tag)]: the last card's tail is as opaque as the strip before it "
                      + "(\(String(format: "%.3f", tail)) vs \(String(format: "%.3f", beforeTail)))")
            }
            fadeStanza(axis: .vertical, host: CGSize(width: 168, height: 558))
            fadeStanza(axis: .vertical, host: CGSize(width: 168, height: 700))
            fadeStanza(axis: .horizontal, host: CGSize(width: 860, height: 140))

            // The panel writes the resting length every time it positions itself.
            let restStore = ShelfStore()
            restStore.removeAll()
            for f in fadeFiles { restStore.add(urls: [f]) }
            let restPC = PanelController(store: restStore)
            // Both edges, each its own write site: minus the 32 footer row under the upright
            // list, minus the 72 end cap right of the bar. Edge put back as found afterwards.
            let restEdgeBefore = SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge]
            for edge in [SwoopSettings.DockEdge.right, .bottom] {
                SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge] = edge.rawValue
                restPC.probeUIState.scrollEdges.restingViewport = -1
                let restFrame = restPC.probeTargetFrame(on: screen)
                let restExpected = edge == .right ? restFrame.height - 32 : restFrame.width - 72
                check(restPC.probeUIState.scrollEdges.restingViewport == restExpected,
                      "fade/resting [\(edge.rawValue)]: the panel wrote the list's settled length, the frame minus its footer "
                      + "(got \(restPC.probeUIState.scrollEdges.restingViewport), expected \(restExpected))")
            }
            SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge] = restEdgeBefore

            for f in fadeFiles { try? FileManager.default.removeItem(at: f) }

            // Option-drag scope, driven through the real decision the cell makes.
            check(ShelfItemNSView.takesWholeShelf(optionHeld: true, shelfCount: 3),
                  "grab/option: option on a three-card shelf takes all three")
            check(!ShelfItemNSView.takesWholeShelf(optionHeld: false, shelfCount: 3),
                  "grab/option: without option a plain drag stays on its own card")
            check(!ShelfItemNSView.takesWholeShelf(optionHeld: true, shelfCount: 1),
                  "grab/option: a one-card shelf has nothing extra to take")
            let grabStore = ShelfStore()
            grabStore.removeAll()
            var grabFiles: [URL] = []
            for i in 0..<3 {
                let f = FileManager.default.temporaryDirectory.appendingPathComponent("probe6-grab-\(i).txt")
                try? "x".write(to: f, atomically: true, encoding: .utf8)
                grabFiles.append(f); grabStore.add(urls: [f])
            }
            if let first = grabStore.entries.first {
                let grabCell = ShelfItemNSView(entry: first)
                grabCell.wholeShelfPayload = { ShelfContentView.wholeShelfPayload(store: grabStore) }
                grabCell.batchPayload = { nil }
                check(grabCell.probeBatchCount(optionHeld: true) == 3,
                      "grab/option: the cell really hands the whole shelf over "
                      + "(got \(grabCell.probeBatchCount(optionHeld: true)) of 3)")
                check(grabCell.probeBatchCount(optionHeld: false) == 0,
                      "grab/option: without option it falls through to the single-card path")
                // The whole-shelf payload resolves every card's bookmark; a plain drag must not
                // build it at all (2026-09-25 — it used to be built and thrown away every time).
                var wholeBuilt = 0
                grabCell.wholeShelfPayload = { wholeBuilt += 1; return ShelfContentView.wholeShelfPayload(store: grabStore) }
                _ = grabCell.probeBatchCount(optionHeld: false)
                check(wholeBuilt == 0, "grab/option: without ⌥ the cell never calls its ⌥ whole-shelf builder (built \(wholeBuilt)×)")
                _ = grabCell.probeBatchCount(optionHeld: true)
                check(wholeBuilt == 1, "grab/option: an option-drag builds it exactly once (built \(wholeBuilt)×)")
            } else {
                check(false, "grab/option: could not build the three-card shelf")
            }
            for f in grabFiles { try? FileManager.default.removeItem(at: f) }
            grabStore.removeAll()

            try? FileManager.default.removeItem(at: scaleFile)
        }

        // AppKit actually built.
        // Force the hover state for this whole section. Without it the lock is hidden
        // for the trivial reason that nothing is hovered, and the "unlocked shows no
        // lock" assertion below passes under the old rule too — i.e. proves nothing.
        // (Caught by mutation-testing that assertion, 2026-08-17.)
        setenv("SWOOP_FORCE_HOVER", "1", 1)
        defer { unsetenv("SWOOP_FORCE_HOVER") }
        for (axis, expected, label) in [(Axis.horizontal, ItemCardView.CardMetrics.bar.cardHeight, "bottom"),
                                        (Axis.vertical, ItemCardView.CardMetrics.upright.cardHeight, "right")] {
            let wiringStore = ShelfStore()
            let probeFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("probe6-wiring-\(label).txt")
            try? "x".write(to: probeFile, atomically: true, encoding: .utf8)
            wiringStore.add(urls: [probeFile])
            let host = NSHostingView(rootView: ShelfContentView(
                store: wiringStore, ui: ShelfUIState(), showsRim: false, axis: axis))
            host.sizingOptions = []
            host.frame = axis == .horizontal
                ? NSRect(x: 0, y: 0, width: PanelController.barMinWidth, height: PanelController.barHeight)
                : NSRect(x: 0, y: 0, width: PanelController.width, height: 194)
            host.layoutSubtreeIfNeeded()
            spin(0.25)
            func findCard(_ v: NSView) -> ShelfItemNSView? {
                if let c = v as? ShelfItemNSView { return c }
                for s in v.subviews { if let f = findCard(s) { return f } }
                return nil
            }
            let built = findCard(host)
            check(built != nil, "wiring/\(label): the real card view was built")
            if let built {
                check(abs(built.bounds.height - expected) < 0.5,
                      "wiring/\(label): the built card is \(Int(expected)) tall, so the edge's metrics reached it")
                // The lock disc and the ✕ disc must match item by item — same 18pt, same white
                // fill, same border, same shadow; only the 9pt glyph in the middle differs. The
                // 2026-08-16 check found the lock disc had an 18% black border and the ✕ disc
                // had none: in light captures the lock disc's edge measured a constant
                // (209,209,209) while the ✕ disc jumped straight to 255. The fix direction is to
                // give ✕ the border (removing the lock's would let ✕ blur into a white
                // thumbnail, a known visual pitfall).
                let widths = built.probeDiscBorderWidths
                check(widths.remove == widths.lock && widths.lock > 0,
                      "chrome/\(label): lock and ✕ discs share a non-zero border width"
                      + " (✕ \(widths.remove), lock \(widths.lock))")
                let colors = built.probeDiscBorderColors
                check(colors.remove != nil && colors.lock != nil
                        && CFEqual(colors.remove!, colors.lock!),
                      "chrome/\(label): lock and ✕ discs share the same border color")
                let fills = built.probeDiscFills
                check(fills.remove != nil && fills.lock != nil
                        && CFEqual(fills.remove!, fills.lock!),
                      "chrome/\(label): lock and ✕ discs share the same fill color")

                let name = ItemCardView.CardChrome.nameSlotFrame(in: built.bounds, metrics: built.metrics)
                let lock = built.probeLockFrame
                let expectedLock = ItemCardView.CardChrome.lockFrame(in: built.bounds, metrics: built.metrics)
                check(abs(lock.origin.x - expectedLock.origin.x) < 0.5
                        && abs(lock.origin.y - expectedLock.origin.y) < 0.5
                        && abs(lock.width - expectedLock.width) < 0.5
                        && abs(lock.height - expectedLock.height) < 0.5,
                      "wiring/\(label): lock button sits at the thumbnail-corner chrome frame")
                // WHEN the lock shows, not just where. Decided 2026-08-16: an unlocked
                // card shows no lock at all, hover included — an open padlock said
                // "this one is not locked", which is the default for every file and so
                // carries no information, while costing a second 18pt disc beside ✕ on
                // every hover. The geometry assertions above are all satisfied by a
                // permanently hidden button, so without this one the whole rule could
                // be deleted and the probe would stay green.
                check(!built.probeLockVisible,
                      "wiring/\(label): an unlocked card shows no lock, even hovered")
                check(!lock.intersects(name),
                      "wiring/\(label): lock does not overlap the filename slot")
                check(lock.minY >= name.maxY,
                      "wiring/\(label): lock sits entirely above the filename")
            }
            try? FileManager.default.removeItem(at: probeFile)
        }
        // The placeholder card has its OWN copy of the card's slot arithmetic
        // (PendingDropCardView), and it does not follow `nameLines` faithfully:
        // it floors the name slot at one line, because a placeholder with no
        // words at all would read as a dead tile. That is a deliberate choice,
        // but it means the two heights can drift apart, and the drift is
        // invisible on screen — ShelfContentView pins the placeholder to
        // `cardHeight` with a .frame, so an oversized one is simply squashed and
        // clipped rather than reported.
        //
        // Neither production metric hits it today (both reserve two lines). The
        // assertion is written against every metrics the app can actually
        // SELECT, not against the two literals, so a future nameless card would
        // land on it: measured, a `nameLines: 0` metric with a 96 thumbnail
        // wants 140 for a 116-tall card, i.e. 24 points of silent overflow.
        for axis in [Axis.vertical, Axis.horizontal] {
            let m = ItemCardView.CardMetrics.forAxis(axis)
            let pendingStore = ShelfStore()
            _ = pendingStore.beginPendingDrop(expectedFiles: 1,
                                              directory: FileManager.default.temporaryDirectory)
            guard let drop = pendingStore.pendingDrops.first else {
                check(false, "placeholder/\(axis): a pending drop could be started")
                continue
            }
            let host = NSHostingView(rootView: PendingDropCardView(drop: drop, metrics: m)
                                        .frame(width: ItemCardView.cardWidth))
            host.layoutSubtreeIfNeeded()
            check(abs(host.fittingSize.height - m.cardHeight) < 0.5,
                  "placeholder/\(axis): the receiving card wants exactly \(Int(m.cardHeight))"
                    + " — the same height as a real card, so nothing is clipped")
        }

        check(bottom.width == PanelController.barMinWidth,
              "bottom edge: an empty shelf sits at the minimum width, it does not shrink to fit")
        check(bottom.minY <= screen.visibleFrame.minY,
              "bottom edge: flush with the bottom, no sub-point slit to lose a drop in")
        // visibleFrame, not frame: a Dock along the bottom has to push the shelf
        // above it, or half the shelf sits under the Dock and the drop lands on
        // whatever icon is there.
        check(bottom.minY >= screen.frame.minY,
              "bottom edge: never below the screen itself")
        check(abs(bottom.midX - screen.visibleFrame.midX) <= 1,
              "bottom edge: centred on the usable width")
        // Growth: the shelf must never get SMALLER when it receives a file — the
        // whole reason the minimum width exists. Run on a THROWAWAY store and
        // controller: `store` and `pc` carry the state every later assertion in
        // this file reads, and loading them here silently rewrote the outcome of
        // the show/hide section further down (caught on the first run).
        let growthStore = ShelfStore()
        let growthPC = PanelController(store: growthStore)
        let seed = FileManager.default.temporaryDirectory
            .appendingPathComponent("probe6-bottom-growth.txt")
        try? "x".write(to: seed, atomically: true, encoding: .utf8)
        growthStore.add(urls: [seed])
        let bottomOneCard = growthPC.probeTargetFrame(on: screen)
        check(bottomOneCard.width >= bottom.width,
              "bottom edge: catching the first file never narrows the shelf")
        check(bottomOneCard.height == PanelController.barHeight,
              "bottom edge: height stays put as cards arrive (only the length grows)")
        // Put the throwaway controller back to sleep. Adding a file made it show
        // itself (that is what `entriesChanged` is for), and a SHOWN controller
        // keeps answering the screen-parameters notification — which the
        // hidden-state section below counts reposition lines against. Left
        // running it fails an assertion 200 lines away, for a reason nothing in
        // that assertion's text would ever point at.
        growthPC.hide(reason: "probe-growth-done")
        growthStore.removeAll()
        try? FileManager.default.removeItem(at: seed)
        SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge] =
            SwoopSettings.DockEdge.right.rawValue
        check(pc.probeTargetFrame(on: screen) == target,
              "switching the edge back reproduces the original right-edge frame")

        // Full-screen visibility contract (2026-07-29 regression guard): the shelf
        // must carry .canJoinAllApplications — the ONLY bit that lets a window
        // join another app's full-screen Space. Losing it silently reproduces the
        // "shelf invisible over a full-screen Electron app" bug, which no other
        // assertion here would catch. Level stays at .statusBar on purpose:
        // raising it to .screenSaver breaks drag-and-drop ONTO the panel.
        let cb = pc.probePanel.collectionBehavior
        check(cb.contains(.canJoinAllApplications),
              "panel joins other apps' full-screen Spaces (.canJoinAllApplications)")
        check(cb.contains(.canJoinAllSpaces) && cb.contains(.stationary),
              "panel keeps canJoinAllSpaces + stationary")
        check(pc.probePanel.level.rawValue == 25,
              "panel level stays .statusBar=25 (higher levels kill drop-onto-panel)")
        // At most one bit from each NSWindow constraint group, or AppKit ignores
        // the whole set: Primary/Auxiliary/CanJoinAllApplications is one group.
        check(!cb.contains(.primary) && !cb.contains(.auxiliary),
              "no conflicting bit from the Primary/Auxiliary/CanJoinAllApplications group")

        // ---- Edge-zone geometry (decided 2026-07-31: drag toward the right edge, pop only when nearly there)
        // Pure static checks — they must run unconditionally. They used to sit
        // inside the drag-pasteboard stanza, which self-skips whenever a live
        // Swoop is running, i.e. they never ran on the development machine.
        check(DragMonitor.edgeZoneWidth >= PanelController.width,
              "edge zone is at least as wide as the panel (no structural miss)")
        check(DragMonitor.cornerGuard > 0,
              "edge zone excludes screen corners (the user's hot corners stay usable)")
        // The FACTORY gate, not the live one: asserting the live value would make
        // the suite's verdict depend on which tier is selected in Settings.
        check(SwoopSettings.defaultMinTravel > 0 && SwoopSettings.defaultMinTravel <= 134,
              "factory travel gate below the smallest measured real use (134pt)")

        // ---- Sensitivity tier table (user-adjustable since v0.5.0)
        check(SwoopSettings.Sensitivity.allCases.allSatisfy { $0.minTravel > 0 },
              "every sensitivity tier keeps a non-zero travel gate")
        check(SwoopSettings.Sensitivity.sensitive.minTravel
                < SwoopSettings.Sensitivity.standard.minTravel
                && SwoopSettings.Sensitivity.standard.minTravel
                < SwoopSettings.Sensitivity.strict.minTravel,
              "sensitivity tiers are strictly increasing")
        // 200+ would leave ~20ms of headroom at the measured median drag speed —
        // betting the user releases slower than the panel arrives.
        check(SwoopSettings.Sensitivity.strict.minTravel <= 200,
              "strict tier stays under the 200pt headroom cliff")
        check(SwoopSettings.Sensitivity.standard.minTravel == SwoopSettings.defaultMinTravel,
              "factory tier and the standard tier are the same number")

        // ---- Settings storage round-trip. Cheap, but it catches the class of
        // mistake that is invisible in the UI and only shows up as "the setting
        // does nothing": a mistyped raw value, a getter reading another key, or
        // a factory default that disagrees with what the code claims.
        check(SwoopSettings.autoTriggerEnabled == true
                && SwoopSettings.sensitivity == .standard
                && SwoopSettings.claimKeyboardOnSummon == false
                && SwoopSettings.tapOnCatch == true,
              "settings factory defaults: auto-trigger on, standard tier, no keyboard claim, trackpad tap on")
        SwoopSettings.tapOnCatch = false
        check(SwoopSettings.tapOnCatch == false, "settings round-trip: trackpad tap off")
        SwoopSettings.tapOnCatch = true
        check(SwoopSettings.tapOnCatch == true, "settings round-trip: trackpad tap back on")
        for tier in SwoopSettings.Sensitivity.allCases {
            SwoopSettings.sensitivity = tier
            guard SwoopSettings.sensitivity == tier,
                  SwoopSettings.minTravel == tier.minTravel else {
                check(false, "settings round-trip for tier \(tier.rawValue)")
                break
            }
        }
        check(SwoopSettings.sensitivity == .strict && SwoopSettings.minTravel == 160,
              "settings round-trip: every tier stores and reads back, gate follows the tier")
        SwoopSettings.autoTriggerEnabled = false
        check(SwoopSettings.autoTriggerEnabled == false, "settings round-trip: master switch stores")
        SwoopSettings.autoTriggerEnabled = true
        SwoopSettings.sensitivity = .standard

        // ---- shouldSummon pure verdict (synthetic geometry, no mouse moved)
        let vis = NSRect(x: 0, y: 0, width: 1147, height: 745)
        let inZone = NSPoint(x: vis.maxX - 40, y: vis.midY)     // well inside the zone
        let gate = SwoopSettings.Sensitivity.standard.minTravel
        func verdict(_ cursor: NSPoint, _ travel: Double,
                     neighbor: Bool = false, on: Bool = true,
                     gate: Double = SwoopSettings.Sensitivity.standard.minTravel,
                     edge: SwoopSettings.DockEdge = .right) -> Bool {
            DragMonitor.shouldSummon(cursor: cursor, visible: vis, travel: travel,
                                     hasNeighborBeyondEdge: neighbor,
                                     autoTriggerEnabled: on, minTravel: gate, edge: edge)
        }
        check(verdict(inZone, gate + 1), "in zone with travel over the gate: summons")
        check(!verdict(inZone, gate + 1, on: false),
              "master switch off: never summons (auto-trigger disabled)")
        check(!verdict(inZone, gate - 1), "travel one point short of the gate: no summon")
        check(!verdict(NSPoint(x: vis.maxX - DragMonitor.edgeZoneWidth - 1, y: vis.midY), gate + 1),
              "cursor one point outside the zone: no summon")
        check(!verdict(NSPoint(x: inZone.x, y: vis.minY + DragMonitor.cornerGuard - 1), gate + 1),
              "cursor inside the bottom corner guard: no summon (hot corner protected)")
        check(!verdict(NSPoint(x: inZone.x, y: vis.maxY - DragMonitor.cornerGuard + 1), gate + 1),
              "cursor inside the top corner guard: no summon")
        check(!verdict(inZone, gate + 1, neighbor: true),
              "another screen to the right: edge is a doorway, no summon")
        // The tiers are not decoration: one travel value, two different verdicts.
        let between = (SwoopSettings.Sensitivity.sensitive.minTravel
                        + SwoopSettings.Sensitivity.standard.minTravel) / 2
        check(verdict(inZone, between, gate: SwoopSettings.Sensitivity.sensitive.minTravel)
                && !verdict(inZone, between, gate: SwoopSettings.Sensitivity.standard.minTravel),
              "sensitivity tiers actually change the verdict")

        // ---- bottom edge (decided 2026-08-07). Same verdict function, other axis:
        // the zone runs along the bottom and the corner guard along x.
        let inBottom = NSPoint(x: vis.midX, y: vis.minY + 40)
        check(verdict(inBottom, gate + 1, edge: .bottom),
              "bottom edge: in zone with travel over the gate: summons")
        check(!verdict(inBottom, gate - 1, edge: .bottom),
              "bottom edge: travel short of the gate: no summon")
        check(!verdict(NSPoint(x: vis.midX, y: vis.minY + DragMonitor.edgeZoneWidth + 1),
                       gate + 1, edge: .bottom),
              "bottom edge: cursor one point above the zone: no summon")
        check(!verdict(NSPoint(x: vis.minX + DragMonitor.cornerGuard - 1, y: inBottom.y),
                       gate + 1, edge: .bottom),
              "bottom edge: bottom-left corner guard holds (hot corner protected)")
        check(!verdict(NSPoint(x: vis.maxX - DragMonitor.cornerGuard + 1, y: inBottom.y),
                       gate + 1, edge: .bottom),
              "bottom edge: bottom-right corner guard holds (show-desktop gesture protected)")
        check(!verdict(inBottom, gate + 1, neighbor: true, edge: .bottom),
              "bottom edge: another screen below: edge is a doorway, no summon")
        // The two edges must not answer for each other: a cursor parked at the
        // right edge is NOT in the bottom zone, and vice versa. Without this the
        // whole setting could be wired to nothing and every assertion above would
        // still pass.
        check(!verdict(inZone, gate + 1, edge: .bottom),
              "right-edge cursor is not in the bottom zone")
        check(!verdict(inBottom, gate + 1, edge: .right),
              "bottom-edge cursor is not in the right zone")
        // Zone depth must clear the panel's own extent on either edge, or a drop
        // could land ON the shelf without ever having crossed the zone.
        check(DragMonitor.edgeZoneWidth >= PanelController.width
                && DragMonitor.edgeZoneWidth >= PanelController.barHeight,
              "zone depth clears the panel extent on both edges")

        pc.show(on: screen, reason: "probe")
        spin(0.5)
        check(pc.isShown, "show: isShown set")
        check(pc.probePanel.frame == target, "show: settled exactly on targetFrame")

        // Screen-change while shown: reposition lands on targetFrame, no animation
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        spin(0.1)
        check(pc.probePanel.frame == pc.probeTargetFrame(on: screen),
              "screen change while shown: repositioned onto live targetFrame")
        check(logText().contains("panel: repositioned after screen change"),
              "screen change while shown: reposition logged")

        // Mid-hide takeover. Semantics changed 2026-07-31 with the edge-zone
        // trigger: show() now places the frame INSTANTLY and animates opacity
        // only, so a show interrupting a hide lands on target immediately rather
        // than reversing along the slide path. The property that matters — never
        // restarting from off-screen — still holds, and the drop target is now
        // live from the first frame, which is the whole point.
        // macOS stops driving window animations while the display is asleep, so
        // the slide-out never runs and every assertion that observes it reports
        // a failure that has nothing to do with the code. Measured 2026-07-31:
        // the same three assertions went red on the UNMODIFIED sources at HEAD
        // the moment the screen went dark (display sleep set to 5 minutes; the
        // first red run landed exactly 5 minutes after the last keystroke), and
        // came back green once it woke. Skipping with a stated reason is the
        // same discipline the drag-pasteboard stanza below already follows — a
        // probe suite that cries wolf when nobody is at the keyboard is worse
        // than one that says plainly what it could not check.
        let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0

        pc.hide(reason: "probe")
        // Catch the slide as soon as it has moved at all — polling at 20 ms so
        // the sample still lands mid-flight rather than after the 0.25 s slide
        // has finished.
        waitUntil { pc.probePanel.frame.origin.x > target.origin.x }
        let mid = pc.probePanel.frame.origin.x
        if displayAsleep {
            print("SKIP  hide: slide-out assertions (display asleep — macOS is not running window animations)")
        } else {
            check(mid > target.origin.x, "hide: slide-out in flight (frame moved toward the edge)")
            check(mid < screen.frame.maxX, "hide: slide-out not yet finished at capture time")
        }
        pc.show(on: screen, reason: "probe-takeover")
        check(pc.probePanel.frame == target,
              "mid-hide show: frame lands on target instantly (drop target live at once)")
        check(pc.probePanel.frame.origin.x < screen.frame.maxX,
              "mid-hide show: never restarts from off-screen")
        // Same reason as above: the fade is 0.18 s of animation, but how long
        // that takes in wall-clock depends on how busy the machine is.
        waitUntil { pc.probePanel.alphaValue == 1 }
        let settledAlpha = pc.probePanel.alphaValue
        if settledAlpha != 1 { print("   [diag] alpha after takeover=\(settledAlpha) frame=\(pc.probePanel.frame)") }
        check(pc.probePanel.frame == target && settledAlpha == 1,
              "mid-hide show: settles on targetFrame at full alpha")

        // Screen-change while hidden: stale screen dropped, panel NOT summoned
        pc.hide(reason: "probe")
        waitUntil {
            pc.probePanel.alphaValue == 0
                && pc.probePanel.frame.origin.x >= screen.frame.maxX - 1
        }
        // Hidden state contract (2026-07-30 root-cause fix): the panel hides by
        // sitting off-screen at alpha 0 and must STAY ordered-in. Re-introducing
        // orderOut here brings back the invisible-shelf bug — re-joining the
        // user's Space during a drag fails ~30% of the time on a full-screen
        // Space (measured 8/27), and it is silent when it does.
        if displayAsleep {
            print("SKIP  hidden: transparent + parked assertions (display asleep — the hide"
                  + " animation that produces that state never ran)")
        } else {
            check(pc.probePanel.alphaValue == 0, "hidden: panel is fully transparent")
            check(pc.probePanel.frame.origin.x >= screen.frame.maxX - 1,
                  "hidden: panel parked at/behind the screen edge")
        }
        // canBecomeKey mirrors allowsKeyStatus (ShelfPanel overrides it) — reads
        // the same gate through the plain NSPanel the probe seam hands back.
        check(!pc.probePanel.canBecomeKey, "hidden: key gate closed (keyboard rule intact)")
        let repositionsBefore = logText().components(separatedBy: "panel: repositioned").count
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        spin(0.1)
        check(!pc.isShown, "screen change while hidden: panel stays hidden (re-shows only when cards grow)")
        check(logText().components(separatedBy: "panel: repositioned").count == repositionsBefore,
              "screen change while hidden: no reposition performed")

        // ---- Keyboard rule: "take the keyboard when I summon the shelf" (opt-in, off by
        // default). The invariant under test is not "the setting works" but
        // "the gate can still be CLOSED" — opening allowsKeyStatus without a
        // selection would strand it open forever (clearSelection early-returns
        // on an empty selection), which is exactly how the hidden-state contract
        // above would silently rot.
        let scratch = URL(fileURLWithPath: env["SWOOP_PROBE_HOME"] ?? NSTemporaryDirectory())
            .appendingPathComponent("a5", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let a5File = scratch.appendingPathComponent("card.txt")
        try? "a5".write(to: a5File, atomically: true, encoding: .utf8)

        SwoopSettings.probeOverrides[SwoopSettings.Key.claimKeyboard] = true
        pc.toggle()                                   // empty shelf
        spin(0.1)
        check(!pc.probePanel.canBecomeKey,
              "keyboard claim on, shelf empty: keyboard NOT taken (nothing to preview)")
        pc.hide(reason: "probe")
        spin(0.4)

        store.add(urls: [a5File])
        spin(0.1)
        pc.hide(reason: "probe")                      // the add re-showed it
        spin(0.4)
        pc.toggle()                                   // now with a card aboard
        spin(0.1)
        check(pc.probePanel.canBecomeKey,
              "keyboard claim on, shelf non-empty: keyboard taken on summon")
        pc.hide(reason: "probe")
        spin(0.4)
        check(!pc.probePanel.canBecomeKey,
              "keyboard claim on: gate closes again on hide (not stranded open)")

        SwoopSettings.probeOverrides[SwoopSettings.Key.claimKeyboard] = false
        pc.toggle()
        spin(0.1)
        check(!pc.probePanel.canBecomeKey,
              "keyboard claim off (factory default): summon never takes the keyboard")
        pc.hide(reason: "probe")
        spin(0.4)
        store.removeAll()
        SwoopSettings.probeOverrides.removeValue(forKey: SwoopSettings.Key.claimKeyboard)

        // ---- Section B: DragMonitor self-drag guard + telemetry line
        if env["SWOOP_PROBE_SKIP_DRAGPB"] == "1" {
            print("SKIP  drag-pasteboard stanza: live Swoop instance running (run-headless.sh)")
        } else if NSEvent.pressedMouseButtons != 0 {
            print("SKIP  drag-pasteboard stanza: mouse button down, a real drag may be in flight")
        } else {
            let work = URL(fileURLWithPath: env["SWOOP_PROBE_HOME"] ?? NSTemporaryDirectory())
                .appendingPathComponent("dragpb", isDirectory: true)
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let fileA = work.appendingPathComponent("a.txt")
            let fileB = work.appendingPathComponent("b.txt")
            try? "a".write(to: fileA, atomically: true, encoding: .utf8)
            try? "b".write(to: fileB, atomically: true, encoding: .utf8)

            var began = 0
            var ended = 0
            let dm = DragMonitor()
            dm.onFileDragBegan = { _ in began += 1 }
            dm.onDragEnded = { ended += 1 }
            dm.start()
            let pb = NSPasteboard(name: .drag)

            // Self drag-out: changeCount digested, session never opens
            DragOutState.active = true
            pb.clearContents()
            pb.writeObjects([fileA as NSURL])
            spin(0.8)
            check(began == 0, "self drag-out: no session opened, panel never triggered")
            check(logText().contains("drag: self drag-out, session ignored"),
                  "self drag-out: digestion logged")

            // Flag cleared: external drags are still DETECTED. Note what changed
            // on 2026-07-31: detection no longer summons the panel — that now
            // waits for the cursor to reach the right-edge zone, which a headless
            // probe cannot drive (it must not move the user's mouse). So the
            // assertion is on confirmation, not on onFileDragBegan.
            DragOutState.active = false
            pb.clearContents()
            pb.writeObjects([fileB as NSURL])
            spin(1.0)
            check(logText().contains("drag: file drag confirmed"),
                  "external drag after flag cleared: file drag confirmed")
            check(began == 0,
                  "confirmation alone does NOT summon the panel (edge zone gates it)")
            check(ended >= 1, "external drag: session ended via poll fallback")
            check(logText().contains("drag: metrics dur="),
                  "telemetry: metrics line written at session end")
            // fn values are LIVE hardware state — never assert them (this Mac
            // reads the fn bit latched-on in shell context, measured 2026-07-26; a
            // probe must also survive someone genuinely holding fn).
            check(logText().contains(" fn0=") && logText().contains(" fnEdge=")
                    && logText().contains(" fileDrag=true"),
                  "telemetry: fn edge fields present and file-drag flag carried")
            check(logText().contains(" src="), "telemetry: source app field carried")

            // No ghost session after the flag round-trip
            spin(0.4)
            check(began == 0, "no ghost summon resurrected after flag round-trip")

            // (The edge-zone geometry assertions used to live here. They are pure
            // static checks that never needed the drag stub — and parking them
            // inside this stanza meant they did not run at all on the development machine,
            // where a live Swoop makes run-headless.sh skip the whole block.
            // Moved to Section A, 2026-07-31.)
            check(logText().contains("summoned="),
                  "telemetry records whether the shelf was summoned")
            check(logText().contains(" from=(") && logText().contains(" to=("),
                  "telemetry records start/end coordinates (edge-rule effect is measurable)")
            dm.stop()
            pb.clearContents()
        }

        // ---- Menu-bar drop beacon: same hidden-state contract as the shelf --------
        //
        // The beacon is a bit-for-bit copy of the shelf's window configuration
        // (LSUIElement app, nonactivating, .statusBar level, canJoinAllApplications),
        // so what was found on 2026-07-30 applies here too: ordering it out on every
        // hide means re-joining the user's Space on every show, and doing that during a
        // drag fails ~30% of the time, silently. v0.7.9 shipped it with `orderOut` in
        // hide() and its only orderFront inside show() — i.e. both halves wrong.
        // These assertions are what stops that coming back.
        if let mainScreen = NSScreen.mainDisplay() {
            let beacon = StatusDropBeacon()
            beacon.establishSpaceMembership()
            spin(0.2)
            check(beacon.isVisible, "beacon: ordered in once at launch (Space membership settled)")
            check(beacon.alphaValue == 0, "beacon: invisible until a drag needs it")
            check(beacon.frame.minX >= mainScreen.frame.maxX - 1,
                  "beacon: parked beyond the main display while idle")

            // Near the RIGHT end of the menu bar, where a real status item sits. The
            // first version centred it horizontally, which put the plate nowhere near
            // the right-edge shelf — so `intersects` was false on the x axis and the
            // vertical clearance the assertion claims to test was never exercised.
            // (Raising the shelf's cap from 75% to 99% left it green. Found 2026-08-17.)
            // ---- Menu-bar glyph: the contract for three system behaviours ----------------
            //
            // v0.7.9 through v0.8.0 build 35 moved the icon from the system button onto a
            // custom-drawn overlay (`button.image = nil` + `setAccessibilityElement(false)`),
            // losing three behaviours only the system button provides in one go: the template
            // image auto-highlights while the menu is open, VoiceOver reads it as a button,
            // and ⌘-drag rearranges menu-bar icons. The icon is back on the button; these
            // assertions pin it there.
            //
            // Asserted against `StatusItemGlyph`, not `StatusItemController` — the latter pulls
            // in SettingsView, which imports KeyboardShortcuts (an SPM package) that bare
            // swiftc cannot compile.
            for accepting in [false, true] {
                let glyph = StatusItemGlyph.image(accepting: accepting)
                check(glyph != nil,
                      "statusitem/\(accepting ? "accepting" : "idle"): glyph is available")
                check(glyph?.isTemplate == true,
                      "statusitem/\(accepting ? "accepting" : "idle"): glyph is a template image"
                      + " (the system relies on this bit to highlight it while the menu is open; a custom bitmap is left out)")
            }
            // Compare pixels, not object identity: `image()` creates a new NSImage on every
            // call, so an `!==` assertion is always green — it passes even when both states
            // return the same symbol name (caught by mutation testing on 2026-08-25).
            let idleBits = StatusItemGlyph.image(accepting: false)?.tiffRepresentation
            let acceptingBits = StatusItemGlyph.image(accepting: true)?.tiffRepresentation
            check(idleBits != nil && acceptingBits != nil && idleBits != acceptingBits,
                  "statusitem: the accepting state swaps in a different glyph (compared byte for byte, not by identity)")

            check(StatusItemGlyph.forwardsToSystem(.command),
                  "statusitem: a ⌘-click is handed back to the system button for menu-bar rearranging")
            check(!StatusItemGlyph.forwardsToSystem([]),
                  "statusitem: a plain click is not handed back; we open the menu ourselves")
            check(!StatusItemGlyph.forwardsToSystem(.option),
                  "statusitem: ⌥ is not the rearrange gesture, the menu opens as usual")
            // In drag and drop, ⌘ is the "force move" modifier. This pins that the decision
            // looks only at the modifiers of the click event and never enters hitTest — if it
            // did, ⌘-dragging a file onto the icon would break entirely (⌥ copies, ⌘ moves).
            check(!StatusItemGlyph.forwardsToSystem([.shift, .option, .control]),
                  "statusitem: no modifier combination other than ⌘ is handed back")

            // The plate must be system glass, not a custom-drawn colour plate. From v0.7.9
            // through v0.8.0 build 35 it was `NSColor(white:alpha: 0.96)` filling a Bézier
            // path — on-screen captures read "swap the backdrop colour and the plate changes
            // by only 7", i.e. nearly opaque (a known visual pitfall), and it made the plate
            // and the shelf beside it look like two different materials. This only pins the
            // type; whether it really lets light through is a screen matter, verified by
            // captures in e2e/verify-beacon-glass.sh.
            let glassIsSystemMaterial: Bool = {
                if #available(macOS 26.0, *) { return beacon.probeGlassView is NSGlassEffectView }
                return beacon.probeGlassView is NSVisualEffectView
            }()
            check(glassIsSystemMaterial,
                  "beacon: the plate is a system glass view (got \(type(of: beacon.probeGlassView)))")

            let icon = NSRect(x: mainScreen.frame.maxX - 120, y: mainScreen.frame.maxY - 24,
                              width: 28, height: 22)
            beacon.show(under: icon)
            // With the icon far from the screen edge, show() does not clamp, so the caret must
            // point EXACTLY at the icon's centre line: offset exactly 0. Writing `<= 57.5` has
            // no discriminating power — the centred case is 0 anyway, so a wrong placement
            // would still pass (caught by mutation testing on 2026-08-25).
            check(beacon.probeCaretOffset == 0,
                  "beacon: with the icon far from the screen edge the caret points exactly at it (offset \(beacon.probeCaretOffset))")

            // Put the fake icon against the far right edge of the screen to force show() down
            // the clamping path. The expected 57.5 is hard-coded independently — half the 148
            // plate width, minus the 10 corner radius, minus the 6.5 caret half-width. Never
            // derive it from BeaconShape's constants (expected values must not come from the
            // code under test).
            beacon.show(under: NSRect(x: mainScreen.frame.maxX - 30, y: mainScreen.frame.maxY - 24,
                                      width: 28, height: 22))
            check(abs(beacon.probeCaretOffset) <= 57.5 && beacon.probeCaretOffset > 40,
                  "beacon: with the icon against the right screen edge the caret stops at the end of the straight segment (offset \(beacon.probeCaretOffset); "
                  + "unclamped it would be 66, which rides the caret onto the top-right corner and draws half a tip)")
            beacon.show(under: icon)
            waitUntil { beacon.frame.minX < mainScreen.frame.maxX }
            check(beacon.isVisible, "beacon: still ordered in after show")
            check(beacon.frame.maxY <= mainScreen.frame.maxY + 1 && beacon.frame.minX < mainScreen.frame.maxX,
                  "beacon: show places it on screen under the icon")

            // The plate and the shelf never share pixels, on either dock edge. This is
            // the reason the plate does NOT hide the shelf: v0.7.9 did, which left the
            // shelf gone for the rest of the drag, and putting it back on the way out
            // just made it strobe. If this ever stops holding, "leave the shelf alone"
            // stops being free and the decision has to be re-made rather than inherited.
            let plate = beacon.frame
            // Fill the shelf until it is against its own cap, so `probeTargetFrame`
            // reports the tallest frame the shelf can ever take. The first version of
            // this block measured the store as it was — empty, i.e. the 166pt minimum —
            // and paired it with a hand-written `visible.height * 0.875`, so it touched
            // PanelController's cap nowhere: changing 0.75 to 0.99 left it green while
            // a real full shelf overlapped the plate. Caught in a second look at
            // the same day's work, 2026-08-17.
            let fillDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("probe6-beacon-fill", isDirectory: true)
            try? FileManager.default.createDirectory(at: fillDir, withIntermediateDirectories: true)
            for i in 0..<24 {
                let f = fillDir.appendingPathComponent("fill-\(i).txt")
                try? "x".write(to: f, atomically: true, encoding: .utf8)
                store.add(urls: [f])
            }
            let previousEdge = SwoopSettings.dockEdge
            for edge in [SwoopSettings.DockEdge.right, SwoopSettings.DockEdge.bottom] {
                SwoopSettings.dockEdge = edge
                let tallest = pc.probeTargetFrame(on: mainScreen)
                check(!tallest.intersects(plate),
                      "beacon/\(edge == .right ? "right" : "bottom"): a shelf at its cap "
                      + "(\(Int(tallest.height))pt) still clears the plate")
            }
            SwoopSettings.dockEdge = previousEdge
            // The fill also has to have actually reached the cap, or the check above is
            // measuring a short shelf and proves nothing.
            SwoopSettings.dockEdge = .right
            let capped = pc.probeTargetFrame(on: mainScreen).height
            SwoopSettings.dockEdge = previousEdge
            check(capped >= (mainScreen.visibleFrame.height * 0.74).rounded(.down),
                  "beacon: the fill really did drive the shelf to its cap (\(Int(capped))pt)")
            store.removeAll()
            try? FileManager.default.removeItem(at: fillDir)

            beacon.hide()
            // Poll, do not sleep. This file already paid for that lesson on 2026-07-31:
            // the three hide assertions above it were fixed `spin()` waits and went red
            // whenever the machine was busy, on untouched code. A probe that is the
            // record we debug from must not report red because a build was running.
            waitUntil { beacon.frame.minX >= mainScreen.frame.maxX - 1 }
            if displayAsleep {
                print("SKIP  beacon: hidden-state assertions (display asleep — the fade that"
                      + " triggers the park never runs; a sleeping display does not tick animations)")
            } else {
                check(beacon.alphaValue == 0, "beacon: fully transparent after hide")
                check(beacon.frame.minX >= mainScreen.frame.maxX - 1,
                      "beacon: parked off-screen after hide, not ordered out")
                check(beacon.isVisible,
                      "beacon: STAYS ordered in after hide — never renegotiates its Space")
            }

            // The interleaving this file's beacon assertions were blind to until
            // 2026-08-17: hide starts a 0.1s fade whose completion parks the panel, and
            // the pointer crosses the sense zone again before it lands. Every assertion
            // above hides and then waits the fade out, so none of them ever had a show
            // in flight at completion time. A second look at the same day's
            // changes found the resulting stuck state; this is what would have caught it.
            if !displayAsleep {
                beacon.hide()
                // Re-show immediately, no sleep: the fade runs 0.1s, so a synchronous
                // re-show is always inside it. Timing this with a sleep would be the
                // flaky version of the same test.
                beacon.show(under: icon)
                beacon.alphaValue = 1
                // This one assertion IS a negative — "the stale completion did not park
                // it" — and a negative cannot be polled for: waiting until it is true
                // would just be waiting. So wait generously past the 0.1s fade instead,
                // and pair it with the positive check below, which polls.
                spin(0.6)
                check(beacon.frame.minX < mainScreen.frame.maxX,
                      "beacon: a re-show during the fade survives the old hide's parking")
                check(beacon.alphaValue > 0.5,
                      "beacon: and stays visible rather than fading to nothing")
                beacon.hide()
                waitUntil { beacon.frame.minX >= mainScreen.frame.maxX - 1 }
                check(beacon.frame.minX >= mainScreen.frame.maxX - 1,
                      "beacon: the hide that really is last still parks it")
            }
            beacon.orderOut(nil)
        }

        // ---- Section: file-type badge on document cards (added 2026-09-05)
        do {
            let tmp = FileManager.default.temporaryDirectory
            func u(_ n: String) -> URL { tmp.appendingPathComponent(n) }
            // Images carry the badge too (2026-09-06), on the frosted fill rather than a family colour.
            check(ItemCardView.TypeBadge.label(for: u("a.png")) == "PNG", "typebadge: png → PNG (images badge since 2026-09-06)")
            check(ItemCardView.TypeBadge.label(for: u("a.JPG")) == "JPG", "typebadge: JPG → JPG")
            check(ItemCardView.TypeBadge.label(for: u("a.heic")) == "HEIC", "typebadge: heic → HEIC")
            check(ItemCardView.TypeBadge.isImage(u("a.png")) && ItemCardView.TypeBadge.isImage(u("a.JPG"))
                  && ItemCardView.TypeBadge.isImage(u("a.heic")) && ItemCardView.TypeBadge.isImage(u("a.svg")),
                  "typebadge: png / JPG / heic / svg are images (frosted fill)")
            check(!ItemCardView.TypeBadge.isImage(u("notes.md")) && !ItemCardView.TypeBadge.isImage(u("a.pdf"))
                  && !ItemCardView.TypeBadge.isImage(u("noext")),
                  "typebadge: md / pdf / no-extension are not images (family fill stays)")
            // White on black at this alpha over a WHITE ground (the lightest photo possible) is
            // still ≥ 4.5:1; any darker picture only helps.
            do {
                let a = ItemCardView.TypeBadge.frostedAlpha
                let ground = 1 - a          // white × (1 − α) + black × α
                func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                let ratio = 1.05 / (lin(ground) + 0.05)
                check(ratio >= 4.5, "typebadge: white text on the frosted fill reads at ≥ 4.5:1 even over white (\(String(format: "%.2f", ratio)))")
            }
            check(ItemCardView.TypeBadge.label(for: u("noext")) == nil, "typebadge: no extension, no badge")
            check(ItemCardView.TypeBadge.label(for: u("a.markdown")) == nil, "typebadge: extensions longer than 5 characters stay off the pill")
            check(ItemCardView.TypeBadge.label(for: u("notes.md")) == "MD", "typebadge: md → MD")
            check(ItemCardView.TypeBadge.label(for: u("Sheet.xlsx")) == "XLSX", "typebadge: xlsx → XLSX")
            check(ItemCardView.TypeBadge.label(for: u("image.dmg")) == "DMG", "typebadge: dmg → DMG")
            // The badge sits on the PAPER, so the paper's fitted frame must be right: a 3:4 page
            // in the 124×88 zone is 66×88, a 16:9 photo is 124×70, a square is 88×88.
            let z = CGSize(width: 124, height: 88)
            check(CardHeroThumbnail.fittedSize(of: CGSize(width: 300, height: 400), in: z) == CGSize(width: 66, height: 88),
                  "typebadge: a portrait page fits to 66×88 (height-limited)")
            check(CardHeroThumbnail.fittedSize(of: CGSize(width: 1920, height: 1080), in: z) == CGSize(width: 124, height: 70),
                  "typebadge: a 16:9 picture fits to 124×70 (width-limited)")
            check(CardHeroThumbnail.fittedSize(of: CGSize(width: 512, height: 512), in: z) == CGSize(width: 88, height: 88),
                  "typebadge: a square fits to 88×88")
            for ext in ItemCardView.TypeBadge.familySamples {
                let ratio = ItemCardView.TypeBadge.whiteContrast(for: ext)
                check(ratio >= 4.5, "typebadge: white text on the \(ext) fill reads at ≥ 4.5:1 (\(String(format: "%.2f", ratio)))")
            }

            // End to end: the badge must actually PAINT on a document card and must NOT paint on
            // an image card. Label logic alone cannot prove the overlay is wired into the
            // thumbnail view, so the real shelf is rendered into a bitmap and the bottom-left
            // quadrant of each card's thumbnail zone is sampled for the md tint (51,107,204).
            // The window is ordered in off-screen first: a never-ordered window caches only
            // layer-backed content and would read as "no badge" for the wrong reason.
            // The "photo" is drawn here, not read from e2e/payload (so the probe does not
            // depend on the sample files): a landscape orange-to-red gradient, bright and saturated in every
            // pixel, so inside the fitted picture the only dark pixels are the frosted pill's.
            let photo = u("probe6-typebadge-photo.png")
            do {
                let photoRep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 900,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: photoRep)
                NSGradient(starting: NSColor(srgbRed: 1, green: 0.55, blue: 0, alpha: 1),
                           ending: NSColor(srgbRed: 1, green: 0.15, blue: 0.08, alpha: 1))!
                    .draw(in: NSRect(x: 0, y: 0, width: 1200, height: 900), angle: 30)
                NSGraphicsContext.restoreGraphicsState()
                try? photoRep.representation(using: .png, properties: [:])?.write(to: photo)
            }
            check(FileManager.default.fileExists(atPath: photo.path),
                  "typebadge: synthetic photo written (the frosted-badge card needs a picture)")
            let doc = u("probe6-typebadge.md")
            try? "# notes\n".write(to: doc, atomically: true, encoding: .utf8)
            // An extension QuickLook has no preview for: the card falls back to the system
            // icon, and the icon must NOT get a badge (it carries the type itself).
            let iconOnly = u("probe6-typebadge.zzz")
            try? "x".write(to: iconOnly, atomically: true, encoding: .utf8)
            let badgeStore = ShelfStore()
            badgeStore.removeAll()
            badgeStore.add(urls: [doc])
            badgeStore.add(urls: [photo])
            badgeStore.add(urls: [iconOnly])
            check(badgeStore.entries.count == 3, "typebadge: three cards on the render shelf (doc + photo + icon-only)")
            let badgeHost = NSHostingView(rootView: ShelfContentView(
                store: badgeStore, ui: ShelfUIState(), showsRim: false, axis: .vertical)
                .environment(\.colorScheme, .dark))
            badgeHost.sizingOptions = []
            let hostSize = NSSize(width: PanelController.width, height: 520)
            badgeHost.frame = NSRect(origin: .zero, size: hostSize)
            let badgeWindow = NSWindow(contentRect: badgeHost.frame, styleMask: [.borderless],
                                       backing: .buffered, defer: false)
            badgeWindow.contentView = badgeHost
            badgeWindow.isOpaque = false
            badgeWindow.backgroundColor = .clear
            badgeWindow.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
            badgeWindow.orderFrontRegardless()
            badgeHost.layoutSubtreeIfNeeded()
            spin(1.2)   // QuickLook thumbnails arrive asynchronously; the icon fallback also carries the badge
            var badgeCards: [ShelfItemNSView] = []
            func collectBadgeCards(_ v: NSView) {
                if let c = v as? ShelfItemNSView { badgeCards.append(c) }
                for sub in v.subviews { collectBadgeCards(sub) }
            }
            collectBadgeCards(badgeHost)
            check(badgeCards.count == 3, "typebadge: all three real card views were built")
            if badgeCards.count == 3 {
                // QuickLook delivers the md preview asynchronously and, on a busy machine, can
                // take a few seconds; until it lands the card shows the icon fallback, which
                // by design carries no badge. So the bitmap is re-taken until the pill shows
                // or six seconds pass — a timeout here is a real failure, a slow first read
                // is not.
                var rep = badgeHost.bitmapImageRepForCachingDisplay(in: badgeHost.bounds)!
                func retake() {
                    rep = badgeHost.bitmapImageRepForCachingDisplay(in: badgeHost.bounds)!
                    badgeHost.cacheDisplay(in: badgeHost.bounds, to: rep)
                }
                retake()
                let scale = CGFloat(rep.pixelsWide) / hostSize.width
                func tintPixels(in card: ShelfItemNSView, tint: (Double, Double, Double) = (51, 107, 204)) -> Int {
                    // The card's own metrics: since 2026-09-14 a lone picture card has its own height.
                    let zone = ItemCardView.CardChrome.thumbnailFrame(in: card.bounds, metrics: card.metrics)
                    // Bottom-left quadrant of the zone, in host coordinates.
                    let quadrant = card.convert(NSRect(x: zone.minX, y: zone.minY,
                                                       width: zone.width / 2, height: zone.height / 2), to: badgeHost)
                    var hits = 0
                    let x0 = Int(quadrant.minX * scale), x1 = Int(quadrant.maxX * scale)
                    // NSHostingView is flipped (top-left origin), so its coordinates map onto the
                    // bitmap's rows directly; an unflipped host would need the mirror.
                    let flipped = badgeHost.isFlipped
                    let yTop = Int((flipped ? quadrant.minY : hostSize.height - quadrant.maxY) * scale)
                    let yBottom = Int((flipped ? quadrant.maxY : hostSize.height - quadrant.minY) * scale)
                    // Raw bytes, not `colorAt(x:y:)`: the latter hands back a colour converted
                    // through the rep's colour space (the pill's 51,107,204 came out as
                    // 80,125,210 and missed the tolerance), while the bytes are what the PNG
                    // of this very bitmap encodes.
                    guard let bytes = rep.bitmapData else { return -1 }
                    // The bytes are in the rep's colour space, which is the window's screen's
                    // (2026-11-19: on a remote-desktop display profile sRGB 51,107,204 landed at
                    // 86,115,189 and missed by 35), so the sRGB tint is converted into it first.
                    guard let want = NSColor(srgbRed: tint.0 / 255, green: tint.1 / 255, blue: tint.2 / 255, alpha: 1)
                        .usingColorSpace(rep.colorSpace) else { return -1 }
                    let t = (want.redComponent * 255, want.greenComponent * 255, want.blueComponent * 255)
                    let bpr = rep.bytesPerRow, spp = rep.samplesPerPixel
                    for y in yTop..<min(yBottom, rep.pixelsHigh) { for x in x0..<min(x1, rep.pixelsWide) {
                        let p = bytes + y * bpr + x * spp
                        let r = Double(p[0]), g = Double(p[1]), b = Double(p[2])
                        if abs(r - t.0) < 30 && abs(g - t.1) < 30 && abs(b - t.2) < 30 { hits += 1 }
                    } }
                    return hits
                }
                let docCard = badgeCards.first { $0.probeEntryTitle == doc.lastPathComponent }
                let photoCard = badgeCards.first { $0.probeEntryTitle == photo.lastPathComponent }
                let iconCard = badgeCards.first { $0.probeEntryTitle == iconOnly.lastPathComponent }
                check(docCard != nil && photoCard != nil && iconCard != nil, "typebadge: doc, photo and icon-only cards identified by title")
                if let docCard, let photoCard, let iconCard {
                    let deadline = Date().addingTimeInterval(6)
                    var docHits = tintPixels(in: docCard)
                    while docHits < 60 && Date() < deadline {
                        spin(0.3)
                        retake()
                        docHits = tintPixels(in: docCard)
                    }
                    let photoHits = tintPixels(in: photoCard)
                    // The photo's pill is frosted black over the picture, so it has no fixed
                    // colour to match: count DARK pixels (r+g+b < 240) inside the fitted
                    // picture's bottom-left quadrant. The picture there is orange-to-red
                    // (sums > 350) and the card ground outside the fitted rect is excluded,
                    // so before the badge existed this count was 0.
                    // Returns (dark, picture): dark = r+g+b < 240 (the pill); picture = bright and
                    // saturated (the photo itself). The second count is the gate that proves the
                    // QuickLook thumbnail is actually on screen: in the icon-fallback state the
                    // quadrant is mostly card ground, which in the dark scheme reads (64,64,64)
                    // and would count as "dark" — ~2770 false hits (2026-09-06).
                    func pixelsInPicture(_ card: ShelfItemNSView) -> (dark: Int, picture: Int) {
                        let zone = ItemCardView.CardChrome.thumbnailFrame(in: card.bounds, metrics: card.metrics)
                        guard let size = NSImage(contentsOf: photo)?.size else { return (-1, -1) }
                        let fitted = CardHeroThumbnail.fittedSize(of: size, in: zone.size)
                        let pic = NSRect(x: zone.midX - fitted.width / 2, y: zone.midY - fitted.height / 2,
                                         width: fitted.width, height: fitted.height)
                        // Bottom-left quadrant of the picture. `card.bounds` is unflipped (AppKit),
                        // so "bottom" is minY there; the host is flipped, hence the conversion.
                        let quadrant = card.convert(NSRect(x: pic.minX + 2, y: pic.minY + 2,
                                                           width: pic.width / 2 - 2, height: pic.height / 2 - 2), to: badgeHost)
                        let x0 = Int(quadrant.minX * scale), x1 = Int(quadrant.maxX * scale)
                        let flipped = badgeHost.isFlipped
                        let yTop = Int((flipped ? quadrant.minY : hostSize.height - quadrant.maxY) * scale)
                        let yBottom = Int((flipped ? quadrant.maxY : hostSize.height - quadrant.minY) * scale)
                        guard let bytes = rep.bitmapData else { return (-1, -1) }
                        let bpr = rep.bytesPerRow, spp = rep.samplesPerPixel
                        var dark = 0, picture = 0
                        for y in max(yTop, 0)..<min(yBottom, rep.pixelsHigh) { for x in max(x0, 0)..<min(x1, rep.pixelsWide) {
                            let p = bytes + y * bpr + x * spp
                            let r = Int(p[0]), g = Int(p[1]), b = Int(p[2])
                            if r + g + b < 240 { dark += 1 }
                            if max(r, g, b) > 180 && max(r, g, b) - min(r, g, b) > 60 { picture += 1 }
                        } }
                        return (dark, picture)
                    }
                    // Wait for the photo's thumbnail the same way as for the md preview.
                    var photoPixels = pixelsInPicture(photoCard)
                    while photoPixels.picture < 3000 && Date() < deadline {
                        spin(0.3)
                        retake()
                        photoPixels = pixelsInPicture(photoCard)
                    }
                    let photoDark = photoPixels.dark
                    if let dump = ProcessInfo.processInfo.environment["SWOOP_PROBE_DUMP"] {
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dump))
                        for c in badgeCards { print("DUMP card \(c.probeEntryTitle) frame=\(c.convert(c.bounds, to: badgeHost)) flipped=\(badgeHost.isFlipped)") }
                    }
                    check(docHits >= 60, "typebadge: the md card paints its blue pill (\(docHits) tinted pixels in the zone's bottom-left quadrant)")
                    check(photoHits == 0, "typebadge: the photo card paints no FAMILY-coloured pill (\(photoHits) blue pixels)")
                    check(photoPixels.picture >= 3000, "typebadge: the photo's thumbnail is on screen (\(photoPixels.picture) picture pixels in the sampled quadrant, ≥ 3000)")
                    // Upper bound too: the icon-fallback state would count ~2770 of card ground as dark.
                    check((60...1600).contains(photoDark), "typebadge: the photo card paints its frosted pill (\(photoDark) dark pixels inside the picture's bottom-left quadrant, expected 60…1600)")
                    // The default (unknown family) fill is purple (115,89,179).
                    let iconHits = tintPixels(in: iconCard, tint: (115, 89, 179))
                    check(iconHits == 0, "typebadge: a system-icon fallback card paints no pill (\(iconHits) tinted pixels)")
                }
            }
            badgeWindow.orderOut(nil)
            badgeStore.removeAll()
        }

        // ---- Section: hover lift on the ✕ / lock discs (added 2026-09-05)
        do {
            let liftFile = FileManager.default.temporaryDirectory.appendingPathComponent("probe6-lift.txt")
            try? "x".write(to: liftFile, atomically: true, encoding: .utf8)
            let liftStore = ShelfStore()
            liftStore.removeAll()
            liftStore.add(urls: [liftFile])
            if let entry = liftStore.entries.first {
                let cell = ShelfItemNSView(entry: entry)
                cell.frame = NSRect(x: 0, y: 0, width: 144, height: 148)
                cell.layoutSubtreeIfNeeded()
                let (remove, lock) = cell.probeControls
                check(abs(remove.probeLiftScale - 1) < 0.001 && abs(lock.probeLiftScale - 1) < 0.001,
                      "lift: both discs rest at scale 1.0")
                check(abs(remove.probeShadowAlpha - FirstMouseButton.restingShadowAlpha) < 0.01
                      && abs(lock.probeShadowAlpha - FirstMouseButton.restingShadowAlpha) < 0.01,
                      "lift: both discs rest on the same shadow")
                remove.probeSetHovered(true)
                lock.probeSetHovered(true)
                check(abs(remove.probeLiftScale - FirstMouseButton.liftScale) < 0.001,
                      "lift: ✕ grows to 1.1× under the pointer (\(remove.probeLiftScale))")
                check(abs(lock.probeLiftScale - FirstMouseButton.liftScale) < 0.001,
                      "lift: the lock grows to 1.1× under the pointer (\(lock.probeLiftScale))")
                check(abs(remove.probeShadowAlpha - FirstMouseButton.liftedShadowAlpha) < 0.01
                      && abs(lock.probeShadowAlpha - FirstMouseButton.liftedShadowAlpha) < 0.01,
                      "lift: the shadow deepens with the lift, identically on both")
                remove.probeSetHovered(false)
                lock.probeSetHovered(false)
                check(abs(remove.probeLiftScale - 1) < 0.001 && abs(lock.probeLiftScale - 1) < 0.001,
                      "lift: both discs settle back to 1.0 when the pointer leaves")
                remove.probeSetHovered(true)
                remove.isHidden = true
                check(!remove.isLifted, "lift: hiding a lifted disc (card hover ends) drops the lift")

                // ---- ✕ needs a real hover (2026-09-06). AppKit reports tracking-area enters during a
                // drag-and-drop session and again for a card that appears under a resting pointer
                // (a landing card starts at the drop point). Dropping a file onto the shelf showed
                // ✕ on the card under the drop and on the arrival, without having moved the mouse.
                // The cell needs a window: hover is now answered by asking where the pointer
                // really is, not by trusting the last enter/exit (2026-09-07 — see below).
                let hoverWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 144, height: 148),
                                           styleMask: [.borderless], backing: .buffered, defer: false)
                hoverWindow.setFrameOrigin(NSPoint(x: screen.frame.maxX + 200, y: screen.frame.minY + 100))
                hoverWindow.contentView = cell
                hoverWindow.isOpaque = false
                hoverWindow.backgroundColor = .clear
                hoverWindow.orderFrontRegardless()
                cell.layoutSubtreeIfNeeded()
                let onCard = NSPoint(x: hoverWindow.frame.midX, y: hoverWindow.frame.midY)
                let offCard = NSPoint(x: hoverWindow.frame.maxX + 60, y: hoverWindow.frame.midY)
                func evt(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0,
                                           trackingNumber: 0, userData: nil)!
                }
                func enter() { cell.mouseEntered(with: evt(.mouseEntered)) }
                func exit() { cell.mouseExited(with: evt(.mouseExited)) }

                PointerButtons.probeOverride = false
                ShelfItemNSView.probePointerLocation = onCard
                ShelfItemNSView.thawHover()
                enter()
                check(cell.probeRemoveVisible, "hover: pointer on the card, button up — ✕ shows")
                ShelfItemNSView.probePointerLocation = offCard
                exit()
                check(!cell.probeRemoveVisible, "hover: the pointer leaving hides ✕")
                // A foreign drag passing over the card: the button is down for the whole session.
                ShelfItemNSView.probePointerLocation = onCard
                PointerButtons.probeOverride = true
                enter()
                check(!cell.probeRemoveVisible, "hover: an enter with the button down (a drag passing over) shows no ✕")
                PointerButtons.probeOverride = false
                // The drag enters the shelf (freeze), is dropped (button up), and a card appears under
                // the resting pointer: AppKit's synthesized enter must not light ✕ until the pointer moves.
                ShelfItemNSView.freezeHover()
                enter()
                check(!cell.probeRemoveVisible, "hover: after a drag entered the shelf, an enter with no move since shows no ✕")
                check(ShelfItemNSView.probeMoveMonitorCount == 2, "hover: the freeze watches for the next mouse move (global + local, like DragMonitor)")
                ShelfItemNSView.thawHover()
                check(cell.probeRemoveVisible, "hover: the first real move after the drop lights ✕ on the card the pointer rests on")
                check(ShelfItemNSView.probeMoveMonitorCount == 0, "hover: the move watch is removed once it fired")
                ShelfItemNSView.probePointerLocation = offCard
                exit()
                check(!cell.probeRemoveVisible, "hover: exit after the thaw hides ✕ again")
                // The pointer is not on the card when the freeze lifts: nothing to light.
                ShelfItemNSView.freezeHover(); enter(); ShelfItemNSView.thawHover()
                check(!cell.probeRemoveVisible, "hover: a card the pointer is not on stays dark when the freeze lifts")

                // ---- The flicker rule (2026-09-07), seen in daily use: the ✕ just blinked and blinked.
                // A card's frame moves constantly — it slides 56pt on landing, and every card
                // travels while the panel grows — and the tracking area used to be torn down and
                // rebuilt on every layout pass (measured: 153 times during one landing). AppKit
                // re-delivers exit/enter each time, under a pointer that never moved. Two rules
                // stop it: the area is built once and follows the visible rect itself, and hover
                // is answered by geometry, which cannot disagree with itself.
                ShelfItemNSView.probePointerLocation = onCard
                ShelfItemNSView.thawHover()
                enter()
                check(cell.probeRemoveVisible, "hover: pointer back on the card — ✕ shows again")
                let flipsBefore = ShelfItemNSView.probeHoverFlips
                for _ in 0..<20 { exit(); enter() }
                check(ShelfItemNSView.probeHoverFlips == flipsBefore,
                      "hover: 20 exit/enter pairs with the pointer unmoved flip nothing "
                      + "(\(ShelfItemNSView.probeHoverFlips - flipsBefore) flips)")
                check(cell.probeRemoveVisible, "hover: and ✕ is still showing after all of them")
                // One settling pass first: moving the view into this window dropped its areas,
                // and rebuilding after a move is exactly what should happen. The rule is that
                // repeated layout passes on a settled view build nothing. (The card carries a
                // second area that AppKit owns, for the tooltip — the old code nuked that one
                // every layout too, along with its own.)
                cell.updateTrackingAreas()
                let builtBefore = ShelfItemNSView.probeTrackingAreasBuilt
                let areasBefore = cell.trackingAreas.count
                for _ in 0..<50 { cell.updateTrackingAreas() }
                check(ShelfItemNSView.probeTrackingAreasBuilt == builtBefore,
                      "hover: 50 layout passes on a settled card build no new tracking area "
                      + "(\(ShelfItemNSView.probeTrackingAreasBuilt - builtBefore) built)")
                check(cell.trackingAreas.count == areasBefore,
                      "hover: and the card's tracking areas do not pile up (\(areasBefore) → \(cell.trackingAreas.count))")

                // The disc lift obeys the same rule: no lift for an enter with the button down.
                lock.probeSetHovered(false)
                PointerButtons.probeOverride = true
                lock.mouseEntered(with: evt(.mouseEntered))
                check(!lock.isLifted, "hover: a disc does not lift for an enter with the button down")
                hoverWindow.orderOut(nil)
                ShelfItemNSView.probePointerLocation = nil
                PointerButtons.probeOverride = nil
                // Both discs are circles at every tier: radius = half the (scaled) disc.
                check(abs((remove.layer?.cornerRadius ?? 0) - ItemCardView.CardChrome.controlSize / 2) < 0.01
                      && abs((lock.layer?.cornerRadius ?? 0) - ItemCardView.CardChrome.controlSize / 2) < 0.01,
                      "discs: ✕ and lock corner radius are both half the disc at tier 1.0 (\(remove.layer?.cornerRadius ?? -1))")
                // Baseline tier: the thumbnail width and the count disc are the pinned numbers.
                check(CardHeroThumbnail.width == 124 && CardBadge.diameter == 20 && CardBadge.inset == 2,
                      "scale: thumbnail width 124, count disc 20 / inset 2 on the baseline screen")
                let xmarkAtBase = remove.image?.size ?? .zero
                ShelfScale.probeOverride(1.617)
                let scaledCell = ShelfItemNSView(entry: entry)
                let (remove2, lock2) = scaledCell.probeControls
                let half = ItemCardView.CardChrome.controlSize / 2
                check(abs((remove2.layer?.cornerRadius ?? 0) - half) < 0.01 && abs((lock2.layer?.cornerRadius ?? 0) - half) < 0.01,
                      "discs: still circles at tier 1.617 — ✕ radius \(remove2.layer?.cornerRadius ?? -1) vs half-disc \(half)")

                // A card built AFTER the switch can only show that `init` uses the right number.
                // It cannot show the defect that matters: a value stored once at construction and
                // never refreshed when the display changes. `cell` was built back on tier 1.0 —
                // lay it out at the new tier and read what AppKit is actually holding. Same shape
                // of bug as the panel's glass corner, found the same day (2026-09-07).
                cell.setFrameSize(NSSize(width: ItemCardView.cardWidth,
                                         height: ItemCardView.CardMetrics.upright.cardHeight))
                cell.layoutSubtreeIfNeeded()
                check(abs((remove.layer?.cornerRadius ?? 0) - half) < 0.01
                      && abs((lock.layer?.cornerRadius ?? 0) - half) < 0.01,
                      "discs: a card built at tier 1.0 re-rounds after one layout at 1.617 — "
                      + "✕ radius \(remove.layer?.cornerRadius ?? -1) vs half-disc \(half) "
                      + "(stale would be \(ItemCardView.CardChrome.controlSize / 2 / 1.617) ish)")
                // The ✕ glyph was the odd one out: the lock's point size is rewritten by
                // `refreshLockButton()` on every refresh, ✕ had no equivalent and stayed put.
                check((remove.image?.size.height ?? 0) > xmarkAtBase.height + 1,
                      "discs: the ✕ glyph grows with the tier too "
                      + "(\(xmarkAtBase.height) at 1.0 → \(remove.image?.size.height ?? -1) at 1.617)")
                // The thumbnail zone and the count disc scale with the card (expected values
                // written down independently: 124 × 1.617 = 200.5, 20 × 1.617 = 32.3, 88 × 1.617 = 142.3).
                check(abs(CardHeroThumbnail.width - 200.5) <= 0.5,
                      "scale: thumbnail width follows the tier (\(CardHeroThumbnail.width) at 1.617)")
                check(abs(CardBadge.diameter - 32.3) <= 0.5,
                      "scale: count disc follows the tier (\(CardBadge.diameter) at 1.617)")
                check(abs(ItemCardView.CardMetrics.upright.thumbnailHeight - 142.3) <= 0.5,
                      "scale: thumbnail zone height follows the tier (\(ItemCardView.CardMetrics.upright.thumbnailHeight))")
                ShelfScale.probeOverride(1.0)
            } else {
                check(false, "lift: could not build a card for the disc assertions")
            }
            liftStore.removeAll()
        }

        // ---- Section: landing / leaving motion (added 2026-09-05)
        do {
            check(ShelfMotion.enabled == false, "motion: animations are off under the probe seam")
            check(abs(ShelfMotion.emptyHideDelay - 0.4) < 0.001,
                  "motion: the empty shelf tucks away 0.4 s after the last card goes (0.2 leave + 0.2 linger)")
            check(ShelfMotion.landStartScale == 0.7 && ShelfMotion.leaveScale == 0.9,
                  "motion: landing starts at 70%, leaving ends at 90%")
            // ---- Entry direction (2026-09-06): in through the shelf's OPEN side —
            // the side away from the screen edge it is docked to. Docked right the cards come
            // from the left; docked bottom, from above. Never diagonal, and never a captured
            // coordinate (the drop point used to be one, and went stale when the shelf grew).
            let upright = ShelfMotion.entryOffset(axis: .vertical)
            let bar = ShelfMotion.entryOffset(axis: .horizontal)
            check(upright.width == -56 && upright.height == 0,
                  "motion: docked right, a card enters from 56pt to the LEFT, level with its slot (\(upright))")
            check(bar.width == 0 && bar.height == -47,
                  "motion: docked bottom, a card enters from 47pt ABOVE, level with its slot (\(bar))")
            // Follows the screen like every other shelf number (since 2026-08-25). Expected
            // values written independently, not derived from the same call being tested.
            ShelfScale.probeOverride(1.617)
            check(ShelfMotion.entryDistance(axis: .vertical) == 91
                  && ShelfMotion.entryDistance(axis: .horizontal) == 76,
                  "motion: the entry slide scales with the screen — 91 / 76 at tier 1.617 "
                  + "(\(ShelfMotion.entryDistance(axis: .vertical)) / \(ShelfMotion.entryDistance(axis: .horizontal)))")
            ShelfScale.probeOverride(1.0)
            // The card starts at 70% of its size, so part of it hangs outside the panel and is
            // clipped by the window edge on the first frames — intended, it reads as coming in
            // THROUGH the opening. Two things must hold on BOTH edges: enough of the card is
            // still inside to be seen leaving the opening, and the two edges clip comparable
            // fractions (they used to share one constant, which clipped a third of the bar's
            // shorter card against a fifth of the upright's — 2026-09-06).
            func clippedFraction(axis: Axis) -> CGFloat {
                let cardExtent = axis == .vertical
                    ? ItemCardView.cardWidth
                    : ItemCardView.CardMetrics.forAxis(.horizontal).cardHeight
                let panelExtent = axis == .vertical ? PanelController.width : PanelController.barHeight
                let visible = cardExtent * ShelfMotion.landStartScale
                // Card centre sits at the panel's midpoint on the entry axis.
                let outside = ShelfMotion.entryDistance(axis: axis) + visible / 2 - panelExtent / 2
                return outside / visible
            }
            let clipV = clippedFraction(axis: .vertical), clipH = clippedFraction(axis: .horizontal)
            check((0.10...0.30).contains(clipV) && (0.10...0.30).contains(clipH),
                  "motion: both edges clip a tenth-to-a-third of the starting card "
                  + "(\(String(format: "%.3f", clipV)) upright / \(String(format: "%.3f", clipH)) bar)")
            check(abs(clipV - clipH) < 0.05,
                  "motion: the two edges clip comparable fractions "
                  + "(\(String(format: "%.3f", abs(clipV - clipH))) apart)")

            let ui = ShelfUIState()
            let a = UUID(), b = UUID(), c = UUID(), d = UUID(), aboard = UUID()
            check(ui.claimLanding(for: a) == .settled, "landing: a card seen with no drop on record does not animate")
            // `aboard` is passed as `existing:` WITHOUT having claimed first — otherwise the rule
            // being tested (a drop settles the cards already on the shelf, so only the arrivals
            // move) is satisfied by the earlier claim and deleting it changes nothing. That is
            // exactly what happened here until it was noticed on 2026-09-06.
            ui.noteLanding(viaShelf: true, existing: [a, aboard])
            check(ui.landingIsFresh, "landing: a drop just noted is fresh")
            check(ui.claimLanding(for: a) == .settled, "landing: a card that was already there does not animate")
            check(ui.claimLanding(for: aboard) == .settled,
                  "landing: a drop settles every card already aboard — only the arrivals move")
            check(ui.claimLanding(for: b) == .throughOpening,
                  "landing: a card arriving on a shelf drop enters through the opening")
            check(ui.claimLanding(for: b) == .settled, "landing: a card animates once — a rebuilt cell stays put")
            ui.noteLanding(viaShelf: false, existing: [])
            check(ui.claimLanding(for: c) == .inPlace,
                  "landing: a drop that never crossed the shelf (menu bar, Finder service) springs in place")
            ui.pruneSettled(keeping: [])
            check(ui.claimLanding(for: c) == .inPlace, "landing: pruning a departed card forgets it (it may land again)")
            // Staleness is the one thing the window still guards: a promised drop that arrives
            // minutes later must not animate as if the pointer were still there.
            ui.noteLanding(viaShelf: true, existing: [])
            ui.probeAgeLanding(by: ShelfMotion.landingWindow + 1)
            check(!ui.landingIsFresh, "landing: a drop older than the 3s window is stale")
            check(ui.claimLanding(for: d) == .settled, "landing: a card appearing after the window does not animate")

            // End to end, on the real view (2026-09-06). Everything above reads a constant or
            // a bookkeeping call, and mutation testing found four ways to break the feature outright
            // that left all of them green: forcing the offset to zero, hard-coding the axis,
            // taking `.offset()` off the card, and dropping the modifier. The only thing that
            // catches those is mounting the real shelf, letting the spring run, and looking at
            // where the card actually is — SwiftUI moves the backing NSView's frame, so its
            // position is readable (measured: 28.2 of an eventual 84.0 at t=0.02s).
            do {
                ShelfMotion.probeForceMotion = true
                defer {
                    ShelfMotion.probeForceMotion = false
                    spin(0.6)   // let anything in flight land before a later section measures geometry
                }

                /// Mounts a real shelf on the given edge, drops one file on it, and returns where
                /// the card sat as the spring started against where it settled, along the entry axis.
                func landingTravel(axis: Axis) -> (travel: CGFloat, claimed: Bool)? {
                    let file = FileManager.default.temporaryDirectory
                        .appendingPathComponent("probe6-landing-\(axis == .vertical ? "v" : "h").txt")
                    try? "x".write(to: file, atomically: true, encoding: .utf8)
                    let landStore = ShelfStore()
                    landStore.removeAll()
                    let landUI = ShelfUIState()
                    let size = axis == .vertical
                        ? NSSize(width: PanelController.width, height: 300)
                        : NSSize(width: 480, height: PanelController.barHeight)
                    let landHost = NSHostingView(rootView: ShelfContentView(
                        store: landStore, ui: landUI, showsRim: false, axis: axis))
                    landHost.sizingOptions = []
                    landHost.frame = NSRect(origin: .zero, size: size)
                    let landWindow = NSWindow(contentRect: landHost.frame, styleMask: [.borderless],
                                              backing: .buffered, defer: false)
                    landWindow.contentView = landHost
                    landWindow.isOpaque = false
                    landWindow.backgroundColor = .clear
                    landWindow.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
                    landWindow.orderFrontRegardless()
                    landHost.layoutSubtreeIfNeeded()
                    // The host is flipped, so "earlier along the entry axis" is a SMALLER value on
                    // both edges: left of its slot upright, above it on the bar.
                    func centreOnEntryAxis() -> CGFloat? {
                        var found: ShelfItemNSView?
                        func walk(_ v: NSView) {
                            if found == nil, let c = v as? ShelfItemNSView { found = c }
                            for sub in v.subviews where found == nil { walk(sub) }
                        }
                        walk(landHost)
                        guard let card = found else { return nil }
                        let f = card.convert(card.bounds, to: landHost)
                        return axis == .vertical ? f.midX : f.midY
                    }
                    landUI.noteLanding(viaShelf: true, existing: [])
                    landStore.add(urls: [file])
                    spin(0.02)
                    let start = centreOnEntryAxis()
                    spin(0.6)
                    let rest = centreOnEntryAxis()
                    let claimed = landStore.entries.first.map { landUI.claimLanding(for: $0.id) == .settled }
                    landWindow.orderOut(nil)
                    landStore.removeAll()
                    guard let start, let rest, let claimed else { return nil }
                    return (rest - start, claimed)
                }

                for axis in [Axis.vertical, Axis.horizontal] {
                    let name = axis == .vertical ? "upright" : "bar"
                    let want = ShelfMotion.entryDistance(axis: axis)
                    guard let run = landingTravel(axis: axis) else {
                        check(false, "landing/\(name): the end-to-end card never reached the view tree")
                        continue
                    }
                    check(run.travel > want * 0.6,
                          "landing/\(name): the card really starts back along the entry axis and travels in "
                          + "(\(String(format: "%.1f", run.travel))pt)")
                    check(abs(run.travel - want) < want * 0.4,
                          "landing/\(name): and it travels about the \(Int(want))pt entry distance, not some other amount")
                    check(run.claimed, "landing/\(name): the real card view consumed its claim on appear")
                }
            }

            // The two places that decide `viaShelf`. Both are a single literal at their call
            // site, and until 2026-09-06 nothing noticed if either was written the other way.
            do {
                let wiringStore = ShelfStore()
                wiringStore.removeAll()
                let wiringPC = PanelController(store: wiringStore)
                (wiringPC.probePanel as? ShelfPanel)?.onDropLanding?()
                check(wiringPC.probeUIState.landing?.viaShelf == true,
                      "landing: a drop through the shelf itself records viaShelf = true")
                // Now the other path: growth with no shelf drop on record. Age the one just
                // recorded out of the window first, or the fallback correctly declines to fire.
                wiringPC.probeUIState.probeAgeLanding(by: ShelfMotion.landingWindow + 1)
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("probe6-viashelf.txt")
                try? "x".write(to: file, atomically: true, encoding: .utf8)
                wiringStore.add(urls: [file])
                check(wiringPC.probeUIState.landing?.viaShelf == false,
                      "landing: growth with no shelf drop (menu bar, Finder service) records viaShelf = false")
                wiringPC.hide(reason: "probe-viashelf")
                wiringStore.removeAll()
            }
        }


        // ---- Section: a plain drag on an unselected card takes the whole shelf (2026-09-30)
        // Replaces the footer grab handle (2026-09-05 … 09-29). Pinned in two layers: the pure
        // rule, and the payload a real mounted card hands its drag session, per selection state.
        do {
            let a = UUID(), b = UUID(), c = UUID()
            check(ShelfContentView.dragOutScope(grabbed: a, selection: [], shelfCount: 3) == .wholeShelf,
                  "scope/rule: nothing selected, three aboard — an unselected card takes the whole shelf")
            check(ShelfContentView.dragOutScope(grabbed: a, selection: [], shelfCount: 1) == .single,
                  "scope/rule: a one-card shelf is just that card")
            check(ShelfContentView.dragOutScope(grabbed: a, selection: [a], shelfCount: 3) == .single,
                  "scope/rule: click then drag — the selected card goes alone")
            check(ShelfContentView.dragOutScope(grabbed: a, selection: [a, b], shelfCount: 3) == .selection,
                  "scope/rule: a card in a 2+ selection takes the selection")
            check(ShelfContentView.dragOutScope(grabbed: c, selection: [a, b], shelfCount: 3) == .wholeShelf,
                  "scope/rule: an unselected card beside a selection still takes the whole shelf")

            // The payload is the whole shelf, in shelf order, nothing skipped.
            let tmp = FileManager.default.temporaryDirectory
            let scopeFiles = (0..<3).map { i -> URL in
                let f = tmp.appendingPathComponent("probe6-scope-\(i).txt")
                try? "x".write(to: f, atomically: true, encoding: .utf8)
                return f
            }
            let scopeStore = ShelfStore()
            scopeStore.removeAll()
            for f in scopeFiles { scopeStore.add(urls: [f]) }
            let payload = ShelfContentView.wholeShelfPayload(store: scopeStore)
            check(payload.map(\.id) == scopeStore.entries.map(\.id), "scope/payload: every card, in shelf order")
            check(payload.flatMap(\.urls).map(\.lastPathComponent) == scopeFiles.map(\.lastPathComponent),
                  "scope/payload: carries every file")

            // The real list, mounted offscreen: what each card would actually carry.
            let scopeUI = ShelfUIState()
            let host = NSHostingView(rootView: ShelfContentView(store: scopeStore, ui: scopeUI, showsRim: false, axis: .vertical))
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: 168, height: 558)
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = host
            win.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
            win.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            spin(0.3)
            let ids = scopeStore.entries.map(\.id)
            let cells = ids.compactMap { CardViewRegistry.view(for: $0) }
            if cells.count == 3 {
                func carried(_ i: Int) -> Int { cells[i].probeBatchCount(optionHeld: false) }
                check(carried(1) == 3, "scope/list: nothing selected, a plain drag on the middle card carries all 3 (got \(carried(1)))")
                check(logText().contains("dragout: unselected card — whole shelf (3 entries)"),
                      "scope/list: and the log says why, apart from ⌘A and ⌥")
                scopeUI.selectedEntryIDs = [ids[1]]
                spin(0.1)
                check(carried(1) == 0, "scope/list: clicked first, the same card goes alone (got \(carried(1)))")
                check(carried(0) == 3, "scope/list: while another card is selected, an unselected one still carries all 3 (got \(carried(0)))")
                scopeUI.selectedEntryIDs = [ids[0], ids[2]]
                spin(0.1)
                check(carried(2) == 2, "scope/list: a card in a 2-card selection carries the two (got \(carried(2)))")
                scopeStore.remove(entryID: ids[2])
                scopeStore.remove(entryID: ids[1])
                scopeUI.selectedEntryIDs = []
                spin(0.2)
                check(carried(0) == 0, "scope/list: a one-card shelf goes down the single-card path (got \(carried(0)))")
            } else {
                check(false, "scope/list: (setup) three live cards after mounting (got \(cells.count))")
            }
            win.orderOut(nil)
            scopeStore.removeAll()
            for f in scopeFiles { try? FileManager.default.removeItem(at: f) }
        }

        // ---- Section: arrivals scroll into view, duplicates answer (2026-09-25)
        // Ten days of logs: on a full shelf 42 of 70 drops landed out of sight, 35 drops of a
        // file already aboard were skipped with no sign at all. Pinned in layers — the pure rules, the controller's wiring,
        // and the real list mounted offscreen — so that removing the feature at any layer goes red.
        do {
            let tmp = FileManager.default.temporaryDirectory
            func makeFiles(_ tag: String, _ n: Int) -> [URL] {
                (0..<n).map { i in
                    let f = tmp.appendingPathComponent("probe6-\(tag)-\(i).txt")
                    try? "x".write(to: f, atomically: true, encoding: .utf8)
                    return f
                }
            }

            // Layer 1 — pure rules.
            check(PanelController.listLead == 10 && PanelController.cardGap == 10 && PanelController.listTail == 4,
                  "reveal/spans: the list's lead, gap and tail are 10 / 10 / 4 on the baseline screen")
            let spanStore = ShelfStore()
            spanStore.removeAll()
            for f in makeFiles("span", 3) { spanStore.add(urls: [f]) }
            let ids = spanStore.entries.map(\.id)
            let spans = ids.compactMap { PanelController.cardSpan(of: $0, in: spanStore, edge: .right) }
            check(spans == [10...158, 168...316, 326...474],
                  "reveal/spans: three 148 cards sit at 10…158, 168…316, 326…474 (got \(spans))")
            check(spans.last!.upperBound + PanelController.listTail + 32
                    == PanelController.contentLength(for: spanStore, edge: .right, cap: 10_000),
                  "reveal/spans: the last span plus tail plus footer is exactly the shelf's length")
            let barSpans = ids.compactMap { PanelController.cardSpan(of: $0, in: spanStore, edge: .bottom) }
            let w = ItemCardView.cardWidth
            check(barSpans.map(\.lowerBound) == [10, 10 + w + 10, 10 + 2 * (w + 10)],
                  "reveal/spans: the bar lays cards out by width (got \(barSpans))")
            check(PanelController.cardSpan(of: UUID(), in: spanStore, edge: .right) == nil,
                  "reveal/spans: a card that is not aboard has no span")
            spanStore.removeAll()

            let atTop = CGRect(x: 0, y: 0, width: 168, height: 1426)
            let atEnd = CGRect(x: 0, y: -900, width: 168, height: 1426)
            check(!ShelfContentView.needsReveal(span: 10...158, contentFrame: atTop, window: 526, axis: .vertical),
                  "reveal/rule: the first card, list at the top, is in clear view")
            check(ShelfContentView.needsReveal(span: 1000...1148, contentFrame: atTop, window: 526, axis: .vertical),
                  "reveal/rule: a card below the fold needs revealing")
            check(!ShelfContentView.needsReveal(span: 326...474, contentFrame: atTop, window: 526, axis: .vertical),
                  "reveal/rule: a card ending before the 40pt bottom fade is clear")
            check(ShelfContentView.needsReveal(span: 400...500, contentFrame: atTop, window: 526, axis: .vertical),
                  "reveal/rule: a card reaching into the bottom fade is not clear")
            check(ShelfContentView.needsReveal(span: 910...1058, contentFrame: atEnd, window: 526, axis: .vertical),
                  "reveal/rule: scrolled to the end, a card under the top fade is not clear")
            check(!ShelfContentView.needsReveal(span: 1000...1148, contentFrame: atEnd, window: 526, axis: .vertical),
                  "reveal/rule: scrolled to the end, a card past the top fade is clear")
            check(ShelfContentView.needsReveal(span: 10...158, contentFrame: atTop, window: 0, axis: .vertical),
                  "reveal/rule: an unknown window counts as hidden")
            check(ShelfStore.ageText(12) == "12s" && ShelfStore.ageText(270) == "4.5m"
                    && ShelfStore.ageText(11_520) == "3.2h" && ShelfStore.ageText(181_440) == "2.1d",
                  "log/age: ages read 12s / 4.5m / 3.2h / 2.1d")

            // Layer 2 — the controller's wiring.
            let wireStore = ShelfStore()
            wireStore.removeAll()
            let wirePC = PanelController(store: wireStore)
            wirePC.show(on: screen, reason: "probe-reveal")
            let wireUI = wirePC.probeUIState
            let wireFiles = makeFiles("wire", 4)
            // One file two hours old, for the age line.
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)],
                                                   ofItemAtPath: wireFiles[3].path)
            let before = wireUI.revealRequest?.token ?? 0
            wireStore.add(urls: [wireFiles[0]])
            check(wireUI.revealRequest?.target == .end && (wireUI.revealRequest?.token ?? 0) > before,
                  "reveal/wiring: an arrival asks the list to show its end")
            wireStore.add(urls: [wireFiles[1]])
            wireStore.add(urls: [wireFiles[3]])
            check(logText().contains("shelf: file age [2.0h]"),
                  "log/age: each arrival logs how old its file is (a two-hour-old file reads 2.0h)")
            // A drop of something already aboard, through the real drop path.
            let pb = NSPasteboard(name: NSPasteboard.Name("probe6-dup-\(UUID().uuidString)"))
            pb.clearContents()
            pb.writeObjects([wireFiles[1] as NSURL])
            let tokenBeforeDup = wireUI.revealRequest?.token ?? 0
            let countBeforeDup = wireStore.entries.count
            ShelfPasteboard.ingest(pb, into: wireStore, source: "probe")
            let secondID = wireStore.entries[1].id
            check(wireStore.entries.count == countBeforeDup,
                  "dup/wiring: the duplicate still adds nothing")
            check(wireUI.revealRequest?.target == .entry(secondID) && (wireUI.revealRequest?.token ?? 0) > tokenBeforeDup,
                  "dup/wiring: a dropped duplicate points the list at the card that holds it")
            check(logText().contains("already on shelf — matched #2 of 3"),
                  "dup/log: the skip line says which card it hit")
            // Recall and other callers of add() stay quiet about duplicates.
            let tokenBeforeQuiet = wireUI.revealRequest?.token ?? 0
            wireStore.add(urls: [wireFiles[1]])
            check((wireUI.revealRequest?.token ?? 0) == tokenBeforeQuiet,
                  "dup/wiring: a duplicate re-added outside a drop (Recall) raises nothing")
            // Expanding a stack makes new ids, but nothing arrived.
            let stackFiles = makeFiles("stackreveal", 2)
            wireStore.add(urls: stackFiles)
            let stackID = wireStore.entries.last!.id
            let tokenBeforeExpand = wireUI.revealRequest?.token ?? 0
            wireUI.onStackBadgeTapped?(stackID)
            check(wireStore.entries.count == 5,
                  "reveal/wiring: (setup) the stack really expanded into two cards")
            check((wireUI.revealRequest?.token ?? 0) == tokenBeforeExpand,
                  "reveal/wiring: expanding a stack is not an arrival and scrolls nothing")
            wirePC.hide(reason: "probe-reveal")
            wireStore.removeAll()
            // Cards already aboard when the controller starts are not arrivals.
            let seedStore = ShelfStore()
            seedStore.removeAll()
            for f in makeFiles("seed", 2) { seedStore.add(urls: [f]) }
            let seedPC = PanelController(store: seedStore)
            seedStore.remove(entryID: seedStore.entries[0].id)
            check(seedPC.probeUIState.revealRequest == nil,
                  "reveal/wiring: cards restored at launch do not count as arrivals")
            seedStore.removeAll()

            // Layer 3 — the real list, mounted offscreen.
            func mount(_ store: ShelfStore, _ ui: ShelfUIState, axis: Axis, size: NSSize) -> (NSWindow, NSHostingView<ShelfContentView>) {
                let host = NSHostingView(rootView: ShelfContentView(store: store, ui: ui, showsRim: false, axis: axis))
                host.sizingOptions = []
                host.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.isOpaque = false
                window.backgroundColor = .clear
                window.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
                window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                spin(0.3)
                return (window, host)
            }
            let listFiles = makeFiles("list", 9)
            for (axis, size, window) in [(Axis.vertical, NSSize(width: 168, height: 558), CGFloat(526)),
                                         (Axis.horizontal, NSSize(width: 860, height: 140), CGFloat(788))] {
                let tag = axis == .vertical ? "upright" : "bar"
                let listStore = ShelfStore()
                listStore.removeAll()
                for f in listFiles { listStore.add(urls: [f]) }
                let listUI = ShelfUIState()
                listUI.scrollEdges.restingViewport = window
                let (win, _) = mount(listStore, listUI, axis: axis, size: size)
                func lead() -> CGFloat { axis == .vertical ? -listUI.scrollEdges.contentFrame.minY : -listUI.scrollEdges.contentFrame.minX }
                func length() -> CGFloat { axis == .vertical ? listUI.scrollEdges.contentFrame.height : listUI.scrollEdges.contentFrame.width }
                // A shelf that is about to grow to fit (resting length longer than the content)
                // must not scroll: the end is on its way into view by itself.
                listUI.scrollEdges.restingViewport = 5000
                listUI.requestReveal(.end)
                spin(0.3)
                check(lead() == 0, "reveal/list [\(tag)]: a shelf that will fit once it grows does not scroll (at \(lead()))")
                listUI.scrollEdges.restingViewport = window
                listUI.requestReveal(.end)
                spin(0.3)
                let hiddenPastEnd = length() - lead() - window
                check(abs(hiddenPastEnd) < 0.5 && lead() > 500,
                      "reveal/list [\(tag)]: on a full shelf the end comes into view, tail padding included "
                      + "(scrolled \(lead()), \(hiddenPastEnd) still hidden past the end)")
                // A duplicate of the first card while scrolled to the end: brought back into
                // clear view, then answered.
                let firstID = listStore.entries[0].id
                let edge: SwoopSettings.DockEdge = axis == .vertical ? .right : .bottom
                let firstSpan = PanelController.cardSpan(of: firstID, in: listStore, edge: edge)!
                check(lead() > firstSpan.upperBound,
                      "dup/list [\(tag)]: (setup) the list starts scrolled past the first card (at \(lead()))")
                listUI.requestReveal(.entry(firstID))
                spin(0.4)
                // Judged with plain arithmetic, not with `needsReveal` itself: the card must start at
                // or after the viewport's start and end before the 40pt trailing fade.
                let top = lead()
                check(firstSpan.lowerBound >= top && firstSpan.upperBound <= top + window - ShelfContentView.endFadeSpan,
                      "dup/list [\(tag)]: the matched card is scrolled into clear view (at \(top))")
                check(listUI.nudge?.id == firstID, "dup/list [\(tag)]: and it is the one asked to answer")
                // Already in clear view: no scroll, still an answer.
                let secondID = listStore.entries[1].id
                let resting = lead()
                let nudgesBefore = listUI.nudge?.token ?? 0
                listUI.requestReveal(.entry(secondID))
                spin(0.3)
                check(lead() == resting, "dup/list [\(tag)]: a card already in clear view is not scrolled to (\(resting) → \(lead()))")
                check(listUI.nudge?.id == secondID && (listUI.nudge?.token ?? 0) > nudgesBefore,
                      "dup/list [\(tag)]: but it still answers")
                win.orderOut(nil)
                listStore.removeAll()
            }

            // The answer itself is a real spring on the real card: with motion forced on, the
            // card's view grows mid-nudge and comes back.
            do {
                ShelfMotion.probeForceMotion = true
                defer { ShelfMotion.probeForceMotion = false; spin(0.6) }
                let nudgeStore = ShelfStore()
                nudgeStore.removeAll()
                for f in listFiles.prefix(2) { nudgeStore.add(urls: [f]) }
                let nudgeUI = ShelfUIState()
                nudgeUI.scrollEdges.restingViewport = 526
                let (win, host) = mount(nudgeStore, nudgeUI, axis: .vertical, size: NSSize(width: 168, height: 558))
                spin(0.6)   // let both cards' landing settle
                func cardWidths() -> [CGFloat] {
                    var found: [ShelfItemNSView] = []
                    func walk(_ v: NSView) {
                        if let c = v as? ShelfItemNSView { found.append(c) }
                        for sub in v.subviews { walk(sub) }
                    }
                    walk(host)
                    return found.sorted { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }
                        .map { $0.convert($0.bounds, to: host).width * ($0.layer?.presentation()?.transform.m11 ?? 1) }
                }
                let restWidths = cardWidths()
                nudgeUI.requestNudge(nudgeStore.entries[1].id, delay: 0)
                spin(0.1)
                let peak = cardWidths()
                spin(0.6)
                let after = cardWidths()
                check(restWidths.count == 2 && peak.count == 2 && peak[1] > restWidths[1] * 1.02 && abs(peak[0] - restWidths[0]) < 0.5,
                      "dup/nudge: the matched card really grows mid-answer, the other does not (\(restWidths) → \(peak))")
                check(after.count == 2 && abs(after[1] - restWidths[1]) < 0.5,
                      "dup/nudge: and settles back to its size (\(after))")
                win.orderOut(nil)
                nudgeStore.removeAll()
            }
        }

        // ---- Section: internal fixes of 2026-09-25 (lock/✕ disc hover, launch at login, one copy, memory)
        do {
            // The disc on a card (lock, ✕): hover area built once, hover answered by the pointer.
            let discWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
            discWindow.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
            let disc = FirstMouseButton(frame: NSRect(x: 10, y: 10, width: 20, height: 20))
            discWindow.contentView?.addSubview(disc)
            disc.updateTrackingAreas()
            let discAreas = disc.trackingAreas.count
            for _ in 0..<50 { disc.updateTrackingAreas() }
            check(disc.trackingAreasCreated == 1 && disc.trackingAreas.count == discAreas,
                  "disc/hover: fifty layout passes, one hover area built once (created \(disc.trackingAreasCreated))")
            if let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: 0, context: nil,
                                                  eventNumber: 0, trackingNumber: 0, userData: nil) {
                let inside = discWindow.convertPoint(toScreen: disc.convert(NSPoint(x: 10, y: 10), to: nil))
                let outside = discWindow.convertPoint(toScreen: NSPoint(x: 55, y: 55))
                PointerButtons.probeOverride = false
                PointerButtons.probeLocation = inside
                disc.mouseEntered(with: enter)
                check(disc.isLifted, "disc/hover: the pointer really over the disc lifts it")
                PointerButtons.probeLocation = outside
                disc.mouseEntered(with: enter)
                check(!disc.isLifted, "disc/hover: an enter with the pointer actually elsewhere is not believed")
                PointerButtons.probeLocation = inside
                PointerButtons.probeOverride = true
                disc.mouseEntered(with: enter)
                check(!disc.isLifted, "disc/hover: a pointer dragging something does not lift it")
                PointerButtons.probeOverride = nil
                PointerButtons.probeLocation = nil
            } else {
                check(false, "disc/hover: could not synthesise an enter event")
            }

            // Launch at login: `.notFound` is "never registered" for an installed app.
            check(LoginItem.state(for: .notFound, bundlePath: "/Applications/Swoop.app") == .off,
                  "login: installed in /Applications and never registered — the switch is usable (off)")
            check(LoginItem.isInstalledLocation("/Users/someone/Applications/Swoop.app", home: "/Users/someone"),
                  "login: ~/Applications is an installed location")
            check(!LoginItem.isInstalledLocation("/Users/someone/dev/Swoop/.build/Build/Products/Release/Swoop.app", home: "/Users/someone"),
                  "login: a build folder is not")
            check(!LoginItem.isInstalledLocation("/private/var/folders/xx/AppTranslocation/ABC/d/Swoop.app", home: "/Users/someone"),
                  "login: a translocated copy is not")
            check(LoginItem.state(for: .notFound, bundlePath: "/Users/someone/dev/Swoop.app") == .unavailable,
                  "login: running from a build folder is still unavailable")
            check(LoginItem.state(for: .enabled, bundlePath: "/x") == .on
                    && LoginItem.state(for: .notRegistered, bundlePath: "/x") == .off
                    && LoginItem.state(for: .requiresApproval, bundlePath: "/x") == .awaitingApproval,
                  "login: the other three answers map as before")

            // One copy at a time: the earlier launch stays, a tie goes to the lower pid, and two
            // copies started together cannot both leave.
            let t0 = Date(timeIntervalSince1970: 1000), t1 = Date(timeIntervalSince1970: 1001)
            typealias I = SingleInstance.Instance
            check(SingleInstance.shouldYield(me: I(pid: 20, launched: t1), others: [I(pid: 30, launched: t0)]),
                  "single: the later copy steps aside for the earlier one")
            check(!SingleInstance.shouldYield(me: I(pid: 30, launched: t0), others: [I(pid: 20, launched: t1)]),
                  "single: the earlier copy stays")
            let a = I(pid: 20, launched: t0), b = I(pid: 30, launched: t0)
            check(SingleInstance.shouldYield(me: b, others: [a]) != SingleInstance.shouldYield(me: a, others: [b]),
                  "single: two copies launched in the same instant — exactly one of them leaves")
            check(!SingleInstance.shouldYield(me: a, others: []) && !SingleInstance.shouldYield(me: a, others: [a]),
                  "single: alone (or seeing itself) it stays")

            // Memory in the hide line.
            check((MemoryFootprint.bytes ?? 0) > 1_000_000, "memory: the footprint reads (\(MemoryFootprint.megabytesText))")
            check(logText().range(of: #"panel: hidden reason=[\w-]+ footprint=[0-9.]+MB"#, options: .regularExpression) != nil,
                  "memory: every hide logs the footprint after the reason (usage scripts read the reason first)")
        }

        // ---- Section: the catch band beside the shelf (2026-09-25)
        // A transparent strip against the shelf's open side that catches near misses, only while a
        // file drag is running. Pinned: where it goes, that the strip and the shelf are ONE target,
        // that a drop on the strip lands on the shelf, and that it is inert when not in use.
        do {
            check(DropCatcherPanel.bandFrame(beside: NSRect(x: 979, y: 277, width: 168, height: 166), edge: .right, thickness: 28)
                    == NSRect(x: 951, y: 277, width: 28, height: 166),
                  "band/frame: docked right, 28pt against the shelf's left side, as tall as the shelf")
            check(DropCatcherPanel.bandFrame(beside: NSRect(x: 333, y: 0, width: 480, height: 140), edge: .bottom, thickness: 28)
                    == NSRect(x: 333, y: 140, width: 480, height: 28),
                  "band/frame: docked bottom, 28pt on top of the bar, as wide as the bar")
            let frac = DropCatcherPanel.bandFrame(beside: NSRect(x: 100.4, y: 50.6, width: 168, height: 166.2), edge: .right, thickness: 45.28)
            check(frac.minX == frac.minX.rounded() && frac.minY == frac.minY.rounded()
                    && frac.width == frac.width.rounded() && frac.height == frac.height.rounded(),
                  "band/frame: whole points (got \(frac))")
            check(DropCatcherPanel.thickness == 28, "band/frame: 28pt on the baseline screen")
            ShelfScale.probeOverride(1.617)
            check(DropCatcherPanel.bandFrame(beside: .zero, edge: .right, thickness: DropCatcherPanel.thickness).width == 45,
                  "band/frame: 45pt on a 1.617 display — the width that catches 10 of the 11 near misses")
            ShelfScale.probeOverride(1.0)

            var m = DropTargetMembership()
            check(m.enter(), "band/one-target: the first surface entered lights the target")
            check(!m.enter(), "band/one-target: the second surface does not light it again (one trackpad tap)")
            m.exit()
            check(!m.settle(), "band/one-target: leaving one surface while still over the other stays lit")
            m.exit()
            check(m.settle(), "band/one-target: leaving the last surface goes dark once things settle")
            var cross = DropTargetMembership()
            cross.enter(); cross.exit(); let relit = cross.enter()
            check(!relit && !cross.settle(),
                  "band/one-target: band → shelf arrives as exit-then-enter, and neither blinks nor taps again")

            let bandStore = ShelfStore()
            bandStore.removeAll()
            let bandPC = PanelController(store: bandStore)
            let catcher = bandPC.probeCatcher
            check(catcher.level == bandPC.probePanel.level
                    && catcher.collectionBehavior.contains(.canJoinAllApplications)
                    && !catcher.canBecomeKey && !catcher.hasShadow,
                  "band/config: same level and Space behaviour as the shelf, never key, no shadow")
            check(!catcher.isDeployed && catcher.frame == DropCatcherPanel.parkedFrame && catcher.alphaValue == 0
                    && !catcher.ignoresMouseEvents,
                  "band/lifecycle: at launch it is parked far off screen and invisible; mouse events stay explicitly on")
            bandPC.dragBegan(on: screen)
            let shelfFrame = bandPC.probeTargetFrame(on: screen)
            check(catcher.isDeployed
                    && catcher.frame == DropCatcherPanel.bandFrame(beside: shelfFrame, edge: .right, thickness: 28)
                    && !catcher.ignoresMouseEvents && catcher.alphaValue == 1
                    && catcher.contentView is CatcherView,
                  "band/lifecycle: a file drag that summons the shelf puts it against the shelf's open side (got \(catcher.frame))")
            // A card landing mid-drag grows the shelf; the band keeps its length.
            let bandFile = FileManager.default.temporaryDirectory.appendingPathComponent("probe6-band.txt")
            try? "x".write(to: bandFile, atomically: true, encoding: .utf8)
            bandStore.add(urls: [bandFile])
            let grown = bandPC.probeTargetFrame(on: screen)
            check(grown.height > shelfFrame.height && catcher.frame.height == grown.height && catcher.frame.minY == grown.minY,
                  "band/lifecycle: it follows the shelf as it grows mid-drag (\(catcher.frame.height) of \(grown.height))")
            // One target, end to end: into the band, across onto the shelf, out.
            let shelfPanel = bandPC.probePanel as! ShelfPanel
            let forward = shelfPanel.onDropTargetChanged
            var targeted: [Bool] = []
            shelfPanel.onDropTargetChanged = { targeted.append($0); forward?($0) }
            let dragPB = NSPasteboard(name: NSPasteboard.Name("probe6-band-\(UUID().uuidString)"))
            dragPB.clearContents()
            let dropFile = FileManager.default.temporaryDirectory.appendingPathComponent("probe6-band-drop.txt")
            try? "x".write(to: dropFile, atomically: true, encoding: .utf8)
            dragPB.writeObjects([dropFile as NSURL])
            let info = BandDragInfo(pasteboard: dragPB)
            _ = catcher.draggingEntered(info)
            catcher.draggingExited(info)
            _ = shelfPanel.draggingEntered(info)
            spin(0.1)
            check(targeted == [true] && bandPC.probeUIState.isDropTargeted,
                  "band/one-target: into the band then onto the shelf — lit once, never dark in between (\(targeted))")
            shelfPanel.draggingExited(info)
            spin(0.1)
            check(targeted == [true, false], "band/one-target: and dark once it leaves both (\(targeted))")
            // A drop on the band lands on the shelf.
            let countBefore = bandStore.entries.count
            _ = catcher.draggingEntered(info)
            let landed = catcher.performDragOperation(info)
            check(landed && bandStore.entries.count == countBefore + 1,
                  "band/drop: a drop on the band lands on the shelf (\(bandStore.entries.count) cards)")
            check(logText().contains("panel: caught in band short=28pt"),
                  "band/drop: logged as caught in the band, with how far short it was")
            bandPC.dragEnded()
            // Not at once: the mouse-up arrives before the system delivers the drop, and a band
            // moved away in that gap loses it (first real-drag run, 2026-09-26).
            check(catcher.isDeployed, "band/lifecycle: right after the mouse-up it is still in place for the drop")
            spin(0.5)
            check(!catcher.isDeployed && catcher.frame == DropCatcherPanel.parkedFrame && catcher.alphaValue == 0,
                  "band/lifecycle: 0.4s after the drag ends it is parked again, off screen and invisible")
            bandPC.dragBegan(on: screen)
            bandPC.hide(reason: "probe-band")
            check(!catcher.isDeployed && catcher.alphaValue == 0,
                  "band/lifecycle: hiding the shelf parks it at once")
            bandPC.dragEnded()
            // A drag with the shelf not summoned (dragActive but the shelf hidden) places nothing.
            shelfPanel.onDropTargetChanged = forward
            bandStore.removeAll()
            try? FileManager.default.removeItem(at: bandFile)
            try? FileManager.default.removeItem(at: dropFile)
        }

        // ---- Section: picture-first cards on the upright shelf (added 2026-09-14)
        // A lone picture card drops its name and is as tall as the picture needs at the
        // 124pt zone width, clamped 64…128; everything else keeps the tuned 88 + two lines.
        // The bar is untouched. Pinned in three layers: the pure rule, the entry-level
        // decision (image / document / stack / bar), and the wiring — the real content view
        // and the real panel must lay out with those heights, not the axis constant.
        do {
            typealias M = ItemCardView.CardMetrics
            let tmp = FileManager.default.temporaryDirectory
            func u(_ n: String) -> URL { tmp.appendingPathComponent(n) }
            func png(_ name: String, _ w: Int, _ h: Int, forget: Bool = true) -> URL {
                let url = u(name)
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSColor(red: 0.9, green: 0.5, blue: 0.2, alpha: 1).setFill()
                NSRect(x: 0, y: 0, width: w, height: h).fill()
                NSGraphicsContext.restoreGraphicsState()
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
                // `forget` is the seam for a same-content rewrite; the overwrite assertion below
                // passes false so the cache key alone has to notice the new file.
                if forget { PictureSize.forget(url) }
                return url
            }

            // Layer 1 — the pure rule. Numbers written down independently at the base tier.
            check(M.pictureHeight(for: nil) == nil, "picture: no size, no picture height")
            check(M.pictureHeight(for: CGSize(width: 390, height: 844)) == 128,
                  "picture: a phone screenshot (9:19.5) caps at 128")
            check(M.pictureHeight(for: CGSize(width: 1440, height: 900)) == 78,
                  "picture: a 16:9 window screenshot takes 78 (124 × 900 / 1440 = 77.5 → 78)")
            check(M.pictureHeight(for: CGSize(width: 512, height: 384)) == 93,
                  "picture: a 4:3 photo takes 93")
            check(M.pictureHeight(for: CGSize(width: 800, height: 800)) == 124,
                  "picture: a square fills the 124 zone width and is 124 tall")
            check(M.pictureHeight(for: CGSize(width: 4000, height: 1000)) == 64,
                  "picture: a panorama is floored at 64 (124 × 1000 / 4000 = 31)")
            check(M.pictureHeight(for: CGSize(width: 0, height: 10)) == nil,
                  "picture: a zero-width size is treated as unknown")
            check(M(thumbnailHeight: 78, nameLines: 0).cardHeight == 98,
                  "picture: a 78 zone with no name makes a 98 card (10 + 78 + 10)")
            check(M(thumbnailHeight: 128, nameLines: 0).cardHeight == 148,
                  "picture: the tallest picture card is exactly the tuned 148 — never taller")
            check(M.pictureMinHeight == 64 && M.pictureMaxHeight == 128,
                  "picture: bounds are 64…128 on the baseline screen")

            // Layer 2 — the entry-level decision.
            let wide = png("probe6-picture-wide.png", 1440, 900)
            let tall = png("probe6-picture-tall.png", 390, 844)
            let doc = u("probe6-picture-notes.md")
            try? "# notes\n".write(to: doc, atomically: true, encoding: .utf8)
            check(PictureSize.of(wide) == CGSize(width: 1440, height: 900), "picture: PictureSize reads a PNG header")
            check(PictureSize.of(doc) == nil, "picture: PictureSize is nil for a document")
            // EXIF orientation 6 (rotate 90°): a 1440×900 file is a 900×1440 picture to the eye.
            let rotated = u("probe6-picture-rotated.jpg")
            if let cg = NSImage(contentsOf: wide)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let dest = CGImageDestinationCreateWithURL(rotated as CFURL, "public.jpeg" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
                CGImageDestinationFinalize(dest)
                PictureSize.forget(rotated)
                check(PictureSize.of(rotated) == CGSize(width: 900, height: 1440),
                      "picture: EXIF orientation 6 swaps width and height (a phone photo reads portrait)")
                check(M.pictureHeight(for: PictureSize.of(rotated)) == 128,
                      "picture: the rotated photo is treated as portrait and caps at 128")
            } else {
                check(false, "picture: could not write the EXIF-rotated sample")
            }
            let picStore = ShelfStore()
            picStore.removeAll()
            picStore.add(urls: [wide])
            picStore.add(urls: [doc])
            picStore.add(urls: [tall])
            let stackA = png("probe6-picture-stack-a.png", 1440, 900)
            let stackB = png("probe6-picture-stack-b.png", 390, 844)
            picStore.add(urls: [stackA, stackB])
            check(picStore.entries.count == 4, "picture: wide, doc, tall and one stack on the shelf (\(picStore.entries.count))")
            if picStore.entries.count == 4 {
                let e = picStore.entries
                check(M.upright(for: e[0]) == M(thumbnailHeight: 78, nameLines: 0),
                      "picture: a lone landscape picture is a 78 zone with no name")
                check(M.upright(for: e[1]) == .upright,
                      "picture: a document keeps the tuned 88 + two-line card")
                check(M.upright(for: e[2]) == M(thumbnailHeight: 128, nameLines: 0),
                      "picture: a lone portrait picture caps at 128 with no name")
                check(M.upright(for: e[3]) == .upright,
                      "picture: a stack keeps the tuned card even when every member is a picture")
                check(M.forAxis(.horizontal, entry: e[0]) == .bar && M.forAxis(.horizontal, entry: e[2]) == .bar,
                      "picture: the bottom bar's card is untouched by the picture rule")
                check(M.forAxis(.vertical, entry: e[0]).cardHeight == 98,
                      "picture: forAxis(.vertical, entry:) routes a picture to its own height")
                // Chrome still lands on the picture with no name slot to stay above.
                let bounds = NSRect(x: 0, y: 0, width: ItemCardView.cardWidth, height: 98)
                let m = M.upright(for: e[0])
                let lock = ItemCardView.CardChrome.lockFrame(in: bounds, metrics: m)
                let thumb = ItemCardView.CardChrome.thumbnailFrame(in: bounds, metrics: m)
                check(ItemCardView.CardChrome.nameSlotFrame(in: bounds, metrics: m) == .zero,
                      "picture: a nameless card has no name slot")
                check(thumb.intersects(lock) && thumb.height == 78 && thumb.minY == 10,
                      "picture: the zone starts at the card pad and the lock sits on it")

                // Layer 3a — the shelf's length sums the cards it actually has.
                check(PanelController.contentLength(cardExtents: [98, 148, 148, 148], edge: .right, cap: 787) == 618,
                      "picture: contentLength sums per-card heights (10 + 98 + 148 + 148 + 148 + 3×10 + 4 + 32 = 618)")
                check(PanelController.contentLength(cardExtents: [], edge: .right, cap: 787) == 166,
                      "picture: no cards → the empty-shelf floor")
                check(PanelController.contentLength(cardExtents: [98, 148, 148, 148], edge: .right, cap: 500) == 500,
                      "picture: the cap still clamps a summed length")
                check(PanelController.contentLength(cards: 2, edge: .right, cap: 787) == 352,
                      "picture: the uniform overload still answers 352 for two tuned cards (10 + 2×148 + 10 + 4 + 32)")
                SwoopSettings.probeOverrides[SwoopSettings.Key.dockEdge] = SwoopSettings.DockEdge.right.rawValue
                let picPC = PanelController(store: picStore)
                let frame = picPC.probeTargetFrame(on: screen)
                let expected = PanelController.contentLength(cardExtents: [98, 148, 148, 148], edge: .right,
                                                             cap: (screen.visibleFrame.height * 0.75).rounded(.down))
                check(frame.height == expected,
                      "picture: the real panel is \(Int(expected)) tall for wide + doc + tall + stack (got \(Int(frame.height))) — a count × 148 would be \(Int(PanelController.contentLength(cards: 4, edge: .right, cap: 9999)))")

                // Layer 3b — the real content view lays the cards out at those heights.
                let picHost = NSHostingView(rootView: ShelfContentView(
                    store: picStore, ui: ShelfUIState(), showsRim: false, axis: .vertical))
                picHost.sizingOptions = []
                picHost.frame = NSRect(x: 0, y: 0, width: PanelController.width, height: 700)
                let picWindow = NSWindow(contentRect: picHost.frame, styleMask: [.borderless],
                                         backing: .buffered, defer: false)
                picWindow.contentView = picHost
                picWindow.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
                picWindow.orderFrontRegardless()
                picHost.layoutSubtreeIfNeeded()
                spin(0.6)
                var picCards: [ShelfItemNSView] = []
                func collect(_ v: NSView) {
                    if let c = v as? ShelfItemNSView { picCards.append(c) }
                    for sub in v.subviews { collect(sub) }
                }
                collect(picHost)
                func height(of title: String) -> CGFloat? { picCards.first { $0.probeEntryTitle == title }?.frame.height }
                check(picCards.count == 4, "picture: four real card views built (\(picCards.count))")
                check(height(of: wide.lastPathComponent) == 98,
                      "picture: the landscape card view is 98 tall in the real list (\(height(of: wide.lastPathComponent) ?? -1))")
                check(height(of: doc.lastPathComponent) == 148,
                      "picture: the document card view stays 148 (\(height(of: doc.lastPathComponent) ?? -1))")
                check(height(of: tall.lastPathComponent) == 148,
                      "picture: the portrait card view is 148 (\(height(of: tall.lastPathComponent) ?? -1))")
                check(height(of: "2 files") == 148,
                      "picture: the stack card view stays 148 (\(height(of: "2 files") ?? -1))")
                // Cards follow each other with the 10pt gap: the second card's top is the first's bottom + 10.
                if let w = picCards.first(where: { $0.probeEntryTitle == wide.lastPathComponent }),
                   let d = picCards.first(where: { $0.probeEntryTitle == doc.lastPathComponent }) {
                    let wf = w.convert(w.bounds, to: picHost), df = d.convert(d.bounds, to: picHost)
                    let gap = picHost.isFlipped ? df.minY - wf.maxY : wf.minY - df.maxY
                    check(abs(gap - 10) < 0.5, "picture: the document card sits 10pt below the 98-tall picture card (gap \(gap))")
                }
                picWindow.orderOut(nil)
            }
            picStore.removeAll()

            // A placeholder (a promised drop still being written) takes a full tuned card in the
            // shelf's length, next to a 98-tall picture card: 10 + 98 + 10 + 148 + 4 + 32 = 302.
            // (Escape found 2026-09-14: dropping the placeholder term left every assertion green.)
            let pendStore = ShelfStore()
            pendStore.removeAll()
            pendStore.add(urls: [wide])
            let pendDir = tmp.appendingPathComponent("probe6-picture-pending", isDirectory: true)
            try? FileManager.default.createDirectory(at: pendDir, withIntermediateDirectories: true)
            _ = pendStore.beginPendingDrop(expectedFiles: 1, directory: pendDir)
            check(pendStore.pendingDrops.count == 1, "picture: one placeholder is pending")
            check(PanelController.contentLength(for: pendStore, edge: .right, cap: 787) == 302,
                  "picture: a pending placeholder counts as a tuned 148 card in the shelf's length (\(Int(PanelController.contentLength(for: pendStore, edge: .right, cap: 787))))")
            pendStore.removeAll()

            // A file overwritten in place with a different picture is re-read: the cache key carries
            // the modification date and byte size, not just the path (2026-09-14).
            let rewritten = png("probe6-picture-rewritten.png", 1440, 900)
            check(PictureSize.of(rewritten) == CGSize(width: 1440, height: 900), "picture: rewritten file, first read")
            _ = png("probe6-picture-rewritten.png", 390, 844, forget: false)
            check(PictureSize.of(rewritten) == CGSize(width: 390, height: 844),
                  "picture: overwriting the file in place with another picture is picked up (\(PictureSize.of(rewritten).map { "\(Int($0.width))×\(Int($0.height))" } ?? "nil"))")

            // The image gate is the extension, not the header: a picture file with no extension
            // reads a size but stays a tuned card. (Escape found 2026-09-14.)
            let noExt = u("probe6-picture-noext")
            try? FileManager.default.removeItem(at: noExt)
            try? FileManager.default.copyItem(at: wide, to: noExt)
            PictureSize.forget(noExt)
            check(PictureSize.of(noExt) == CGSize(width: 1440, height: 900), "picture: the header of an extension-less picture still reads")
            let noExtStore = ShelfStore()
            noExtStore.removeAll()
            noExtStore.add(urls: [noExt])
            check(noExtStore.entries.count == 1 && M.upright(for: noExtStore.entries[0]) == .upright,
                  "picture: an extension-less picture is not treated as an image (tuned card)")
            noExtStore.removeAll()

            // The tallest picture card equals the tuned card at EVERY scale factor, not just the
            // two screens on the desk: `scaled` rounds per term, and at 1.2717 (a 1470×896 visible
            // area) `scaled(128)` made the picture card 189 against a 188 tuned card (2026-09-14).
            do {
                defer { ShelfScale.probeOverride(1.0) }
                for factor in [1.2717, 1.617, 1.9] as [CGFloat] {
                    ShelfScale.probeOverride(factor)
                    let pic = M(thumbnailHeight: M.pictureMaxHeight, nameLines: 0).cardHeight
                    check(pic == M.upright.cardHeight,
                          "picture: at factor \(factor) the capped picture card (\(Int(pic))) equals the tuned card (\(Int(M.upright.cardHeight)))")
                }
            }
            check(M.pictureMaxHeight == 128, "picture: back at factor 1.0 the cap is still 128")
        }

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }
}

/// Minimal NSDraggingInfo for driving the catch band headlessly (same shape as probe5's mock).
final class BandDragInfo: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination: Bool = false
    var numberOfValidItemsForDrop: Int = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [],
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
