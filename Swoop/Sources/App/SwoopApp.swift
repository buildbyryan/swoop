import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Global shortcut to summon/dismiss the shelf. Factory default ⌥⌘S.
    static let toggleShelf = Self("toggleShelf", default: .init(.s, modifiers: [.command, .option]))
}

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    private var store: ShelfStore!
    private var panelController: PanelController!
    private var statusItemController: StatusItemController!
    private var settingsWindowController: SettingsWindowController!
    private var dragMonitor: DragMonitor!
    private var finderServiceProvider: FinderServiceProvider!
    private var hotkeyHoldWork: DispatchWorkItem?
    private var hotkeyRecallFired = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before anything starts watching drags: a second copy must leave without a trace.
        if SingleInstance.anotherCopyShouldStay() {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)

        // Debug-only appearance override for screenshot checks in the sandbox session
        // (`open Swoop.app --args -SwoopAppearance dark|light`); never flips global settings.
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "SwoopAppearance") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif

        store = ShelfStore()
        panelController = PanelController(store: store)
        settingsWindowController = SettingsWindowController(panelController: panelController)
        statusItemController = StatusItemController(
            panelController: panelController,
            store: store,
            settingsWindowController: settingsWindowController
        )

        dragMonitor = DragMonitor()
        dragMonitor.onFileDragBegan = { [weak self] screen in
            // No beacon check here any more. It used to skip dragBegan whenever the
            // plate happened to be open, which latched the shelf off for that whole
            // drag. The plate and the shelf do not compete — they never overlap.
            self?.panelController.dragBegan(on: screen)
        }
        dragMonitor.onFileDragMotion = { [weak self] point in
            self?.statusItemController.noteFileDrag(at: point)
        }
        dragMonitor.onSessionBegan = { [weak self] source in
            self?.panelController.dragSessionBegan(source: source)
        }
        dragMonitor.onDragEnded = { [weak self] in
            self?.statusItemController.noteFileDragEnded()
            self?.panelController.dragEnded()
        }
        dragMonitor.start()

        // Short press toggles the shelf. Hold ~1s recalls the
        // last removed batch and swallows the matching key-up so it does not
        // also toggle.
        KeyboardShortcuts.onKeyDown(for: .toggleShelf) { [weak self] in
            self?.handleToggleKeyDown()
        }
        KeyboardShortcuts.onKeyUp(for: .toggleShelf) { [weak self] in
            self?.handleToggleKeyUp()
        }

        finderServiceProvider = FinderServiceProvider(store: store)
        NSApp.servicesProvider = finderServiceProvider
        NSUpdateDynamicServices()

        #if DEBUG
        // Debug build only. This walks the real store — it adds cards, settles a
        // drag-out, consumes Recall and quits the app — so in a Release build it
        // would do all of that to the copy in daily use. It shipped unguarded in
        // v0.7.9 and the log shows it ran twice on 2026-08-13, leaving four test
        // files on a real shelf. Same rule as every other test seam in this project
        // (SwoopEphemeralShelf, SWOOP_APP_SUPPORT): compiled out of Release, never
        // gated at runtime (lessons from 2026-07-10 and 2026-08-05: a runtime flag
        // can be left on, or set by accident, in the copy that holds real data).
        // `#if DEBUG` is the whole guard, deliberately: the Debug build's bundle id is
        // `…swoop.dev`, a container of its own, so a Debug run can never reach the
        // production shelf. A runtime check on top would be a check for something that
        // cannot happen.
        if UserDefaults.standard.bool(forKey: "SwoopLiveVerify") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                MainActor.assumeIsolated {
                    self?.runLiveVerify()
                }
            }
        }
        #endif

        // First regular launch only: one welcome card lands and the panel slides in
        // by the items-added path — the single sanctioned exception to silent
        // startup. Flag order: set only after the face rendered
        // but BEFORE the add — a failed render or an instant quit gets a retry
        // next launch, while a crash mid-add still can't loop into a popup.
        // Hermetic e2e sessions skip.
        if !store.ephemeral, !UserDefaults.standard.bool(forKey: OnboardingCard.defaultsKey) {
            if ShelfPersistence.snapshotExists {
                // Upgrade on a machine that already runs Swoop (pre-flag build):
                // an existing user gets NO greeting — zero-distraction outranks
                // the demo. Fresh installs (no shelf.json) proceed.
                UserDefaults.standard.set(true, forKey: OnboardingCard.defaultsKey)
                SwoopLog.write("onboarding: skipped (existing shelf)")
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self,
                              !UserDefaults.standard.bool(forKey: OnboardingCard.defaultsKey),
                              let url = OnboardingCard.materialize() else { return }
                        UserDefaults.standard.set(true, forKey: OnboardingCard.defaultsKey)
                        SwoopLog.write("onboarding: welcome card added")
                        self.store.add(urls: [url], swoopOwned: true)
                    }
                }
            }
        }

        // Debug-only: open the settings window straight away
        // (`open Swoop.app --args -SwoopOpenSettings 1`). Verifying that window
        // otherwise means synthetically clicking the menu bar, and a test run never
        // puts UI on, or takes focus from, the screen of whoever is using the Mac.
        // Same family as -SwoopEphemeralShelf / -SwoopAppearance.
        #if DEBUG
        // Zero-disturbance construction check: builds the settings window and
        // runs its whole SwiftUI body, never shows it, then quits.
        if UserDefaults.standard.bool(forKey: "SwoopSettingsSelfTest") {
            let size = settingsWindowController.probeConstructWindow()
            SwoopLog.write("settings: self-test built window content \(Int(size.width))x\(Int(size.height))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
        // Re-measure the window height after adding or removing a row. Prints the
        // height the content actually wants for every state that changes it, so
        // `SettingsView.preferredHeight` is set from a measurement rather than a
        // guess — and specifically NOT from rendering onto an over-tall canvas,
        // which cannot answer this question (lesson from 2026-08-07: the content
        // fills whatever canvas it is given, so the measurement returns the canvas).
        if UserDefaults.standard.bool(forKey: "SwoopSettingsMeasure") {
            measureSettingsHeights()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
        if UserDefaults.standard.bool(forKey: "SwoopSettingsSnapshot") {
            // Inside the container: the app is sandboxed and can only write to
            // paths the user granted. Writing straight into the project folder
            // fails silently (measured 2026-07-31: the log said 8 images were written, none were on disk).
            // The caller copies them out afterwards.
            captureSettingsMatrix(into: SwoopPaths.applicationSupport
                .appendingPathComponent("SettingsSnapshots", isDirectory: true))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
        if UserDefaults.standard.bool(forKey: "SwoopOpenSettings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated { self?.settingsWindowController.open() }
            }
        }
        #endif

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let screens = NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: ",")
        // Launch-at-login goes in the launch line because a boolean was not
        // enough to settle the 2026-08-02 report (the toggle said on, the system said
        // otherwise): the interesting case is "registered but awaiting the
        // user's approval", and only the app's own bundle can ask about itself.
        SwoopLog.write("app: launched v\(version) sandbox=\(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)"
            + " screens=[\(screens)] launchAtLogin=\(LoginItem.stateDescription)")
    }

    #if DEBUG
    /// Print the content height every state of the settings screen actually needs.
    ///
    /// The trigger card's copy is written per dock edge and the multi-display line
    /// only exists on some machines, so the wrapped line count — and therefore the
    /// height — differs between states. The tallest one is what
    /// `SettingsView.preferredHeight` has to cover.
    ///
    /// The launch-at-login row is the one input that cannot be staged: it reflects
    /// what the system says about THIS copy of the app, and its "awaiting approval"
    /// and "unavailable" forms each carry an extra line. It is printed alongside so
    /// the numbers can be read in context, and so a measurement taken from a build
    /// folder is never mistaken for one taken from /Applications.
    private func measureSettingsHeights() {
        // Everything that can change the wrapped line count, and therefore the
        // height: the dock edge (its copy is written twice over), the
        // multi-display line, and the launch-at-login row. The sensitivity tier
        // and the master switch are in here to PROVE they change nothing — three
        // segments of a picker and a disabled label occupy the same rows either way.
        let states: [(name: String, edge: SwoopSettings.DockEdge, dual: Bool,
                      auto: Bool, login: LoginItem.State)] = [
            ("right-single", .right, false, true, .on),
            ("right-dual", .right, true, true, .on),
            ("bottom-single", .bottom, false, true, .on),
            ("bottom-dual", .bottom, true, true, .on),
            ("bottom-dual-triggeroff", .bottom, true, false, .on),
            ("bottom-dual-sensitive-tier", .bottom, true, true, .on),
            ("bottom-dual-login-awaiting", .bottom, true, true, .awaitingApproval),
            ("bottom-dual-login-unavailable", .bottom, true, true, .unavailable),
        ]
        SwoopLog.write("settings-measure: this build's real login row state ="
            + " \(LoginItem.stateDescription) (staged per row below)")
        for state in states {
            SwoopSettings.dockEdge = state.edge
            SwoopSettings.autoTriggerEnabled = state.auto
            SwoopSettings.sensitivity = state.name.contains("sensitive-tier") ? .sensitive : .standard
            SwoopSettings.forcedMultiDisplayNote = state.dual
            LoginItem.probeForcedState = state.login
            settingsWindowController.probeDiscardWindow()
            guard let m = settingsWindowController.probeFormMetrics() else {
                SwoopLog.write("settings-measure: \(state.name) FAILED (no scroll view behind the Form)")
                continue
            }
            // Everything outside the Form keeps its natural size, so the About
            // block's height is whatever the Form was not given.
            let outsideForm = m.content - m.viewport
            SwoopLog.write("settings-measure: \(state.name) form-wants=\(m.document)"
                + " form-got=\(m.viewport) outside-form=\(outsideForm)"
                + " granted-content=\(m.content) → needs=\(m.document + outsideForm)")
        }
        // The window is built once and reused for the life of the process, while
        // the multi-display line is read live — so a display plugged in after the
        // first open used to make that line appear inside a window still sized
        // without it.
        //
        // The first version of this check ran against the real display and proved
        // NOTHING: a 745-tall screen clamps both the single- and multi-display
        // heights to the same 687, the guard early-returned, and the line printed
        // "FOLLOWED" whether or not the code underneath existed at all. Emptying
        // the method would not have changed the output — the same zero-power
        // assertion this project has been caught by twice (2026-08-08).
        //
        // Stating the usable height instead makes it fail when it should: 1050
        // grants the full height, so the flip has to move the window, and every
        // tier is reachable on any hardware.
        SwoopSettings.dockEdge = .bottom
        LoginItem.probeForcedState = .on
        SwoopSettings.forcedMultiDisplayNote = false
        settingsWindowController.probeDiscardWindow()
        _ = settingsWindowController.probeFormMetrics()
        // The four rows are CHAINED — no window is rebuilt between them, so each
        // row's starting height is the previous row's result. Reordering or
        // dropping a row silently changes what the rest of them prove.
        //
        // What each row carries (verified by deleting the method body and by
        // weakening its guard to grow-only, 2026-08-08):
        //   tall/single  the only row crossing from clamped to unclamped — proves
        //                the guard lets a real change through at all. Empty body → FAIL.
        //   tall/dual    the bug itself: the multi-display line arriving. Empty body → FAIL.
        //   short/dual   the only SHRINK direction. An empty body slips past this
        //                one, but a grow-only guard is caught here and nowhere else.
        //   short/single a deliberate no-op row, NOT a fourth coverage: start,
        //                target and expectation are all 687, so every implementation
        //                passes it. It asserts one thing only — that the clamp
        //                arithmetic still says 687 for a 719-tall screen, which is
        //                a real display — plus that nothing moves when
        //                nothing should. Do not read it as a fourth guarantee.
        for (label, usable, dual, expected) in [
            ("tall/single", CGFloat(1050), false, CGFloat(732)),
            ("tall/dual", CGFloat(1050), true, CGFloat(780)),
            ("short/dual", CGFloat(719), true, CGFloat(687)),
            ("short/single (no-op row)", CGFloat(719), false, CGFloat(687)),
        ] {
            SwoopSettings.forcedMultiDisplayNote = dual
            guard let step = settingsWindowController.probeRederiveHeight(usableHeight: usable)
            else { continue }
            var faults: [String] = []
            if abs(step.after - expected) > 0.5 { faults.append("height \(step.after) != \(expected)") }
            if abs(step.target - expected) > 0.5 { faults.append("target \(step.target) != \(expected)") }
            if abs(step.topAfter - step.topBefore) > 0.5 {
                faults.append("top edge moved \(step.topBefore) → \(step.topAfter)")
            }
            if abs(step.width - SettingsView.width) > 0.5 {
                faults.append("width \(step.width) != \(SettingsView.width)")
            }
            SwoopLog.write("settings-measure: re-derive \(label) usable=\(Int(usable))"
                + " \(step.before) → \(step.after) (expect \(expected))"
                + (faults.isEmpty ? "  PASS" : "  FAIL: " + faults.joined(separator: "; ")))
        }

        SwoopSettings.forcedMultiDisplayNote = nil
        LoginItem.probeForcedState = nil
        SwoopSettings.dockEdge = SwoopSettings.defaultDockEdge
        SwoopSettings.autoTriggerEnabled = SwoopSettings.defaultAutoTrigger
        SwoopSettings.sensitivity = SwoopSettings.defaultSensitivity
    }

    /// Walk the settings state matrix and snapshot the real window for each cell.
    /// Runs in the Debug build only, whose bundle id is `…swoop.dev` — so the
    /// values written here land in the development container and can never
    /// disturb the settings of the production copy in daily use.
    private func captureSettingsMatrix(into directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // "dual" pretends a second display is attached. Without it the
        // rightmost-screen line could never appear in a screenshot — and that
        // is the state a dual-screen Mac is in every day, the one where the extra
        // line was within a few points of overflowing the window.
        // The launch-at-login row is staged too, at `.on` — that is what ships
        // (the production copy lives in /Applications with the switch on), while a Debug
        // build run out of a build folder always answers `unavailable` and draws
        // an extra line of apology no user of the released app will ever see. The
        // last cell keeps the awaiting-approval form in the matrix on purpose: it
        // is the one state that adds a second control to the row.
        let states: [(name: String, auto: Bool, tier: SwoopSettings.Sensitivity,
                      dual: Bool, edge: SwoopSettings.DockEdge, login: LoginItem.State)] = [
            ("standard", true, .standard, false, .right, .on),
            ("sensitive", true, .sensitive, false, .right, .on),
            ("strict", true, .strict, false, .right, .on),
            ("off", false, .standard, false, .right, .on),
            ("dual", true, .standard, true, .right, .on),
            // Bottom edge (2026-08-07): its own segmented row, its own diagram and
            // two rewritten paragraphs — none of which the right-edge cells show.
            ("bottom-standard", true, .standard, false, .bottom, .on),
            ("bottom-strict", true, .strict, false, .bottom, .on),
            ("bottom-off", false, .standard, false, .bottom, .on),
            ("bottom-dual", true, .standard, true, .bottom, .on),
            ("bottom-dual-awaiting", true, .standard, true, .bottom, .awaitingApproval),
        ]
        var written = 0
        for (schemeName, appearanceName) in [("light", NSAppearance.Name.aqua),
                                             ("dark", NSAppearance.Name.darkAqua)] {
            guard let appearance = NSAppearance(named: appearanceName) else { continue }
            for state in states {
                SwoopSettings.autoTriggerEnabled = state.auto
                SwoopSettings.sensitivity = state.tier
                SwoopSettings.forcedMultiDisplayNote = state.dual
                SwoopSettings.dockEdge = state.edge
                LoginItem.probeForcedState = state.login
                // The view samples the settings when it is built, so each cell
                // needs its own window.
                settingsWindowController.probeDiscardWindow()
                guard let png = settingsWindowController.probeSnapshot(appearance: appearance) else { continue }
                let url = directory.appendingPathComponent("real-\(schemeName)-\(state.name).png")
                try? png.write(to: url)
                written += 1
            }
        }
        SwoopSettings.forcedMultiDisplayNote = nil
        LoginItem.probeForcedState = nil
        SwoopSettings.dockEdge = SwoopSettings.defaultDockEdge
        SwoopSettings.autoTriggerEnabled = SwoopSettings.defaultAutoTrigger
        SwoopSettings.sensitivity = SwoopSettings.defaultSensitivity
        SwoopLog.write("settings: captured \(written) real-window snapshot(s) → \(directory.path)")
    }
    #endif

    func handleToggleKeyDown() {
        hotkeyRecallFired = false
        hotkeyHoldWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.store.canRecall else { return }
            self.hotkeyRecallFired = true
            if self.store.recallLastRemoved() {
                SwoopLog.write("hotkey: recall")
            }
        }
        hotkeyHoldWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func handleToggleKeyUp() {
        hotkeyHoldWork?.cancel()
        hotkeyHoldWork = nil
        if !hotkeyRecallFired {
            SwoopLog.write("hotkey: toggle")
            panelController.toggle()
        }
    }

    #if DEBUG
    /// Launch with `-SwoopLiveVerify 1`. Hits the same store / status-item /
    /// hotkey / Finder APIs the UI uses, then writes a report and quits.
    ///
    /// Debug-only, and it has to stay that way: it mutates the shelf, consumes the
    /// Recall batch and terminates the app. Both this and its caller shipped in the
    /// v0.7.9 Release binary; the production container's log shows two real runs on
    /// 2026-08-13 that left four test files on the daily-driver shelf.
    ///
    /// A caveat for anyone reading its output: the 1-second hold check races a 1.0s
    /// DispatchWorkItem against a 1.2s asyncAfter on the same main queue, 200ms of
    /// margin between two non-realtime timers. The two 2026-08-13 runs disagreed with
    /// each other on which assertions passed. Treat a green report as weak evidence.
    private func runLiveVerify() {
        var lines: [String] = []
        func check(_ cond: Bool, _ name: String, _ detail: String = "") {
            let mark = cond ? "PASS" : "FAIL"
            let extra = detail.isEmpty ? "" : "  \(detail)"
            lines.append("\(mark)  \(name)\(extra)")
            SwoopLog.write("live-verify: \(mark) \(name)\(extra)")
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("swoop-live-verify", isDirectory: true)
        try? FileManager.default.removeItem(at: work)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        func touch(_ name: String) -> URL {
            let url = work.appendingPathComponent(name)
            try! "verify\n".write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        // 1. Menu-bar drop target is actually installed on the icon
        check(statusItemController.dropTargetIsArmed,
              "menu-bar drop target covers the status item and accepts files")

        // 2. Same ingest the icon's performDragOperation uses
        let dropFile = touch("menubar-drop.txt")
        let beforeDrop = store.totalFileCount
        let dropped = statusItemController.ingestDroppedURLs([dropFile])
        check(dropped, "menu-bar ingest accepted the file")
        check(store.totalFileCount == beforeDrop + 1, "file is on the shelf after menu-bar ingest")
        check(store.entries.contains { $0.urls.contains(where: { $0.lastPathComponent == "menubar-drop.txt" }) },
              "shelf shows menubar-drop.txt")

        // 3. Lock + successful drag-out (same settle the card calls on mouse-up)
        let keep = touch("locked-stay.txt")
        let leave = touch("unlocked-leave.txt")
        store.add(urls: [keep, leave])
        guard let stack = store.entries.last else {
            check(false, "lock fixture landed")
            writeLiveVerify(lines)
            return
        }
        store.setLocked(true, entryID: stack.id, fileIndex: 0)
        check(stack.lockState == .mixed || store.entries.last?.lockState == .mixed, "one member locked")
        store.settleDragOut(entryIDs: [stack.id])
        let stayed = store.entries.contains { $0.files.contains { $0.url.lastPathComponent == "locked-stay.txt" && $0.locked } }
        let left = !store.entries.contains { $0.files.contains { $0.url.lastPathComponent == "unlocked-leave.txt" } }
        check(stayed, "locked file stayed on the shelf after drag-out settle")
        check(left, "unlocked file left the shelf after drag-out settle")
        check(store.canRecall, "unlocked file entered Recall")

        // 4. Long-press hotkey: same handlers ⌥⌘S calls. Must not block the
        // main queue — the 1s timer is a GCD source and only fires if we return.
        let shownBefore = panelController.isShown
        handleToggleKeyDown()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            self.handleToggleKeyUp()
            check(!self.store.canRecall, "1s hold consumed Recall")
            check(self.store.entries.contains { $0.urls.contains(where: { $0.lastPathComponent == "unlocked-leave.txt" }) },
                  "1s hold put unlocked-leave.txt back on the shelf")
            check(self.panelController.isShown == shownBefore,
                  "1s hold did not also toggle the panel")

            // 5. Show in Finder — the exact NSWorkspace call the right-click menu uses
            let reveal = touch("reveal-me.txt")
            self.store.add(urls: [reveal])
            guard let revealEntry = self.store.entries.last else {
                check(false, "reveal fixture landed")
                self.writeLiveVerify(lines)
                return
            }
            let revealed = self.store.revealInFinder(entryID: revealEntry.id)
            check(revealed, "revealInFinder returned true")
            let expected = self.store.resolvedURLForReveal(entryID: revealEntry.id)
            check(expected != nil, "reveal path is live", expected?.path ?? "")
            self.writeLiveVerify(lines, revealPath: expected?.path)
        }
    }

    private func writeLiveVerify(_ lines: [String], revealPath: String? = nil) {
        let text = (lines + ["revealPath=\(revealPath ?? "")", "done=1"]).joined(separator: "\n") + "\n"
        SwoopLog.write("live-verify: report\n\(text)")
        let url = SwoopPaths.applicationSupport.appendingPathComponent("live-verify-report.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            NSApp.terminate(nil)
        }
    }
    #endif

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        dragMonitor?.stop()
        SwoopLog.write("app: terminating")
    }
}
