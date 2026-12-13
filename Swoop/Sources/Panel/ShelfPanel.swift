import AppKit
import Quartz

/// The shelf window:
/// `.nonactivatingPanel` + `canBecomeKey = false` + `.statusBar` level +
/// `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]` — never steals focus,
/// visible on every Space and over full-screen apps.
///
/// The panel itself is the drag destination (registered on the window, not a view),
/// so drops land anywhere on the shelf without fighting SwiftUI hit-testing.
/// Sandbox rule: never read URLs before `performDragOperation` —
/// peeking in `draggingEntered` can invalidate the sandbox extension.
@MainActor
final class ShelfPanel: NSPanel, NSDraggingDestination {
    var onDropTargetChanged: ((Bool) -> Void)?
    /// A drop is about to be ingested, and it came through the shelf itself: the cards it
    /// produces slide in from the side it came through (2026-09-05, direction reworked
    /// 2026-09-06). Carries no coordinate — see `ShelfMotion.entryOffset` for why.
    var onDropLanding: (() -> Void)?
    /// ⌘A while the panel holds the keyboard — select every card (Finder convention,
    /// decided 2026-07-22).
    var onSelectAll: (() -> Void)?
    /// Space pressed while the panel holds key (a card is selected).
    var onSpaceKey: (() -> Void)?
    /// Escape pressed — deselect and give the keyboard back.
    var onEscapeKey: (() -> Void)?
    /// Arrows while the shelf holds key — the selection moves across
    /// cards (Finder-style, preview follows); a stack preview pages internally
    /// instead. Routing decided in PanelController.arrowPressed.
    var onArrowKey: ((Int) -> Void)?
    /// QLPreviewPanel responder-chain control lands here (data source wiring).
    var quickLookCoordinator: QuickLookCoordinator?

    /// Keyboard guard: the panel takes the keyboard only while a card is SELECTED.
    /// Selecting flips this on (then `makeKey()`); clearing it flips it back.
    /// Two paths reach a selection — an explicit card click, and (opt-in, off by
    /// default) a hotkey summon with "take the keyboard" enabled in Settings —
    /// but both run through PanelController.applySelection, so the invariant
    /// holds: gate open ⇔ something is selected. Everything else (drops, drags,
    /// hovers, shows) can never pull key status away from the app the user is
    /// typing in.
    var allowsKeyStatus = false

    /// The gate only blocks FUTURE makeKey calls — it never evicts a window that
    /// already holds key. When the selection dies while we hold the keyboard,
    /// bounce off screen and straight back: the user's app (active all along)
    /// takes the keyboard, the shelf stays visible. Both calls land in one
    /// display cycle, so nothing flashes (silently eaten typing).
    func relinquishKeyIfHeld() {
        guard isKeyWindow else { return }
        let current = frame
        orderOut(nil)
        setFrame(current, display: false)
        orderFrontRegardless()
    }

