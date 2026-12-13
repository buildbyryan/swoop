import AppKit
import SwiftUI

/// The settings window. Hand-built NSWindow + NSHostingController: this app runs
/// a bare `NSApplication.shared.run()` (SwoopApp.swift), so there is no SwiftUI
/// `App`/`Scene` graph for a `Settings` scene to hang from.
///
/// NOTE for future work: the shelf panel never calls orderOut, and that does NOT apply
/// here. The reason there is a floating panel being ordered front DURING A
/// DRAG — this window takes part in no drag and needs no cross-Space residency,
/// so it closes normally. Do not copy that to every window in this app.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let panelController: PanelController
    private var window: SettingsWindow?
    /// Lives here, not in the view: the window is created once and reused, so
    /// the controller is the only thing that knows when it is about to be shown
    /// again and therefore needs re-reading from the system.
    private let model = SettingsModel()
    /// Our own return address. Deliberately NOT shared with
    /// PanelController.previouslyActiveApp — its didResignActive observer nils
    /// that out, and we would hand focus back to nowhere.
    private var previousApp: NSRunningApplication?

    init(panelController: PanelController) {
        self.panelController = panelController
        super.init()
        // The dock-edge picker has to reach the panel: the shelf must move to the
        // other edge as the segment is clicked, not at the next launch. Every
        // other setting is read fresh on the next drag and needs no such wire.
        model.onDockEdgeChanged = { [weak panelController] in
            MainActor.assumeIsolated { panelController?.dockEdgeChanged() }
        }
        // Coming back from System Settings (where launch-at-login approval is
        // granted) makes us active again — that is the moment to find out what
        // the answer turned out to be.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true else { return }
                self.model.refresh()
            }
        }
    }

    func open() {
        // Before anything else: the window may have been built minutes ago and
        // the world may have moved since.
        model.refresh()
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }

        let window = window ?? makeWindow()
        self.window = window

        // A display may have been unplugged since the window last had a frame.
        if !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            window.setFrame(centeredFrame(size: window.frame.size), display: false)
        }
        resizeIfContentHeightChanged(window)

        // Taking key inside our own app fires no didResignActive, so the shelf
        // would keep a lit selection ring while the keyboard has moved here —
        // and space would land in this window instead of previewing a card.
        panelController.relinquishKeyboardForSettings()

        // Cooperative activation is mandatory, not cosmetic: the shortcut
        // recorder only starts listening once it is first responder, and first
        // responder exists only in a key window of an active app (lesson from
        // 2026-07-11: a bare makeKey from a never-active app is unreliable).
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        SwoopLog.write("settings: window opened")
    }

    /// How tall this window should be is NOT a constant, and the window is built
    /// once and reused — so without this it stays frozen at whatever was true the
    /// first time it was opened. Two things move it, and both move while the app
    /// is running (it starts at login and stays up for weeks):
    ///
    /// · Attaching a second display adds the line about which screen brings the
    ///   shelf out. That line is read live, inside the view body — so it appears
    ///   in a window still sized for one display, and gets clipped. This is the
    ///   exact failure the height was just re-measured to remove, arriving
    ///   through the back door (2026-08-08). Plugging an external
    ///   display in and out is a daily gesture, so it is a path users actually walk.
    /// · The usable height of the screen changes with the display, and
    ///   `contentHeight(on:)` clamps against it.
    ///
    /// Rebuilding the hosting controller is what it takes: `SettingsView` is
    /// handed its height at construction.
    /// `usableHeight` exists for the probe; production passes nil and the window
    /// answers from the display it is sitting on.
    private func resizeIfContentHeightChanged(_ window: SettingsWindow,
                                              usableHeight: CGFloat? = nil) {
        guard let content = window.contentView else { return }
        let wanted = usableHeight.map { Self.contentHeight(usableHeight: $0) }
            ?? contentHeight(on: window.screen ?? NSScreen.main)
        let before = content.frame.height
        guard abs(before - wanted) > 0.5 else { return }

        // Read the frame BEFORE swapping the content, and keep using that copy.
        // Assigning a new contentViewController makes AppKit rewrite the window
        // frame on the spot — measured, 520×719 becomes 0×32, holding only the
        // top edge. Anything read after the swap is that collapsed value, so the
        // first version of this method committed a frame 0 points wide (AppKit
        // pushed the width back a frame later, which is why it looked fine) and
        // logged a "before" height of 0 every time (2026-08-08).
        var frame = window.frame
        let chrome = frame.height - before

        window.contentViewController = NSHostingController(
            rootView: SettingsView(height: wanted, model: model)
        )
        // Keep the TOP edge where the user left it. Growing downward would walk
        // the window down the screen a little further every time a display is
        // plugged in.
        frame.origin.y += frame.height - (wanted + chrome)
        frame.size.height = wanted + chrome
        window.setFrame(frame, display: false)
        SwoopLog.write("settings: content height re-derived \(Int(before)) → \(Int(wanted))"
            + " (displays=\(NSScreen.screens.count))")
    }

    #if DEBUG
    /// Build the window and evaluate the whole SwiftUI body WITHOUT ordering it
    /// in. This is where a crash would happen (hosting controller construction,
    /// SPM control initialisers, layout), and it can be checked without putting
    /// a window on screen, so a test run never puts UI on, or takes focus from,
    /// the screen of whoever is using the Mac.
    /// Returns the laid-out content size.
    func probeConstructWindow() -> NSSize {
        let window = self.window ?? makeWindow()
        self.window = window
        window.contentView?.layoutSubtreeIfNeeded()
        return window.contentView?.fittingSize ?? .zero
    }

    /// PNG of the REAL settings window — real shortcut recorder, real
    /// launch-at-login toggle, real layout — captured without ever showing it.
    /// The offline render script has to stub those two rows (bare swiftc cannot
    /// resolve the SPM packages), so this is the only way the screenshot check sees
    /// what actually ships. Same "park it off-screen" trick the shelf uses to
    /// hide; nothing appears, and no screen-recording permission is involved.
    func probeSnapshot(appearance: NSAppearance) -> Data? {
        let window = self.window ?? makeWindow()
        self.window = window
        window.appearance = appearance
        if let screen = NSScreen.main {
            window.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
        }
        window.orderFrontRegardless()
        guard let content = window.contentView else { return nil }
        content.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        // The frame view, not the content view: this window is `.titled`, and
        // capturing only the content leaves the title bar — and the seam where
        // it meets the form background — out of every screenshot (2026-07-31:
        // the shipped window has a title bar, and it had never been
        // looked at once).
        let target = content.superview ?? content
        guard let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return nil }
        target.cacheDisplay(in: target.bounds, to: rep)
        window.orderOut(nil)
        return rep.representation(using: .png, properties: [:])
    }

    /// Drive the re-derive that `open()` performs, without opening anything.
    ///
    /// The contract being checked is "the window's content height equals what
    /// `contentHeight(on:)` says RIGHT NOW", not "the window got taller" — on a
    /// screen too short to grant the full height, the correct answer is the
    /// clamped one and a naive grew/did-not-grow test would read that as a
    /// failure. `target` is that live answer, `wanted` is the unclamped ideal,
    /// so a caller can tell "followed" from "followed, but the screen capped it".
    /// Drives the re-derive against a STATED usable height, so both directions
    /// can be asserted on whatever display the test machine happens to have. Reports
    /// the window's top edge and width either side of the swap too — those are
    /// the two things the first version of this method got wrong while still
    /// looking correct on screen.
    func probeRederiveHeight(usableHeight: CGFloat) -> (before: CGFloat, after: CGFloat,
                                                        target: CGFloat, topBefore: CGFloat,
                                                        topAfter: CGFloat, width: CGFloat)? {
        guard let window, let before = window.contentView?.frame.height else { return nil }
        let topBefore = window.frame.maxY
        resizeIfContentHeightChanged(window, usableHeight: usableHeight)
        return (before, window.contentView?.frame.height ?? before,
                Self.contentHeight(usableHeight: usableHeight),
                topBefore, window.frame.maxY, window.frame.width)
    }

    /// Force a fresh window next call — the settings view samples SwoopSettings
    /// when it is created, so a state-matrix capture has to rebuild between states.
    func probeDiscardWindow() {
        window?.orderOut(nil)
        window = nil
    }

    /// How tall this window's content actually wants to be, measured off the REAL
    /// window — real shortcut recorder, real launch-at-login row, real system
    /// metrics — rather than inferred from pixels.
    ///
    /// Rendering the content on an over-tall canvas and reading the bottom edge
    /// off the image does NOT work here and never did (lesson from 2026-08-07): the
    /// About footer is pinned to the bottom and the grouped Form swallows all the
    /// space in between, so the content fills whatever canvas it is given and the
    /// measurement returns the canvas height every time.
    ///
    /// The layout system knows the answer directly. A grouped `Form` is backed by
    /// an `NSScrollView`, whose document view carries the content's true height
    /// while the clip view carries the height it was granted. Everything outside
    /// the Form (the About block) keeps its natural size, so its height is simply
    /// the difference between the window's content and the Form's viewport.
    ///
    /// Returns nil if the Form is not scroll-view-backed on this OS — better a
    /// missing number than a confidently wrong one.
    func probeFormMetrics() -> (document: CGFloat, viewport: CGFloat, content: CGFloat)? {
        // Same first move as open(): the caller has just set the state being
        // measured, and the view reads it from the model, not from SwoopSettings.
        model.refresh()
        let window = self.window ?? makeWindow()
        self.window = window
        if let screen = NSScreen.main {
            window.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
        }
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        guard let content = window.contentView else { return nil }
        content.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        guard let scroll = Self.firstScrollView(in: content),
              let document = scroll.documentView else { return nil }
        return (document.frame.height, scroll.contentView.bounds.height, content.frame.height)
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = firstScrollView(in: subview) { return found }
        }
        return nil
    }
    #endif

    /// Never taller than the screen can actually show. Nothing used to stop this
    /// window from exceeding the usable height, and the margin had quietly run
    /// out: with a second display the content wants 780, plus a 32-point title
    /// bar, against 721 usable on a 745-tall MacBook screen — 91 over. Worse,
    /// that 721 assumes the Dock is hidden or on a side; park the Dock at the
    /// bottom and roughly 649 remain, at which point even the single-display 732
    /// would have had its version line cut off (2026-07-31).
    ///
    /// So on the smaller of two such screens this window scrolls, by design. That
    /// is the deal the layout makes: the settings screen has grown past what a
    /// 745-tall display can show in one go, and the alternative — moving the
    /// window to whichever display happens to be bigger — would be a stranger
    /// behaviour than a scroll bar.
    ///
    /// Squeezed, the grouped Form scrolls and the About footer stays pinned, so
    /// what gives is the middle of the window rather than its last line.
    /// Takes the usable height as a NUMBER rather than reading it off an
    /// `NSScreen`, for the same reason `DragMonitor.shouldSummon` takes its
    /// `visible` rect as a parameter: it is the only screen-dependent input, and
    /// passing it in is what lets a probe assert every tier without owning the
    /// hardware. Without this seam the clamp can only ever be exercised on
    /// whatever display happens to be plugged in — which on a 745-tall screen
    /// means both the single- and multi-display heights clamp to the same value
    /// and the assertion proves nothing (2026-08-08).
    static func contentHeight(usableHeight: CGFloat) -> CGFloat {
        let chrome = SettingsWindow.frameRect(
            forContentRect: .zero, styleMask: [.titled, .closable]
        ).height
        return min(SettingsView.preferredHeight, (usableHeight - chrome).rounded(.down))
    }

    /// NOTE on which screen answers: `makeWindow()` asks `NSScreen.main` (the one
    /// with keyboard focus) because there is no window yet, while the re-derive
    /// asks `window.screen` (the one the window is actually sitting on). They can
    /// differ on a multi-display desk. It is not a bug today — `open()` pulls a
    /// stranded window back onto a screen before the re-derive runs, so the second
    /// answer is both available and the more correct of the two — but the two
    /// paths do not share a definition, and that is worth knowing before touching
    /// either (2026-08-08).
    private func contentHeight(on screen: NSScreen?) -> CGFloat {
        guard let visible = screen?.visibleFrame else { return SettingsView.preferredHeight }
        return Self.contentHeight(usableHeight: visible.height)
    }

    private func makeWindow() -> SettingsWindow {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let size = NSSize(width: SettingsView.width, height: contentHeight(on: screen))
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Swoop Settings"
        // Programmatically created NSWindows default to true; with ARC holding a
        // strong reference, close() would then over-release.
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .normal
        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: SettingsView(height: size.height, model: model)
        )
        // NOT window.center() (lesson from 2026-07-22, on this very window):
        // centring on an odd-sized screen yields a half-point origin and every
        // hairline in the window renders fuzzy. Round first, then place.
        window.setFrame(centeredFrame(size: size), display: false)
        window.setFrameAutosaveName("SwoopSettingsWindow")
        return window
    }

    private func centeredFrame(size: NSSize) -> NSRect {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(
            x: (visible.midX - size.width / 2).rounded(),
            // Slightly above centre reads as placed rather than dropped.
            y: (visible.midY - size.height / 2 + visible.height * 0.06).rounded(),
            width: size.width,
            height: size.height
        )
    }

    func windowWillClose(_ notification: Notification) {
        SwoopLog.write("settings: window closed")
        // Handing activation back is required, not polite: this app has no menu
        // bar of its own, so staying active after the window goes leaves the
        // user's keystrokes with nowhere to land.
        guard !panelController.shelfHoldsKeyboard else { return }
        if let previous = previousApp, !previous.isTerminated {
            NSApp.yieldActivation(to: previous)
            previous.activate()
            SwoopLog.write("settings: focus returned to \(previous.localizedName ?? "previous app")")
        } else {
            NSApp.deactivate()
        }
        previousApp = nil
    }
}

/// ⌘W has to be handled by hand: an accessory app shows no menu bar even while
/// active, so the standard key equivalents never reach a window (same fact the
/// shelf panel already relies on for ⌘A).
///
/// No `NSApp.mainMenu` is installed on purpose — besides being unnecessary here,
/// KeyboardShortcuts checks the main menu for conflicts and would refuse to
/// record any combination that matched a menu item.
final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
