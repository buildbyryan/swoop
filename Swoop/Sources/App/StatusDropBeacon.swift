import AppKit

/// Compact pill that grows out of the menu-bar tray. The caret is aimed at the
/// icon even when the pill is clamped to the screen, so it never looks like a
/// stray window.
@MainActor
final class StatusDropBeacon: NSPanel, NSDraggingDestination {
    var onDrop: ((NSDraggingInfo) -> Bool)?

    private let bubble = BeaconBubbleView()
    private let label = NSTextField(labelWithString: "Drop files here")
    private var caretOffset: CGFloat = 0
    /// Bumped by every show and every hide. A hide's fade completes 0.1s later and
    /// parks the panel off-screen; if a show ran in between, that completion is stale
    /// and must not fire — same protection `PanelController` gives its own slide-out.
    ///
    /// Without it: the pointer crosses the sense-zone edge twice inside 100ms (it does
    /// — 60Hz sampling against a hard rectangle), the second crossing re-shows the
    /// plate, then the first hide's completion parks it. `showBeacon` short-circuits
    /// every later frame because the plate is still marked visible and the icon has not
    /// moved, so nothing puts it back for the rest of the drag: the user aims at a plate
    /// that is no longer there. Before 2026-08-17 this raced too, but `show` ran
    /// unconditionally on every frame and healed it within 16ms; both halves of that
    /// safety net were removed the same day, which is what turned a flicker into a
    /// stuck state.
    private var animationGeneration = 0
    private var plateTargeted = false
    private var iconTargeted = false

    private static let bodyHeight: CGFloat = 36
    private static var panelHeight: CGFloat { bodyHeight + BeaconShape.caret }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: Self.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .canJoinAllApplications]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        alphaValue = 0
        registerForDraggedTypes(ShelfPasteboard.acceptedTypes)

        contentView = bubble
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: bubble.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: bubble.leadingAnchor, constant: 14),
        ])
    }

    func show(under iconScreenFrame: NSRect) {
        label.sizeToFit()
        let width = max(148, (label.fittingSize.width + 32).rounded())
        let height = Self.panelHeight
        let screen = NSScreen.screens.first { $0.frame.intersects(iconScreenFrame) } ?? NSScreen.main
        let limit = screen?.frame ?? iconScreenFrame
        var x = (iconScreenFrame.midX - width / 2).rounded()
        x = min(max(x, limit.minX + 8), limit.maxX - width - 8)
        // The caret may only grow out of the straight run of the plate's edge. Any further out
        // and its base rides onto the corner radius, drawing a point with half a side missing —
        // seen 2026-08-25 with a fake icon pinned to the right screen edge (offset 66, while
        // the straight run ends at 57.5). Clamped, a caret at an extreme position no longer
        // points exactly at the icon, but it still points toward that side, which beats a
        // broken shape. In a real menu bar, Control Center and the clock sit to the right of
        // the icon, so this limit is never reached.
        let caretLimit = max(0, width / 2 - BeaconShape.cornerRadius - BeaconShape.caretHalfWidth)
        caretOffset = min(max(iconScreenFrame.midX - (x + width / 2), -caretLimit), caretLimit)
        bubble.caretOffset = caretOffset
        // Caret tip overlaps the icon so the plate is this icon unfolding.
        let y = (iconScreenFrame.minY - height + 3).rounded()
        animationGeneration += 1
        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        // Deliberately NO orderFront here — see `establishSpaceMembership()`.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Call once at launch, when no drag is in flight.
    ///
    /// Lesson from 2026-07-30, paid for with seven discarded hypotheses: a panel of this
    /// exact shape — LSUIElement app, nonactivating, `.statusBar` level — that is
    /// ordered out on every hide has to re-join the user's current Space on every
    /// show. Doing that *during a drag session* fails about a third of the time: the
    /// log says shown, the screen shows nothing. The fix that worked for the shelf was
    /// two-part, and this panel is a bit-for-bit copy of the shelf's window config, so
    /// it gets the same two parts: hide by parking off-screen at alpha 0 (never
    /// `orderOut`), and order front exactly once here, away from any drag.
    func establishSpaceMembership() {
        animationGeneration += 1
        alphaValue = 0
        park()
        orderFrontRegardless()
    }

    func hide() {
        plateTargeted = false
        iconTargeted = false
        bubble.targeted = false
        animationGeneration += 1
        let generation = animationGeneration
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.1
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A show that happened during the fade wins: parking now would drag a
                // plate the user is currently looking at off the screen.
                guard let self, self.animationGeneration == generation else { return }
                // Park, do not order out: staying ordered-in is what keeps the Space
                // membership established at launch from ever being renegotiated.
                self.park()
            }
        }
    }

    /// Fully transparent and beyond the right edge of the main display, so it cannot
    /// be seen, cannot take a drop, and never leaves the window list.
    private func park() {
        guard let screen = NSScreen.mainDisplay() ?? NSScreen.screens.first else { return }
        setFrameOrigin(NSPoint(x: screen.frame.maxX + 40, y: screen.frame.minY))
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil, ShelfPasteboard.canAccept(sender.draggingPasteboard) else { return [] }
        setPlateTargeted(true)
        return ShelfPasteboard.acceptOperation(for: sender)
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    func draggingExited(_ sender: NSDraggingInfo?) { setPlateTargeted(false) }

    func draggingEnded(_ sender: NSDraggingInfo) { setPlateTargeted(false) }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setPlateTargeted(false)
        return onDrop?(sender) ?? false
    }

    /// For probes: the caret's offset from the plate's centerline, and the view carrying the
    /// plate. Both read-only, changing no behavior — the type assertion on `probeGlassView` is
    /// the regression pin for "is this plate still glass", and `probeCaretOffset` pins the
    /// caret never riding onto the corner radius.
    var probeCaretOffset: CGFloat { caretOffset }
    var probeGlassView: NSView { bubble.probeGlassView }

    /// Pointer is over the status-item icon, which also accepts the drop.
    func setIconTargeted(_ on: Bool) {
        iconTargeted = on
        applyTargeted()
    }

    private func setPlateTargeted(_ on: Bool) {
        plateTargeted = on
        applyTargeted()
    }

    private func applyTargeted() {
        // Release zone is the plate or the icon. Only the glass deepens —
        // the menu-bar glyph stays the stable anchor.
        bubble.targeted = plateTargeted || iconTargeted
    }
}

