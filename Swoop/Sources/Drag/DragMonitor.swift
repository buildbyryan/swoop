import AppKit

/// True while OUR OWN drag-out session is in flight (set before
/// beginDraggingSession, cleared in the endedAt callback). DragMonitor digests
/// the pasteboard change without opening a session, so a self drag never
/// rewrites currentScreen (cross-screen panel teleport) nor re-triggers the
/// panel. The flag is set BEFORE the AppKit call — the
/// pasteboard write happens synchronously inside it, on the same main thread,
/// so no monitor can observe the change before the flag.
@MainActor
enum DragOutState {
    static var active = false
}

/// Global drag detection, built on what early prototypes established:
/// - Dual channel: NSEvent global/local monitors for `.leftMouseDragged` (channel A)
///   plus a 200 ms poll timer (channel B) — both compare the drag pasteboard's
///   `changeCount` against the last seen value; a jump means a new drag session.
/// - Two-phase data arrival: types can appear before URLs, so content checks retry
///   for ~750 ms before giving up on a session.
/// - Zero TCC: mouse-event global monitors need no Accessibility/Input Monitoring.
/// - Drag end: `.leftMouseUp` monitors, with `NSEvent.pressedMouseButtons` polled as a
///   fallback because mouse-up events are not guaranteed to reach monitors during a
///   native drag session.
@MainActor
final class DragMonitor {
    /// Fired once per drag session, only when the session carries files.
    var onFileDragBegan: ((NSScreen?) -> Void)?
    /// Cursor while a confirmed file drag is in flight (cocoa coords). The
    /// menu-bar drop beacon uses this to open before the 28pt icon is hit.
    var onFileDragMotion: ((NSPoint) -> Void)?
    /// Fired when a file drag session ends (mouse released), regardless of drop target.
    var onDragEnded: (() -> Void)?
    /// Fired when any drag session opens, before its content is known, with the app that was
    /// frontmost at that moment. PanelController hands activation back to it when the drag
    /// ends. Every session that opens here also ends through `onDragEnded`.
    var onSessionBegan: ((NSRunningApplication?) -> Void)?

    private let dragPasteboard = NSPasteboard(name: .drag)
    private var lastChangeCount = 0
    private var monitors: [Any] = []
    private var pollTimer: Timer?
    private var sessionActive = false
    private var fileDragReported = false

    // Edge-trigger calibration telemetry — log-only, nothing reads it back. Per-session
    // trajectory features (duration/path/displacement/longest hold/source app/fn)
    // so displacement + hesitation thresholds get tuned on real usage instead of
    // guesses. Sampled from the dragged-event monitors plus the 200 ms poll.
    private var sessionStart: Date?
    private var sessionStartPoint: NSPoint = .zero
    private var lastSamplePoint: NSPoint = .zero
    private var pathLength: Double = 0
    private var maxDisplacement: Double = 0
    private var dwellAnchor: NSPoint = .zero
    private var dwellBegan: Date?
    private var longestDwell: TimeInterval = 0
    // fn is recorded for the log only and drives NOTHING. Users bind fn to other
    // tools (dictation, input switching), so Swoop must never claim it. Kept as a
    // telemetry column purely so historical rows stay comparable.
    private var fnAtStart = false
    private var fnPrev = false
    private var fnEdge = false
    private var sourceAppID: String?

    // MARK: - Edge-zone trigger (decided 2026-07-31)
    //
    // Pop out only when the drag is heading that way and nearly there — the shelf appears
    // when the drag approaches the right screen edge, not the moment a drag starts.
    /// How far in from the right edge the trigger zone reaches.
    /// ≥ panel width (168 since 2026-08-05) is a hard floor: anything dropped ON the panel must
    /// have crossed the zone, so a zone this wide cannot miss a real use. The
    /// extra 40pt buys the user ~50ms of "see it appear" before they let go.
    /// 320 is the value on the baseline screen (1147×719); the actual width is that times
    /// the current scale factor (`ShelfScale`). Since 2026-08-25 the trigger area follows the
    /// screen: this band is 27.9% of the baseline screen width, and a fixed number would leave
    /// only 16.7% on a 1920-wide screen, doubling the distance from mid-screen to reach it.
    /// The contract "zone depth ≥ the shelf's own thickness" holds at every factor — both
    /// sides are multiplied by the same number, and probe6 pins this with synthetic screen sizes.
    static var edgeZoneWidth: CGFloat { ShelfScale.scaled(320) }
    /// Top/bottom exclusion. Screen corners are commonly hot corners (bottom-right
    /// = show desktop, which users actively invoke while dragging), so the zone must
    /// not cover them.
    static var cornerGuard: CGFloat { ShelfScale.scaled(80) }
    /// Minimum travel before the zone can arm. Kills "pick up and put back down"
    /// inside a window that happens to sit against the right edge. Measured on
    /// clean data: 0/27 real uses travelled less than 134pt, 4/5 misfires less
    /// than 100pt.
    ///
    /// User-adjustable since v0.5.0 (the settings screen's Sensitivity tiers): the gate is
    /// `SwoopSettings.minTravel`, read fresh on every drag so a tier change bites at once.

