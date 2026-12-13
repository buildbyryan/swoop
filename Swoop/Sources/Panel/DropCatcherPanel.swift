import AppKit

/// A strip beside the shelf's open side that also catches drops (2026-09-25). In ten days, 11
/// drops aimed at the shelf were let go 1–42pt left of its edge and fell into the window below;
/// a strip 28pt wide on the baseline screen (45pt on a 1.617 display) would have caught 10 of
/// them, and in 450 recorded drags nothing that was let go there was meant for another app.
///
/// It is its own window, fully transparent, so the shelf's frame — its glass, its size, its
/// drop target — stays exactly as it was (shrinking or reshaping the panel frame is how drops
/// got lost before). It is only ever in place while a file drag has summoned the shelf; the
/// rest of the time it is parked far off screen at alpha 0 and ignores the mouse, so it can
/// never swallow a click.
///
/// Set up exactly like the strip that caught drops in the feasibility test on this macOS: a
/// content view registered for the dragged types, and `ignoresMouseEvents` set to false
/// EXPLICITLY and left that way — at its default, a window with no opaque pixels lets drags fall
/// through to whatever is below. Parked, it is far off every screen at alpha 0, and an alpha-0
/// window fails hit testing, so it cannot take a click there either.
final class DropCatcherPanel: NSPanel {
    /// The shelf this strip belongs to: every drag event is handed to it, so the strip and the
    /// shelf are one target (one highlight, one trackpad tap, one ingest path).
    weak var shelf: ShelfPanel?

    init() {
        super.init(contentRect: Self.parkedFrame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        // Same level and Space behaviour as the shelf (see ShelfPanel.init for why each bit).
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .canJoinAllApplications]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        animationBehavior = .none
        ignoresMouseEvents = false
        contentView = CatcherView(frame: NSRect(origin: .zero, size: Self.parkedFrame.size))
        park()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Far from every screen. Width and height do not matter while parked.
    static let parkedFrame = NSRect(x: -30_000, y: -30_000, width: 1, height: 1)

    private(set) var isDeployed = false
    private var edge: SwoopSettings.DockEdge = .right

    /// Beside the shelf, taking drops.
    func deploy(at frame: NSRect, edge: SwoopSettings.DockEdge) {
        self.edge = edge
        alphaValue = 1
        setFrame(frame, display: false)
        isDeployed = true
    }

    /// Out of the way: far off every screen and at alpha 0.
    func park() {
        alphaValue = 0
        setFrame(Self.parkedFrame, display: false)
        isDeployed = false
    }

    /// Where the strip goes for a shelf frame: against the shelf's open side (left of a
    /// right-docked shelf, above a bottom-docked one), as long as the shelf along that side, and
    /// `thickness` deep. Whole points (a fractional window frame renders strokes blurry).
    static func bandFrame(beside shelf: NSRect, edge: SwoopSettings.DockEdge, thickness: CGFloat) -> NSRect {
        let t = thickness.rounded()
        let r: NSRect
        switch edge {
        case .right:  r = NSRect(x: shelf.minX - t, y: shelf.minY, width: t, height: shelf.height)
        case .bottom: r = NSRect(x: shelf.minX, y: shelf.maxY, width: shelf.width, height: t)
        }
        return NSRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
    }

    /// 28pt on the baseline screen: the 45pt that catches 10 of the 11 near misses measured on
    /// the 1.617 display, scaled back.
    static var thickness: CGFloat { ShelfScale.scaled(28) }

    // MARK: - Dragging: all of it is the shelf's (the content view below calls these)

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        shelf?.surfaceEntered(sender) ?? []
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil, ShelfPasteboard.canAccept(sender.draggingPasteboard) else { return [] }
        return ShelfPasteboard.acceptOperation(for: sender)
    }

    func updateDraggingItemsForDrag(_ sender: NSDraggingInfo?) {
        shelf?.updateDraggingItemsForDrag(sender)
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        shelf?.surfaceExited()
    }

    func draggingEnded(_ sender: NSDraggingInfo) {
        shelf?.surfaceEnded()
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        // How far short of the shelf the drop was, for the usage logs: the shelf is at the
        // band's right edge when docked right, at its bottom edge when docked at the bottom.
        let location = sender.draggingLocation
        let short = Int((edge == .right ? frame.width - location.x : location.y).rounded())
        SwoopLog.write("panel: caught in band short=\(short)pt")
        return shelf?.surfacePerform(sender) ?? false
    }
}

/// The band's content: the view that is registered for drags (as in the feasibility test) and
/// hands every call to the band window.
final class CatcherView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes(ShelfPasteboard.acceptedTypes)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var band: DropCatcherPanel? { window as? DropCatcherPanel }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { band?.draggingEntered(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { band?.draggingUpdated(sender) ?? [] }
    override func updateDraggingItemsForDrag(_ sender: NSDraggingInfo?) { band?.updateDraggingItemsForDrag(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { band?.draggingExited(sender) }
    override func draggingEnded(_ sender: NSDraggingInfo) { band?.draggingEnded(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { band?.performDragOperation(sender) ?? false }
}