    /// Shared ingest used by the menu-bar icon as well. When set, perform
    /// goes through `ShelfPasteboard` so the two doors cannot diverge.
    var dropStore: ShelfStore?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 160),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        // .statusBar, not .floating: legacy full-screen apps (slide shows, video
        // players, meeting shares) cover the whole screen with a window ABOVE
        // .floating — the shelf must stay grabbable there (seen in real use;
        // decided 2026-07-17: stay visible over every kind of full screen). Native full-screen Spaces never
        // needed this (their window stays at .normal), so nothing regresses.
        level = .statusBar
        // .canJoinAllApplications (macOS 13+, 1<<18) is THE bit that lets a
        // window join ANOTHER app's full-screen Space. .fullScreenAuxiliary
        // (1<<8) only ever covered our OWN full-screen window — and Swoop, being
        // LSUIElement, never has one, so that bit was always a no-op here. This
        // is why the shelf vanished over another app's full-screen window (an
        // Electron app in the case that surfaced this; 2026-07-17 on one Mac,
        // reproduced 2026-07-29 on another) while activeSpaceDidChange
        // re-ordering did nothing: you cannot order a window front in a Space it
        // never joined.
        //
        // Why NOT raise the level instead: `.canJoinAllApplications` is the public
        // property that lets a window join another app's full-screen Space, so a
        // higher level is not what makes that work. And a higher level stops drops
        // from landing ON the panel (probe6 asserts the level stays .statusBar=25
        // for exactly this reason) — which for a drag shelf is not a trade-off, it
        // is the end of the product.
        //
        // The three constraint groups are independent (Primary/Auxiliary/
        // CanJoinAllApplications is one group; FullScreen* is another), so this
        // set holds at most one bit per group and is legal as written.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .canJoinAllApplications]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = false
        animationBehavior = .none
        registerForDraggedTypes(ShelfPasteboard.acceptedTypes)
    }

    override var canBecomeKey: Bool { allowsKeyStatus }
    override var canBecomeMain: Bool { false }
    // No resignKey override: the gate lives with the SELECTION, not key status.
    // Clearing it on resign would break the space/esc chain the moment the
    // QuickLook panel borrows key status — when QL closes, AppKit
    // hands key back here precisely because canBecomeKey is still true.

    /// Space previews the selected card, escape releases the keyboard, arrows
    /// page a stack preview; anything else is swallowed (a floating shelf must
    /// not beep at stray keys). Repeats are dropped: a held space would strobe
    /// the preview open/shut, a held escape would blow past "close preview"
    /// straight into "hide shelf".
    /// ⌘A is a key EQUIVALENT, not a plain key: with no Edit menu to claim it
    /// (LSUIElement), intercepting here is the deterministic route.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "a" {
            onSelectAll?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        // Space/escape drop repeats (held space strobes the preview, held escape
        // blows past "close preview" into "hide shelf"); arrows KEEP repeats —
        // holding an arrow pages through a stack, Finder-style.
        case 49: if !event.isARepeat { onSpaceKey?() }   // space
        case 53: if !event.isARepeat { onEscapeKey?() }  // escape
        case 123, 126: onArrowKey?(-1)                   // left, up
        case 124, 125: onArrowKey?(1)                    // right, down
        default: break
        }
    }

    // MARK: - QLPreviewPanel responder-chain control

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        quickLookCoordinator != nil
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = quickLookCoordinator
        panel.delegate = quickLookCoordinator
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: - NSDraggingDestination

    /// The shelf and the catch band beside it (`DropCatcherPanel`) are one target.
    private var membership = DropTargetMembership()

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        surfaceEntered(sender)
    }

    /// A drag entered the shelf or its catch band.
    func surfaceEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Ignore drags that originate from our own shelf items (drag-out passing over the panel).
        guard sender.draggingSource == nil else { return [] }
        guard ShelfPasteboard.canAccept(sender.draggingPasteboard) else { return [] }
        // Compact formation while over the shelf — nudges the system to collapse
        // its rich drag preview so the shelf stays readable during hover.
        sender.draggingFormation = .stack
        if membership.enter() {
            onDropTargetChanged?(true)
            // The finger is still on the trackpad here — the one moment a tap can be felt.
            if SwoopSettings.tapOnCatch { ShelfMotion.tapTrackpad() }
        }
        return acceptOperation(for: sender)
    }

    /// The moment a drag enters the shelf, the (often huge) system drag
    /// preview shrinks to a compact tile — the shelf stays readable while hovering.
    /// No URL reading here (sandbox peek rule): only dragging frames are touched.
    func updateDraggingItemsForDrag(_ sender: NSDraggingInfo?) {
        guard let sender, sender.draggingSource == nil else { return }
        let side: CGFloat = 52
        let location = sender.draggingLocation
        var index = 0
        sender.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            let cascade = CGFloat(min(index, 4)) * 4
            item.draggingFrame = NSRect(
                x: location.x - side / 2 + cascade,
                y: location.y - side / 2 - cascade,
                width: side,
                height: side
            )
            index += 1
        }
        SwoopLog.write("panel: drag preview shrunk (\(index) item(s))")
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        surfaceExited()
    }

    /// A drag left the shelf or its catch band. Not switched off on the spot: crossing from the
    /// band onto the shelf arrives as exit-then-enter, and going dark in between would blink the
    /// highlight and tap the trackpad a second time. Decided one run-loop turn later.
    func surfaceExited() {
        membership.exit()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.membership.settle() else { return }
                self.onDropTargetChanged?(false)
            }
        }
    }

    func draggingEnded(_ sender: NSDraggingInfo) {
        surfaceEnded()
    }

    func surfaceEnded() {
        membership.reset()
        onDropTargetChanged?(false)
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        surfacePerform(sender)
    }

    /// A drop on the shelf or its catch band.
    func surfacePerform(_ sender: NSDraggingInfo) -> Bool {
        membership.reset()
        onDropTargetChanged?(false)
        // One ingest for all three doors — this panel, the menu-bar icon, and the
        // Finder service. The panel used to carry its own copy of the priority ladder
        // as a fallback for a nil `dropStore`; `PanelController` sets it in init, so
        // that copy never ran in the app, yet probe5's seventeen priority assertions
        // were pointed at it. Deleted 2026-08-17, after those assertions were moved
        // onto this path (they now read `ShelfPasteboard.probeLast`).
        guard let dropStore else { return false }
        onDropLanding?()
        return ShelfPasteboard.ingest(sender.draggingPasteboard, into: dropStore, source: "panel")
    }

    /// Files: storing a reference, not copying — prefer the badge-free generic
    /// operation when the source allows it. Snippets (text, URLs, raw images): the content is COPIED
    /// into Swoop; answering .generic could make the source editor treat the drop
    /// as a move and CUT the dragged text — always answer .copy.
    private func acceptOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        ShelfPasteboard.acceptOperation(for: sender)
    }
}

/// Whether a drag is over the drop target, when that target is two windows — the shelf and its
/// catch band (2026-09-25). Counted per surface; turning on happens at the first enter, turning
/// off only once no surface holds the drag after the exits have settled.
struct DropTargetMembership {
    private(set) var surfaces = 0
    private(set) var lit = false

    /// True when this enter turns the target on (highlight, trackpad tap).
    @discardableResult
    mutating func enter() -> Bool {
        surfaces += 1
        guard !lit else { return false }
        lit = true
        return true
    }

    mutating func exit() {
        surfaces = max(0, surfaces - 1)
    }

    /// A turn after an exit: true when the target should go dark now.
    @discardableResult
    mutating func settle() -> Bool {
        guard lit, surfaces == 0 else { return false }
        lit = false
        return true
    }

    /// The drag is over — dropped or abandoned.
    mutating func reset() {
        surfaces = 0
        lit = false
    }
}