/// The bubble's geometry: a rounded-rectangle plate plus a caret pointing at the menu bar icon.
///
/// Pulled out as the single source of truth after a lesson on 2026-08-16 — a render script had
/// **inlined a copy** of this path and lost the incoming rectangle's origin on the way, so the
/// plate was drawn at the canvas's bottom-left with the caret left in place, and a whole batch
/// of renders was worthless without anyone noticing. Production, renders, and probes all
/// take it from here; no more private copies.
enum BeaconShape {
    static let caret: CGFloat = 7
    static let cornerRadius: CGFloat = 10
    static let caretHalfWidth: CGFloat = 6.5

    static func append(to path: NSBezierPath, in bounds: NSRect, caretOffset: CGFloat) {
        let body = NSRect(x: bounds.minX + 0.5, y: bounds.minY + 0.5,
                          width: bounds.width - 1, height: bounds.height - caret - 0.5)
        let r = cornerRadius
        let mid = bounds.midX + caretOffset
        path.move(to: NSPoint(x: body.minX + r, y: body.minY))
        path.line(to: NSPoint(x: body.maxX - r, y: body.minY))
        path.appendArc(withCenter: NSPoint(x: body.maxX - r, y: body.minY + r),
                       radius: r, startAngle: 270, endAngle: 0, clockwise: false)
        path.line(to: NSPoint(x: body.maxX, y: body.maxY - r))
        path.appendArc(withCenter: NSPoint(x: body.maxX - r, y: body.maxY - r),
                       radius: r, startAngle: 0, endAngle: 90, clockwise: false)
        path.line(to: NSPoint(x: mid + caretHalfWidth, y: body.maxY))
        path.line(to: NSPoint(x: mid, y: bounds.maxY - 0.5))
        path.line(to: NSPoint(x: mid - caretHalfWidth, y: body.maxY))
        path.line(to: NSPoint(x: body.minX + r, y: body.maxY))
        path.appendArc(withCenter: NSPoint(x: body.minX + r, y: body.maxY - r),
                       radius: r, startAngle: 90, endAngle: 180, clockwise: false)
        path.line(to: NSPoint(x: body.minX, y: body.minY + r))
        path.appendArc(withCenter: NSPoint(x: body.minX + r, y: body.minY + r),
                       radius: r, startAngle: 180, endAngle: 270, clockwise: false)
        path.close()
    }

