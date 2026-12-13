import AppKit

/// Menu bar presence. EITHER mouse button opens the menu.
///
/// Left click used to toggle the shelf and only right click opened the menu.
/// Dropped on 2026-08-02, for good reason: nothing on a menu bar icon
/// advertises "there is a right-click menu here", so every setting in this app
/// sat behind a gesture a new user has no reason to try. Showing/hiding the
/// shelf is still one click away — it is the first item in the menu — and the
/// ⌥⌘S shortcut is unchanged.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let panelController: PanelController
    private let store: ShelfStore
    private let settingsWindowController: SettingsWindowController
    private var dropView: StatusItemDropView?
    private let beacon = StatusDropBeacon()
    private var beaconVisible = false
    /// After a menu-bar drop lands, leftover drag-motion samples would reopen
    /// the plate and hide the just-shown shelf. Ignore them until mouse-up.
    private var holdBeaconUntilDragEnds = false
    /// Where the plate is currently pointing, so 60 Hz samples do not re-place it.
    private var lastBeaconIcon: NSRect?

    init(panelController: PanelController, store: ShelfStore,
         settingsWindowController: SettingsWindowController) {
        self.panelController = panelController
        self.store = store
        self.settingsWindowController = settingsWindowController
        statusItem = NSStatusBar.system.statusItem(withLength: 28)
        super.init()

        if let button = statusItem.button {
            // The system button draws the icon; the overlay does one thing only: catch drops.
            //
            // From v0.7.9 to v0.8.0 build 35 it was the other way round — `button.image = nil` +
            // `setAccessibilityElement(false)`, with the overlay drawing the icon itself. That
            // lost three behaviors only the system button provides: the template image inverts
            // automatically while the menu is open (a self-drawn NSView does not take part, so
            // this was the one menu bar icon that did not highlight when its menu opened),
            // VoiceOver reads it as a button (switched off, it was a mute element), and ⌘-drag
            // to rearrange menu bar icons (that chain relies on the button's own event tracking).
            //
            // The stated reason for moving it out — "the image would cover the drop target" —
            // does not hold: the overlay is a subview of the button and draws above the image.
            // What actually competes is the button's action, and the overlay's mouseDown taking
            // that over is enough; the icon never needed to move with it.
            button.image = StatusItemGlyph.image(accepting: false)
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Swoop")
            button.setAccessibilityHelp("Drop files here to put them on the shelf, or click to open the menu")
            let drop = StatusItemDropView(frame: button.bounds)
            drop.autoresizingMask = [.width, .height]
            drop.owner = self
            button.addSubview(drop)
            dropView = drop
            DispatchQueue.main.async { [weak button, weak drop] in
                guard let button, let drop else { return }
                drop.frame = button.bounds
                SwoopLog.write("statusitem: dropView frame=\(NSStringFromRect(drop.frame))")
            }
        }
        beacon.onDrop = { [weak self] sender in
            self?.ingestStatusItemDrop(sender) ?? false
        }
        // Launch is the one moment with no drag in flight, which is exactly what
        // settling this panel's Space membership requires (lesson from 2026-07-30:
        // re-joining a Space during a drag session fails about a third of the time).
        beacon.establishSpaceMembership()
        SwoopLog.write("statusitem: installed")
    }

    /// Called on every file-drag cursor sample. Opens the plate
    /// when the pointer is near the menu-bar icon — not only when it hits the
    /// 28pt glyph.
    func noteFileDrag(at cocoaPoint: NSPoint) {
        guard !holdBeaconUntilDragEnds else { return }
        guard let icon = iconScreenFrame else { return }
        let near = icon.insetBy(dx: -96, dy: -72)
        let overBeacon = beaconVisible && beacon.frame.insetBy(dx: -8, dy: -8).contains(cocoaPoint)
        if near.contains(cocoaPoint) || overBeacon {
            showBeacon(under: icon)
        } else {
            hideBeacon()
        }
    }

    func noteFileDragEnded() {
        holdBeaconUntilDragEnds = false
        hideBeacon()
    }

    private var iconScreenFrame: NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func showBeacon(under icon: NSRect) {
        guard !beaconVisible else {
            // Already open. `noteFileDrag` runs on every 60 Hz drag sample, and
            // re-placing the plate on each one re-ran sizeToFit, setFrame and a fresh
            // 0.14s fade for no visible gain. Only move it if the icon actually moved
            // (the user re-ordering the menu bar mid-drag).
            if icon != lastBeaconIcon { beacon.show(under: icon); lastBeaconIcon = icon }
            return
        }
        beaconVisible = true
        lastBeaconIcon = icon
        // The shelf is deliberately left alone here.
        //
        // v0.7.9 hid it whenever the plate opened. That had no geometric basis — the
        // two never overlap. On a 1920×1080 main display the shelf tops out at y 924
        // (75% of the 1056pt usable height, centred) while the plate hangs at y
        // 1016–1059 under the menu bar: 92pt of clearance, and the bottom-edge dock is
        // further away still. probe6 pins that gap.
        //
        // What it cost: the shelf did not come back. It only reappears if the edge zone
        // re-arms, which it cannot once auto-trigger is off or this drag has already
        // used its summon — so the user let go where the shelf used to be and the file
        // landed in the window behind it. Restoring it on the way out (tried first,
        // 2026-08-17) fixed that but made the shelf strobe: the user's own drag hid and
        // restored it three times in two seconds as the pointer crossed the zone edge.
        // Not touching it at all is both simpler and better than either.
        beacon.show(under: icon)
        SwoopLog.write("statusitem: drop beacon shown")
    }

    private func hideBeacon() {
        guard beaconVisible else { return }
        beaconVisible = false
        lastBeaconIcon = nil
        beacon.hide()
    }

    /// True when the menu-bar icon has a live drop target covering it and
    /// accepting the same types as the shelf. The system only delivers a real
    /// Finder drag if this is armed.
    var dropTargetIsArmed: Bool {
        guard let dropView, let button = statusItem.button else { return false }
        return dropView.superview === button
            && dropView.registeredDraggedTypes.contains(.fileURL)
            && dropView.frame == button.bounds
    }

    /// Same ingest `performDragOperation` uses after AppKit hands us the drag.
    @discardableResult
    func ingestDroppedURLs(_ urls: [URL]) -> Bool {
        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        handleDropHover(true)
        let ok = ShelfPasteboard.ingest(pb, into: store, source: "statusitem")
        handleDropHover(false)
        if ok { SwoopLog.write("statusitem: drop landed") }
        return ok
    }

    fileprivate func handleDropHover(_ on: Bool) {
        // Swap the glyph, draw no backing plate. Accepting used to lay a white plate at alpha
        // 0.96 under the icon — no menu bar icon backs itself like that, and it is exactly the
        // opaque color plate the drop beacon just got rid of (a glass surface must actually let
        // the background through; opaque on glass reads as a plastic board). The feedback is
        // carried by the glyph switching from tray.fill to tray.and.arrow.down.fill plus the
        // drop beacon that pops up at the same moment — clear enough.
        statusItem.button?.image = StatusItemGlyph.image(accepting: on)
    }

    /// Menu open/close. The system only highlights the button on paths it recognizes, and
    /// this menu is attached at click time (`showMenu` sets `statusItem.menu = menu` and then
    /// calls `performClick`), so light it explicitly and put it out on close; the template
    /// image's inversion follows `isHighlighted` on the system's side.
    func menuWillOpen(_ menu: NSMenu) {
        statusItem.button?.highlight(true)
    }

    fileprivate func noteIconDropTargeted(_ on: Bool) {
        beacon.setIconTargeted(on)
    }

    fileprivate func ingestStatusItemDrop(_ sender: NSDraggingInfo) -> Bool {
        handleDropHover(false)
        let ok = ShelfPasteboard.ingest(sender.draggingPasteboard, into: store, source: "statusitem")
        holdBeaconUntilDragEnds = true
        hideBeacon()
        if ok {
            SwoopLog.write("statusitem: drop landed")
            // Duplicates skip store.add, so items-added never fires — still
            // show whatever is already on the shelf.
            if !store.isVisiblyEmpty {
                panelController.show(on: nil, reason: "menubar-landed")
            }
        }
        return ok
    }

    fileprivate func statusItemClickedFromDropView() {
        SwoopLog.write("statusitem: click, opening menu")
        showMenu()
    }

    private func showMenu() {
        let menu = NSMenu()
        // NSMenu re-computes item enabling on display and overrides manual isEnabled;
        // we manage enabling ourselves (Clear All greys out on an empty shelf).
        menu.autoenablesItems = false
        menu.delegate = self

        let toggleItem = NSMenuItem(
            title: panelController.isShown ? "Hide Shelf" : "Show Shelf",
            action: #selector(toggleShelf),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let clearItem = NSMenuItem(title: "Clear All", action: #selector(clearAll), keyEquivalent: "")
        clearItem.target = self
        // isVisiblyEmpty, not entries.isEmpty: with only a receiving placeholder
        // aboard, the panel footer offers Clear — the menu must agree (and
        // removeAll does abandon in-flight receipts).
        clearItem.isEnabled = !store.isVisiblyEmpty
        menu.addItem(clearItem)

        let recallItem = NSMenuItem(title: "Recall Last Removed", action: #selector(recallLast), keyEquivalent: "")
        recallItem.target = self
        recallItem.isEnabled = store.canRecall
        menu.addItem(recallItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        // Read fresh on every menu open, and show the system's third answer
        // rather than flattening it into a tick: "registered but not approved"
        // is not the same as "on", and pretending otherwise is what put a
        // checkmark next to something the user never chose.
        let launchState = LoginItem.state
        let launchItem = NSMenuItem(
            title: launchState == .awaitingApproval
                ? "Launch at Login (approve in System Settings)"
                : "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchItem.target = self
        switch launchState {
        case .on: launchItem.state = .on
        case .awaitingApproval: launchItem.state = .mixed
        case .off, .unavailable: launchItem.state = .off
        }
        launchItem.isEnabled = launchState != .unavailable
        menu.addItem(launchItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Swoop", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        // Attached for this click only, then cleared in menuDidClose — keeping a
        // menu permanently attached would route the click past our action and we
        // would lose the chance to rebuild the items from live state each time.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
        statusItem.button?.highlight(false)
    }

    @objc private func toggleShelf() { panelController.toggle() }
    @objc private func clearAll() { store.removeAll() }
    @objc private func recallLast() {
        guard store.recallLastRemoved() else { return }
        SwoopLog.write("statusitem: recall")
    }
    @objc private func openSettings() { settingsWindowController.open() }

    @objc private func toggleLaunchAtLogin() {
        // Already waiting on the user? Clicking again registers nothing new —
        // take them where the approval actually lives.
        guard LoginItem.state != .awaitingApproval else {
            LoginItem.openSystemSettings()
            return
        }
        // Held for approval, or refused outright: either way the answer lives in System Settings.
        if LoginItem.set(!LoginItem.state.isOn) == .awaitingApproval || LoginItem.lastRefusal != nil {
            LoginItem.openSystemSettings()
        }
    }

    @objc private func quit() {
        SwoopLog.write("app: quit from menu")
        NSApp.terminate(nil)
    }
}

/// Transparent overlay over the status-item button. **Does exactly two things**: catches
/// drops and turns a plain click into opening the menu. The icon, the highlight inversion
/// while the menu is open, and VoiceOver all belong to the system button underneath
/// (moved back there on 2026-08-25; reasons in `StatusItemController.init`).
/// Every layout pass fills the button — the button's bounds are often 0 at init, which left
/// an early version with a 0×0 drop target.
final class StatusItemDropView: NSView {
    weak var owner: StatusItemController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(ShelfPasteboard.acceptedTypes)
        // Accessibility is left entirely to the button underneath: it is a real button with a
        // role, a label, and the right state while the menu is open. Reporting another element
        // from the overlay would only make VoiceOver read two things.
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let superview { frame = superview.bounds }
        window?.registerForDraggedTypes(ShelfPasteboard.acceptedTypes)
    }

    override func layout() {
        super.layout()
        if let superview { frame = superview.bounds }
    }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }

    /// ⌘-drag is the system gesture for rearranging menu bar icons, and that chain relies on
    /// the button's own event tracking. Overriding `mouseDown` without calling super swallows
    /// it whole — v0.7.9 did exactly that, and Swoop's icon became the one menu bar icon that
    /// could not be moved. A ⌘ mouse-down is handed back untouched; everything else opens the
    /// menu as before. The test lives in `mouseDown`, not `hitTest`: in drag and drop ⌘ is the
    /// "force move" modifier, and testing in hitTest would break ⌘-dragging a file onto the
    /// icon entirely (a specified behavior: ⌥ copies, ⌘ moves).
    override func mouseDown(with event: NSEvent) {
        guard !StatusItemGlyph.forwardsToSystem(event.modifierFlags) else {
            super.mouseDown(with: event)
            return
        }
        owner?.statusItemClickedFromDropView()
    }

    override func rightMouseDown(with event: NSEvent) { owner?.statusItemClickedFromDropView() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // No logging here: draggingUpdated forwards to this on every mouse sample,
        // so a single pass over the icon wrote seventeen lines into the log used
        // for drag telemetry. The drop itself is logged, which is the event
        // worth having.
        guard sender.draggingSource == nil, ShelfPasteboard.canAccept(sender.draggingPasteboard) else {
            return []
        }
        owner?.handleDropHover(true)
        owner?.noteIconDropTargeted(true)
        return ShelfPasteboard.acceptOperation(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        owner?.noteIconDropTargeted(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        owner?.noteIconDropTargeted(false)
        owner?.handleDropHover(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        owner?.ingestStatusItemDrop(sender) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        owner?.handleDropHover(false)
    }
}