    /// Set once the drag is confirmed to carry files; cleared when the panel is
    /// triggered or the session ends. While true, we watch the cursor.
    private var awaitingEdgeZone = false
    private var panelTriggered = false
    /// Fast sampling only while a confirmed file drag is in flight: the 5 Hz idle
    /// poll would step ~150pt between samples at the measured median drag speed
    /// (739 pt/s) and could jump clean over the 320pt zone.
    private var fastTimer: Timer?

    private static let fileTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        NSPasteboard.PasteboardType("NSFilenamesPboardType"),
        // File promises (browser images, Photos, Mail attachments) are file
        // drags too; the legacy promise type still shows up from older sources.
        NSPasteboard.PasteboardType("Apple files promise pasteboard type"),
    ] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    func start() {
        lastChangeCount = dragPasteboard.changeCount
        SwoopLog.write("dragmonitor: started baseline changeCount=\(lastChangeCount)")

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkForNewDragSession()
                self?.sampleTelemetry()
            }
        }) { monitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged], handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.checkForNewDragSession()
                self?.sampleTelemetry()
            }
            return event
        }) { monitors.append(m) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.endSessionIfNeeded() }
        }) { monitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.endSessionIfNeeded() }
            return event
        }) { monitors.append(m) }

        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkForNewDragSession()
                self.sampleTelemetry()
                // Fallback drag-end detection: the mouse button is no longer down.
                if self.sessionActive && NSEvent.pressedMouseButtons & 1 == 0 {
                    self.endSessionIfNeeded()
                }
            }
        }
        // .common, not .default: the poll channel must keep ticking during
        // event-tracking (drag sessions, menu tracking), or channel B stalls
        // exactly when it matters.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func checkForNewDragSession() {
        let count = dragPasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        // Self drag-out: digest the changeCount but never open a session. Clearing
        // the flag later cannot resurrect a ghost session — the count is consumed.
        if DragOutState.active {
            SwoopLog.write("drag: self drag-out, session ignored")
            return
        }
        if sessionActive {
            // Same drag session, data arrived late (the two-phase rule above) — keep
            // confirming content, do NOT reset session state (double-begin bug).
            if !fileDragReported { attemptContentCheck(retriesLeft: 5) }
            return
        }
        sessionActive = true
        fileDragReported = false
        beginTelemetry()
        SwoopLog.write("drag: new session changeCount=\(count)")
        onSessionBegan?(NSWorkspace.shared.frontmostApplication)
        attemptContentCheck(retriesLeft: 5)
    }

    /// At changeCount jump the pasteboard may only carry types (or nothing);
    /// URLs land moments later. Retry with short delays before ignoring the session.
    private func attemptContentCheck(retriesLeft: Int) {
        guard sessionActive, !fileDragReported else { return }
        let types = dragPasteboard.types ?? []
        if Self.fileTypes.contains(where: types.contains) {
            fileDragReported = true
            SwoopLog.write("drag: file drag confirmed types=\(types.prefix(4).map(\.rawValue))")
            // No longer summons the panel here. Arm the edge watcher instead —
            // the shelf appears when the drag nears the right edge, not now.
            awaitingEdgeZone = true
            startFastSampling()
            onFileDragMotion?(NSEvent.mouseLocation)
            checkEdgeZone()  // the drag may already be in the zone
            return
        }
        guard retriesLeft > 0 else {
            SwoopLog.write("drag: no file types after retries, ignoring session (types=\(types.prefix(4).map(\.rawValue)))")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated { self?.attemptContentCheck(retriesLeft: retriesLeft - 1) }
        }
    }

    /// Watch the cursor against the right-edge zone. Called from both the dragged-
    /// event monitors and the fast poll, so it does not depend on event delivery
    /// (which AppKit does not guarantee during a native drag session).
    /// Pure verdict: reads no live hardware, touches no timer, needs no real
    /// NSScreen. `checkEdgeZone` feeds it the true cursor and visibleFrame; the
    /// headless probe feeds synthetic rectangles — which is the only way the
    /// tiers, the corner guard, the multi-display rule and the master switch can
    /// be asserted at all without moving the user's mouse.
    ///
    /// `visible` is `screen.visibleFrame` (not `frame`): a right-side Dock must
    /// not sit under the zone. Both settings arrive as parameters rather than
    /// being read inside, so a probe can drive any tier without writing to the
    /// real preference domain.
    static func shouldSummon(cursor: NSPoint,
                             visible: NSRect,
                             travel: Double,
                             hasNeighborBeyondEdge: Bool,
                             autoTriggerEnabled: Bool,
                             minTravel: Double,
                             edge: SwoopSettings.DockEdge = .right) -> Bool {
        guard autoTriggerEnabled else { return false }
        // Multi-display: if another screen sits immediately beyond this edge, the
        // edge is a doorway, not a wall — crossing it just means moving to the
        // next display. Arming there would fire on every cross-screen carry while
        // the shelf lives on the other side.
        //
        // This is also exactly the fault that produced the bottom edge: on a
        // dual-display desk the external display's right edge IS a doorway, so the
        // shelf could never be summoned there — 0 of 3 drags landed during the
        // dual-screen session. The bottom edge is a wall on both displays.
        guard !hasNeighborBeyondEdge else { return false }
        guard travel >= minTravel else { return false }
        // The zone depth stays 320 on either edge. Its contract is
        // `depth >= the panel's own extent`, so anything dropped ON the panel must
        // have crossed the zone first: 320 clears the upright shelf's 168 width and
        // the bottom bar's PanelController.barHeight — 140 since 2026-08-08, so the
        // two margins are 152 and 180, not the one number this used to claim.
        // probe6 asserts the contract itself against both constants.
        switch edge {
        case .right:
            return cursor.x >= visible.maxX - edgeZoneWidth
                && cursor.y >= visible.minY + cornerGuard
                && cursor.y <= visible.maxY - cornerGuard
        case .bottom:
            // Corner guard now runs along x: the bottom-left and bottom-right
            // corners stay free (bottom-right is the usual "show desktop" hot corner).
            return cursor.y <= visible.minY + edgeZoneWidth
                && cursor.x >= visible.minX + cornerGuard
                && cursor.x <= visible.maxX - cornerGuard
        }
    }

    private func checkEdgeZone() {
        guard awaitingEdgeZone, !panelTriggered else { return }
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) })
                ?? NSScreen.mainDisplay() else { return }
        let edge = SwoopSettings.dockEdge
        // The shelf only lives on the main display. A drag on the laptop must
        // not summon a second copy over there. `mainDisplay()` is the zero
        // screen, NOT `NSScreen.main` — see the note on that helper.
        let mainID = NSScreen.mainDisplay()?.displayID
        let thisID = screen.displayID
        guard mainID == nil || thisID == nil || mainID == thisID else { return }
        // Main display's right edge is a wall for THIS app, even when another
        // screen sits immediately beyond it (decided 2026-08-13). Bottom still
        // respects a real neighbor below.
        let hasNeighborBeyondEdge: Bool
        if edge == .right {
            hasNeighborBeyondEdge = false
        } else {
            hasNeighborBeyondEdge = NSScreen.screens.contains {
                guard $0 !== screen else { return false }
                return $0.frame.maxY <= screen.frame.minY + 1
            }
        }
        // The master switch is enforced HERE, inside the verdict, and nowhere
        // else. Every alternative site is dirtier: gating in attemptContentCheck
        // would also skip startFastSampling(), dropping telemetry from 60 Hz back
        // to 5 Hz — and that telemetry is the entire food supply for edge-trigger
        // calibration, so users who turn the switch off would stop producing
        // usable data. Gating in AppDelegate or PanelController.dragBegan would
        // keep the panel down but leave `panelTriggered` set, the "summoning
        // shelf" line written, and `summoned=true` in the metrics — i.e. a lying
        // log, which in this project is the most expensive kind of dirt.
        guard Self.shouldSummon(cursor: p,
                                visible: screen.visibleFrame,
                                travel: maxDisplacement,
                                hasNeighborBeyondEdge: hasNeighborBeyondEdge,
                                autoTriggerEnabled: SwoopSettings.autoTriggerEnabled,
                                minTravel: SwoopSettings.minTravel,
                                edge: edge) else { return }
        panelTriggered = true
        awaitingEdgeZone = false
        // Log the axis that actually decided it, so a "why did it not pop up"
        // report can be read straight from the log on either edge.
        let approach = edge == .right ? "x=\(Int(p.x))" : "y=\(Int(p.y))"
        SwoopLog.write("drag: edge zone entered (edge=\(edge.rawValue) \(approach)"
            + " travel=\(Int(maxDisplacement))pt gate=\(Int(SwoopSettings.minTravel))) — summoning shelf")
        onFileDragBegan?(screen)
    }

    private func startFastSampling() {
        guard fastTimer == nil else { return }
        // 60 Hz while a confirmed file drag is in flight. NSEvent.mouseLocation
        // reads a cached value (microseconds), so this is cheap; it also makes
        // the trigger independent of drag-event delivery.
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sampleTelemetry()
                if self?.fileDragReported == true {
                    self?.onFileDragMotion?(NSEvent.mouseLocation)
                }
                self?.checkEdgeZone()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        fastTimer = t
    }

    private func stopFastSampling() {
        fastTimer?.invalidate()
        fastTimer = nil
    }

    private func endSessionIfNeeded() {
        guard sessionActive else { return }
        sampleTelemetry() // final sample at the release point
        sessionActive = false
        stopFastSampling()
        let hadFileDrag = fileDragReported
        let reachedZone = panelTriggered
        awaitingEdgeZone = false
        panelTriggered = false
        fileDragReported = false
        logTelemetry(fileDrag: hadFileDrag, summoned: reachedZone)
        SwoopLog.write("drag: session ended (fileDrag=\(hadFileDrag))")
        // Always notify: if content confirmation never succeeded, the panel state
        // machine still needs dragActive cleared or an empty panel hangs forever.
        onDragEnded?()
    }

    // MARK: - Edge-trigger calibration telemetry

    private func beginTelemetry() {
        let p = NSEvent.mouseLocation
        sessionStart = Date()
        sessionStartPoint = p
        lastSamplePoint = p
        pathLength = 0
        maxDisplacement = 0
        dwellAnchor = p
        dwellBegan = Date()
        longestDwell = 0
        fnAtStart = NSEvent.modifierFlags.contains(.function)
        fnPrev = fnAtStart
        fnEdge = false
        sourceAppID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    private func sampleTelemetry() {
        guard sessionActive else { return }
        let p = NSEvent.mouseLocation
        pathLength += Double(hypot(p.x - lastSamplePoint.x, p.y - lastSamplePoint.y))
        lastSamplePoint = p
        maxDisplacement = max(maxDisplacement,
                              Double(hypot(p.x - sessionStartPoint.x, p.y - sessionStartPoint.y)))
        let fn = NSEvent.modifierFlags.contains(.function)
        if fn && !fnPrev { fnEdge = true }
        fnPrev = fn
        // Longest stay inside a 6 pt radius = the hover-and-hold ("drag and hold still")
        // signal hesitation detection will be tuned against.
        if hypot(p.x - dwellAnchor.x, p.y - dwellAnchor.y) > 6 {
            dwellAnchor = p
            dwellBegan = Date()
        } else if let began = dwellBegan {
            longestDwell = max(longestDwell, Date().timeIntervalSince(began))
        }
    }

    private func logTelemetry(fileDrag: Bool, summoned: Bool) {
        guard let began = sessionStart else { return }
        sessionStart = nil
        let end = NSEvent.mouseLocation
        let dur = Date().timeIntervalSince(began)
        let disp = Double(hypot(end.x - sessionStartPoint.x, end.y - sessionStartPoint.y))
        func f(_ v: Double) -> String { String(format: "%.1f", v) }
        SwoopLog.write("drag: metrics dur=\(f(dur))s path=\(f(pathLength))pt disp=\(f(disp))pt"
            + " maxDisp=\(f(maxDisplacement))pt hold=\(f(longestDwell))s"
            + " src=\(sourceAppID ?? "?") fn0=\(fnAtStart) fnEdge=\(fnEdge) fileDrag=\(fileDrag)"
            // Start/end coordinates and the zone verdict: without these the
            // edge-zone rule's real-world hit rate cannot be measured at all
            // (the old telemetry recorded distances but never positions).
            + " from=(\(Int(sessionStartPoint.x)),\(Int(sessionStartPoint.y)))"
            + " to=(\(Int(end.x)),\(Int(end.y))) summoned=\(summoned)")
    }
}

extension NSScreen {
    /// The display the shelf lives on (decided 2026-08-16: main display only, both
    /// edges; the second screen gets nothing, because the user is sometimes not
    /// looking at it and then cannot find where to let go on the screen they ARE
    /// looking at).
    ///
    /// **Not `NSScreen.main`.** AppKit's header says it plainly — `screens` is
    /// "All screens; first one is 'zero' screen", `mainScreen` is "Screen with
    /// key window". Swoop is LSUIElement and takes a key window only in one deliberate,
    /// transient case — the cooperative activation space-bar preview needs, which hands
    /// focus straight back (`PanelController.selectEntry`). Every other moment, and in
    /// particular every moment a drag is in flight, `NSScreen.main` reports the
    /// screen the *frontmost other
    /// app* has focus on, and moves when the user clicks a window on the laptop.
    /// The display with the menu bar is the zero screen, origin (0,0).
    static func mainDisplay() -> NSScreen? {
        screens.first { $0.frame.origin == .zero } ?? screens.first
    }

    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