    static func path(in bounds: NSRect, caretOffset: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        append(to: path, in: bounds, caretOffset: caretOffset)
        return path
    }

    /// The same path for the Core Animation side. Converted by hand instead of via
    /// `NSBezierPath.cgPath`: the latter splits appendArc into cubic Béziers on this path —
    /// the shapes still match, but a segment-by-segment copy is easier to verify.
    static func cgPath(in bounds: NSRect, caretOffset: CGFloat) -> CGPath {
        let bezier = path(in: bounds, caretOffset: caretOffset)
        let out = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<bezier.elementCount {
            switch bezier.element(at: index, associatedPoints: &points) {
            case .moveTo: out.move(to: points[0])
            case .lineTo: out.addLine(to: points[0])
            case .curveTo, .cubicCurveTo:
                out.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo:
                out.addQuadCurve(to: points[1], control: points[0])
            case .closePath: out.closeSubpath()
            @unknown default: break
            }
        }
        return out
    }

    /// The full mask `NSVisualEffectView.maskImage` wants. **Not stretchable** (no capInsets) —
    /// the caret's horizontal position follows `caretOffset`, and stretching would drag it to
    /// the wrong place.
    static func maskImage(size: NSSize, caretOffset: CGFloat) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSColor.black.set()
            path(in: rect, caretOffset: caretOffset).fill()
            return true
        }
    }
}

/// The plate. **Real glass**, not a self-drawn color plate.
///
/// From v0.7.9 to v0.8.0 build 35 this was `NSColor(white:alpha: 0.96)` filling a Bézier path
/// directly. Readings from a real screen capture: swapping the background color moved the
/// plate's interior by only 7 per channel (4% of the 176 difference in the backdrop — exactly
/// what alpha 0.96 lets through), which to the eye is a slab of white plastic pressed onto a
/// colored background. A glass surface has to actually let the
/// background through (opaque on glass reads as a grey plastic board); this one did not, it strayed from the
/// "native glass" direction chosen for the design, and it made this plate and the
/// shelf beside it two different materials.
///
/// Both paths now share their source with the shelf (`PanelController.configureContent` has
/// the same branch): real Liquid Glass on macOS 26+, `.popover` frosted glass on earlier
/// systems. The shape comes not from a corner-radius property but from applying the bubble
/// path as a mask — `NSGlassEffectView` only has `cornerRadius` and cannot produce a caret.
/// Masking the glass this way is verified from real captures, not reasoning (see
/// `e2e/verify-beacon-glass.sh`).
private final class BeaconBubbleView: NSView {
    var caretOffset: CGFloat = 0 {
        didSet { guard caretOffset != oldValue else { return }; applyShape() }
    }
    var targeted = false {
        didSet { guard targeted != oldValue else { return }; wash.isHidden = !targeted }
    }

    /// For probes: confirm the plate is carried by a system glass view rather than having
    /// fallen back to a self-drawn fill.
    var probeGlassView: NSView { glass }

    private let glass: NSView = {
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView()
            // The corners belong to the mask; this must be 0 — otherwise the radius clips
            // first and the caret is gone.
            view.cornerRadius = 0
            view.wantsLayer = true
            return view
        }
        let view = NSVisualEffectView()
        // Same material as the shelf (PanelController's fallback branch is .popover too).
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }()

    /// The faint wash for the targeted state. Laid above the glass and below the text, in the
    /// same vocabulary as the shelf's drop wash: a thin veil, not a different fill (never stack
    /// an opaque background layer on top of glass).
    private let wash = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(glass)
        wash.isHidden = true
        addSubview(wash)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        glass.frame = bounds
        wash.frame = bounds
        applyShape()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyShape()
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private var washColor: NSColor {
        isDark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.10)
    }

    private func applyShape() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let cg = BeaconShape.cgPath(in: bounds, caretOffset: caretOffset)

        if let effect = glass as? NSVisualEffectView {
            effect.maskImage = BeaconShape.maskImage(size: bounds.size, caretOffset: caretOffset)
        } else {
            let mask = CAShapeLayer()
            mask.path = cg
            mask.fillColor = NSColor.black.cgColor
            glass.layer?.mask = mask
        }

        let washLayer = CAShapeLayer()
        washLayer.path = cg
        washLayer.fillColor = washColor.cgColor
        wash.layer = washLayer
        wash.wantsLayer = true
    }
}
