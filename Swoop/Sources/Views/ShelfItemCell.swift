import AppKit
import SwiftUI

/// AppKit cell wrapper: owns everything SwiftUI can't do reliably here —
/// multi-item drag-out via NSDraggingSession, hover tracking in a
/// never-activated app, and the remove button. Visuals are a nested
/// hosting view whose hit-testing is disabled so all mouse events reach us.
struct ShelfItemCell: NSViewRepresentable {
    let entry: ShelfEntry
    let selected: Bool
    let badge: CardBadge
    let onRemove: () -> Void
    let onDragOutCompleted: () -> Void
    /// Re-resolves the entry's bookmarks and returns live URLs (rename resilience).
    let onResolveForDrag: () -> [URL]
    /// A click that never crossed the drag threshold — select for preview.
    /// Modifiers carry the Finder multi-select vocabulary (⌘ toggle / ⇧ range).
    let onSelect: (NSEvent.ModifierFlags) -> Void
    /// Badge-as-button: tap on the count/collapse disc — expand or fold the stack.
    let onBadgeTapped: () -> Void
    /// A plain drag's batch when it is more than this card: the selection when this card is
    /// part of a 2+ selection, the whole shelf when this card is not selected (2026-09-30).
    /// Nil = the single-card path.
    let batchPayload: () -> [(id: UUID, urls: [URL])]?
    /// Every card on the shelf, for the option-held drag (2026-09-07).
    let wholeShelfPayload: () -> [(id: UUID, urls: [URL])]
    let onMultiDragCompleted: ([UUID]) -> Void
    let onTrashCompleted: ([UUID]) -> Void
    let onToggleLock: () -> Void
    let onReveal: (Int) -> Void
    /// Card proportions for the edge this shelf is docked to. Last, and with a
    /// default, so every existing call site keeps compiling and keeps the card
    /// it already had.
    var metrics: ItemCardView.CardMetrics = .upright

    func makeNSView(context: Context) -> ShelfItemNSView {
        let view = ShelfItemNSView(entry: entry, metrics: metrics)
        apply(to: view)
        return view
    }

    func updateNSView(_ view: ShelfItemNSView, context: Context) {
        view.entry = entry
        apply(to: view)
    }

    private func apply(to view: ShelfItemNSView) {
        view.onRemove = onRemove
        view.onDragOutCompleted = onDragOutCompleted
        view.onResolveForDrag = onResolveForDrag
        view.onSelect = onSelect
        view.onBadgeTapped = onBadgeTapped
        view.batchPayload = batchPayload
        view.wholeShelfPayload = wholeShelfPayload
        view.onMultiDragCompleted = onMultiDragCompleted
        view.onTrashCompleted = onTrashCompleted
        view.onToggleLock = onToggleLock
        view.onReveal = onReveal
        view.isSelected = selected
        view.badge = badge
        view.metrics = metrics
    }
}

/// Weak lookup from entry id to its live card view — the QuickLook zoom
/// animation needs the card's screen frame and thumbnail. Weak boxes auto-nil,
/// so no unregistration is needed; stale keys are pruned opportunistically.
@MainActor
enum CardViewRegistry {
    private struct WeakBox { weak var view: ShelfItemNSView? }
    private static var boxes: [UUID: WeakBox] = [:]

    static func register(_ view: ShelfItemNSView, for id: UUID) {
        boxes = boxes.filter { $0.value.view != nil }
        boxes[id] = WeakBox(view: view)
    }

    static func view(for id: UUID) -> ShelfItemNSView? { boxes[id]?.view }
    static var all: [ShelfItemNSView] { boxes.values.compactMap(\.view) }
}

/// Whether any mouse button is down right now, asked of the window server — so it is true
/// for the whole of a drag-and-drop session, whichever app started it. Hover feedback on a
/// card must not answer a pointer that is dragging something.
enum PointerButtons {
    #if DEBUG
    nonisolated(unsafe) static var probeOverride: Bool?
    /// Stands in for the pointer's screen position (a probe cannot move the mouse).
    nonisolated(unsafe) static var probeLocation: NSPoint?
    #endif
    static var anyDown: Bool {
        #if DEBUG
        if let probeOverride { return probeOverride }
        #endif
        return NSEvent.pressedMouseButtons != 0
    }

    /// Where the pointer is, in screen coordinates.
    static var location: NSPoint {
        #if DEBUG
        if let probeLocation { return probeLocation }
        #endif
        return NSEvent.mouseLocation
    }

    /// Whether the pointer is really over `view` right now. Hover code asks this on every
    /// enter/exit instead of trusting the event (the card's lesson of 2026-09-07).
    static func isOver(_ view: NSView) -> Bool {
        guard let window = view.window else { return false }
        let local = view.convert(window.convertPoint(fromScreen: location), from: nil)
        return view.bounds.contains(local)
    }
}

final class ShelfItemNSView: NSView, NSDraggingSource {
    var entry: ShelfEntry {
        didSet {
            if entry != oldValue {
                CardViewRegistry.register(self, for: entry.id)
                refreshCard()
                prefetchDragThumbnails()
                toolTip = entry.title
            }
        }
    }
    var onRemove: (() -> Void)?
    var onDragOutCompleted: (() -> Void)?
    var onResolveForDrag: (() -> [URL])?
    var onSelect: ((NSEvent.ModifierFlags) -> Void)?
    var onBadgeTapped: (() -> Void)?
    var batchPayload: (() -> [(id: UUID, urls: [URL])]?)?
    var wholeShelfPayload: (() -> [(id: UUID, urls: [URL])])?
    var onMultiDragCompleted: (([UUID]) -> Void)?
    var onTrashCompleted: (([UUID]) -> Void)?
    var onToggleLock: (() -> Void)?
    var onReveal: ((Int) -> Void)?
    var isSelected = false {
        didSet { if isSelected != oldValue { refreshCard() } }
    }
    var badge: CardBadge = .none {
        didSet { if badge != oldValue { refreshCard() } }
    }

    /// Whole-card frame in screen coordinates — where the QuickLook zoom grows from.
    var screenFrame: NSRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(bounds, to: nil))
    }

    /// The prefetched QuickLook thumbnail (drag flyover cache), icon fallback.
    func previewThumbnail(for url: URL) -> NSImage? {
        dragThumbnails[url] ?? NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Real QuickLook thumbnails for the drag flyover — grabbing a card must show
    /// the actual file from the first pixel, not a generic type icon (found in hand testing).
    private var dragThumbnails: [URL: NSImage] = [:]
    /// URLs the active drag session was built from (bookmark-fresh at grab time) —
    /// the Trash path must delete exactly what was dragged, not a stale copy.
    private var activeDragURLs: [URL] = []
    /// Entries riding the active session WITH their urls: just this card, or the
    /// whole multi-selection. Entry granularity matters — the Trash path settles
    /// per entry, so one un-trashable file strands only ITS card, not the batch
    /// (a flattened list left trashed files' cards aboard as zombies).
    private var activeDragBatch: [(id: UUID, urls: [URL])] = []

    private var hosting: PassthroughHostingView<ItemCardView>!
    private let removeButton = FirstMouseButton()
    private let lockButton = FirstMouseButton()
    private var mouseDownEvent: NSEvent?
    /// What the card shows (✕, the hover wash). Derived — never set from a tracking
    /// event directly — see `refreshHover`.
    private var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            #if DEBUG
            Self.probeHoverFlips += 1
            #endif
            refreshCard()
            refreshLockButton()
        }
    }
    #if DEBUG
    /// Probe seam: pretend the pointer is at this screen point, so the rules below can be
    /// asserted without moving the real one.
    nonisolated(unsafe) static var probePointerLocation: NSPoint?
    /// How many times any card's hover state has actually flipped. This is the flicker meter:
    /// tracking events that do not correspond to the pointer moving must not move it.
    nonisolated(unsafe) static var probeHoverFlips = 0
    /// How many tracking areas have been created, ever. One per card is the whole budget.
    nonisolated(unsafe) static var probeTrackingAreasBuilt = 0
    #endif

    /// Whether the pointer is really over this card, asked of the window server rather than
    /// inferred from the last enter/exit event (2026-09-07).
    ///
    /// Tracking events arrive for reasons that have nothing to do with the pointer moving.
    /// Two of them have now cost a bug each: AppKit delivers enters throughout a drag-and-drop
    /// session (the ✕ lit up on every card a drag passed over), and it re-delivers exit/enter
    /// whenever the tracking area is rebuilt under a resting pointer — which used to be every
    /// single layout pass, measured at 153 rebuilds during one card's landing, and looked like
    /// the ✕ flickering on and off for as long as the animation ran. Geometry cannot flicker:
    /// with a pointer that has not moved, the answer is the same every time it is asked.
    private var pointerIsOverCard: Bool {
        // No `window.isVisible` check: a window that has just been ordered in has not answered
        // yes yet, and a hidden shelf is parked off-screen (it is never ordered out — see
        // PanelController.hide), so the geometry below already says no for it.
        guard let window else { return false }
        #if DEBUG
        let screenPoint = Self.probePointerLocation ?? NSEvent.mouseLocation
        #else
        let screenPoint = NSEvent.mouseLocation
        #endif
        return bounds.contains(convert(window.convertPoint(fromScreen: screenPoint), from: nil))
    }

    /// Hover needs a real hover: the pointer genuinely over the card, no button down (a drag
    /// is not a hover), and — once a drag has entered the shelf — one real mouse move since
    /// (`hoverFrozen`). Tracking events only prompt the question; they never answer it.
    private func refreshHover() {
        hovered = pointerIsOverCard && !Self.hoverFrozen && !PointerButtons.anyDown
        // Assigned every time, not from `hovered`'s `didSet`: an observer that only fires on a
        // change can never repair a disagreement, and the render seam below sets this button by
        // hand. One of them getting out of step used to be permanent.
        removeButton.isHidden = !hovered
    }

    /// Frozen from the moment a drag enters the shelf until the pointer really moves again
    /// with the button up. The move is watched the way DragMonitor watches drags — a global
    /// and a local monitor — because this window belongs to an app that is never active and
    /// a tracking area's own mouse-moved delivery is not something to bet ✕ on.
    private static var hoverFrozen = false
    private static var moveMonitors: [Any] = []

    static func freezeHover() {
        hoverFrozen = true
        guard moveMonitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { _ in
            MainActor.assumeIsolated { thawIfButtonUp() }
        }) { moveMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { event in
            MainActor.assumeIsolated { thawIfButtonUp() }
            return event
        }) { moveMonitors.append(m) }
    }

    private static func thawIfButtonUp() {
        guard !PointerButtons.anyDown else { return }
        thawHover()
    }

    /// The pointer moved for real: show the hover on whichever card it rests on.
    static func thawHover() {
        hoverFrozen = false
        moveMonitors.forEach(NSEvent.removeMonitor)
        moveMonitors.removeAll()
        CardViewRegistry.all.forEach { $0.refreshHover() }
    }

    /// Card proportions for the docked edge. Stored here because the card is
    /// rebuilt from the AppKit side (`refreshCard`), which cannot see the
    /// SwiftUI struct's properties.
    var metrics: ItemCardView.CardMetrics = .upright {
        didSet { if metrics != oldValue { refreshCard() } }
    }

    init(entry: ShelfEntry, metrics: ItemCardView.CardMetrics = .upright) {
        self.metrics = metrics
        self.entry = entry
        super.init(frame: .zero)
        CardViewRegistry.register(self, for: entry.id)

        // The full name on hover. At 124pt of content width the label truncates
        // in the middle, and a wide-glyph name loses its entire subject — the CJK
        // equivalents of "Long example name, first topic 0805.docx" and "Long example name,
        // second topic 0805.docx" become the same few characters (2026-08-05). Set on the
        // AppKit view, not via SwiftUI `.help`: the hosting view passes every hit
        // test through, so a SwiftUI tooltip has nothing to attach to.
        toolTip = entry.title

        hosting = PassthroughHostingView(rootView: ItemCardView(entry: entry, hovered: false, metrics: metrics))
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)

        // Photo-badge style: white disc, dark ✕, soft shadow — floats over the card corner.
        removeButton.isBordered = false
        removeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove")?
            .withSymbolConfiguration(.init(pointSize: ShelfScale.scaledFont(9), weight: .bold))
        removeButton.contentTintColor = .black.withAlphaComponent(0.75)
        removeButton.wantsLayer = true
        removeButton.layer?.backgroundColor = ItemCardView.CardChrome.discFill.cgColor
        // Half the disc, like the lock's. This was a literal 9 (an 18pt disc) from
        // 2026-08-05 until 2026-09-05, written before the shelf scaled with the screen:
        // on the 1.6× external display the disc was 29pt with a 9pt corner — a rounded
        // square next to the lock's true circle (probe6 now pins it).
        removeButton.layer?.cornerRadius = ItemCardView.CardChrome.controlSize / 2
        // Same border as the lock. Only the lock used to have it, ✕ did not — two controls
        // of the same family, one ringed and one not — and a ✕ over a light thumbnail lost
        // its white disc into the image (found 2026-08-16).
        removeButton.layer?.borderWidth = ItemCardView.CardChrome.discBorderWidth
        removeButton.layer?.borderColor = ItemCardView.CardChrome.discBorder.cgColor
        removeButton.shadow = FirstMouseButton.discShadow(alpha: FirstMouseButton.restingShadowAlpha)
        removeButton.target = self
        removeButton.action = #selector(removeTapped)
        removeButton.isHidden = true
        addSubview(removeButton)

        lockButton.isBordered = false
        lockButton.imagePosition = .imageOnly
        lockButton.wantsLayer = true
        lockButton.layer?.backgroundColor = ItemCardView.CardChrome.discFill.cgColor
        lockButton.layer?.cornerRadius = ItemCardView.CardChrome.controlSize / 2
        lockButton.layer?.borderWidth = ItemCardView.CardChrome.discBorderWidth
        lockButton.layer?.borderColor = ItemCardView.CardChrome.discBorder.cgColor
        lockButton.shadow = FirstMouseButton.discShadow(alpha: FirstMouseButton.restingShadowAlpha)
        lockButton.target = self
        lockButton.action = #selector(lockTapped)
        addSubview(lockButton)
        refreshLockButton()

        prefetchDragThumbnails()

        #if DEBUG
        // Render seam (2026-08-05). The ✕ only exists while the pointer is over
        // the card, and an off-screen render has no pointer — which is the real
        // reason it never showed up in the screenshots, NOT "cacheDisplay cannot
        // draw an NSButton" (it can; the earlier shots simply rendered the
        // SwiftUI ItemCardView on its own and skipped this AppKit layer).
        // Without this seam the ✕ cannot be checked in a render at all.
        if ProcessInfo.processInfo.environment["SWOOP_FORCE_HOVER"] != nil {
            // Assigning inside an initializer does NOT fire didSet, so the two
            // things the observer would have done are done by hand here. Setting
            // `hovered` alone renders a shot with no ✕ in it that still looks
            // plausible — which is exactly how this seam silently produced a
            // wrong answer on its first run.
            hovered = true
            removeButton.isHidden = false
            refreshLockButton()
            // A second seam lifts the discs themselves (the pointer resting ON ✕ or the lock).
            if ProcessInfo.processInfo.environment["SWOOP_FORCE_CONTROL_HOVER"] != nil {
                removeButton.setLifted(true)
                lockButton.setLifted(true)
            }
            refreshCard()
        }
        #endif
    }

    private func prefetchDragThumbnails() {
        for url in entry.urls.prefix(8) where dragThumbnails[url] == nil {
            Task { [weak self] in
                guard let image = await ThumbnailLoader.thumbnail(for: url, side: 128) else { return }
                self?.dragThumbnails[url] = image
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        hosting.frame = bounds
        removeButton.frame = ItemCardView.CardChrome.removeFrame(in: bounds)
        lockButton.frame = ItemCardView.CardChrome.lockFrame(in: bounds, metrics: metrics)
        applyScaledChrome()
    }

    /// The last scale factor the ✕ glyph was built for. 0 means "never built".
    private var glyphScale: CGFloat = 0

    /// Chrome that AppKit STORES rather than recomputes, and whose value comes from
    /// `ShelfScale`: the two discs' corner radius and the ✕ glyph's point size.
    ///
    /// Both were written once, in `init` — which runs before any screen has been adopted, so
    /// they froze at the 1.0 tier while every drawn size followed the factor. Two visible
    /// consequences on a display that scales up: the discs grew to 29pt and kept a 9pt corner,
    /// i.e. a rounded square beside the lock's true circle (the same defect fixed on
    /// 2026-09-05, walking back in through another door), and the ✕ glyph stayed at the base
    /// size while the lock's grew — the lock's is set in `refreshLockButton()`, which runs
    /// again on every refresh, and ✕ had no equivalent. Same root cause as the panel's glass
    /// corner (`PanelController.syncGlassCorner`), found in the same pass.
    ///
    /// The corner is re-applied unconditionally (one assignment). The glyph is rebuilt only
    /// when the factor actually moved: `layout()` runs on every frame of a landing animation
    /// — 153 times in 0.45s, measured 2026-09-06 — and building an `NSImage` that often, for
    /// a number that changes when a display is plugged in, would be absurd.
    private func applyScaledChrome() {
        removeButton.layer?.cornerRadius = ItemCardView.CardChrome.controlSize / 2
        lockButton.layer?.cornerRadius = ItemCardView.CardChrome.controlSize / 2
        guard glyphScale != ShelfScale.current else { return }
        glyphScale = ShelfScale.current
        removeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove")?
            .withSymbolConfiguration(.init(pointSize: ShelfScale.scaledFont(9), weight: .bold))
        refreshLockButton()
    }

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Built once and kept. `.inVisibleRect` makes the area follow the view's visible rect
        // by itself, so a card that moves — and these move constantly: a landing card slides
        // 56pt, and every card on the shelf travels while the panel grows to fit a new one —
        // never needs it rebuilt. Rebuilding it on every layout pass (153 times during one
        // landing, measured 2026-09-07) makes AppKit re-deliver exit/enter under a pointer
        // that has not moved, which is what the ✕ flickering was.
        // `.activeAlways`: the app never becomes active, so activeInKeyWindow would never fire.
        // `.mouseMoved`: asks for mouse-moved events while the pointer is over a card, so the
        // hover thaw also hears a move that happens entirely inside the shelf.
        if let hoverArea, trackingAreas.contains(hoverArea) { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
        #if DEBUG
        Self.probeTrackingAreasBuilt += 1
        #endif
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { refreshHover() }
    override func mouseExited(with event: NSEvent) { refreshHover() }
    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }

    /// The badge disc's frame (top-right of the thumbnail zone), grown by a few
    /// points of grace — a 26pt target at the card corner deserves fat-finger room.
    private var badgeHitRect: NSRect {
        let size = CardBadge.diameter
        let cardPad = ItemCardView.CardChrome.cardPad
        return NSRect(
            x: bounds.width - cardPad - CardBadge.inset - size,
            y: bounds.height - cardPad - CardBadge.inset - size,
            width: size, height: size
        ).insetBy(dx: -5, dy: -5)
    }

    override func mouseUp(with event: NSEvent) {
        // Still armed at mouse-up = the pointer never crossed the drag threshold:
        // that's a click, i.e. selection for preview. Drags disarm in mouseDragged.
        // The explicit log separates real clicks from any phantom selection path
        // (cards were reported lighting up right after a drop — diagnosis aid).
        if let downEvent = mouseDownEvent {
            let down = convert(downEvent.locationInWindow, from: nil)
            let up = convert(event.locationInWindow, from: nil)
            // Badge-as-button: a click landing on the disc expands/collapses instead of
            // selecting — the badge is the stack's one visible control. First
            // click ONLY: a double-click's second hit on the same spot would
            // instantly undo the expand (the disc flips to .collapse in place) —
            // net effect "the panel flickered and nothing happened".
            // The second click falls through below and selects the first member.
            if badge != .none, event.clickCount == 1, badgeHitRect.contains(up), badgeHitRect.contains(down) {
                SwoopLog.write("item: badge clicked \"\(entry.title)\"")
                onBadgeTapped?()
                mouseDownEvent = nil
                return
            }
            // Hidden shortcut: double-click anywhere on a stack card = expand.
            // NOT on the badge: after a collapse-badge click merges the group,
            // this cell becomes the stack again — the double-click's second hit
            // on the disc would instantly re-expand what the first just folded
            // (2026-07-21).
            if event.clickCount == 2, entry.isStack, !badgeHitRect.contains(up) {
                SwoopLog.write("item: stack double-clicked \"\(entry.title)\"")
                onBadgeTapped?()
                mouseDownEvent = nil
                return
            }
            // moved= separates a still click from a fumbled sub-4pt drag-out (both
            // select, Finder-alike, but the log must tell them apart — diagnosis
            // for "the card lit up by itself" reports).
            let moved = hypot(up.x - down.x, up.y - down.y)
            SwoopLog.write("item: card clicked (moved=\(String(format: "%.1f", moved))pt clicks=\(event.clickCount)) \"\(entry.title)\"")
            onSelect?(event.modifierFlags)
        }
        mouseDownEvent = nil
    }

    /// Right-click: Show in Finder on every card; stacks also keep the
    /// expand/collapse fallback. Member names that collide get a parent folder.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if entry.files.count == 1 {
            let item = NSMenuItem(title: "Show in Finder", action: #selector(revealSingle), keyEquivalent: "")
            item.target = self
            item.isEnabled = FileManager.default.fileExists(atPath: entry.files[0].url.path)
            menu.addItem(item)
        } else {
            let parent = NSMenuItem(title: "Show in Finder", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (index, file) in entry.files.enumerated() {
                let item = NSMenuItem(
                    title: revealLabel(for: file, among: entry.files),
                    action: #selector(revealMember(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = index
                item.isEnabled = FileManager.default.fileExists(atPath: file.url.path)
                sub.addItem(item)
            }
            parent.submenu = sub
            menu.addItem(parent)
        }
        // The only way to lock an unlocked card: its disc is hidden until it is
        // locked, so this is the entry point, not a fallback.
        menu.addItem(.separator())
        let lockItem = NSMenuItem(title: entry.lockState == .locked ? "Unlock" : "Lock",
                                  action: #selector(lockTapped), keyEquivalent: "")
        lockItem.target = self
        menu.addItem(lockItem)

        if badge != .none {
            menu.addItem(.separator())
            let title = entry.isStack ? "Expand Stack" : "Collapse Stack"
            let item = NSMenuItem(title: title, action: #selector(badgeMenuTapped), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    private func revealLabel(for file: ShelfFile, among files: [ShelfFile]) -> String {
        let name = file.url.lastPathComponent
        let collisions = files.filter { $0.url.lastPathComponent == name }.count
        if collisions <= 1 { return name }
        return "\(file.url.deletingLastPathComponent().lastPathComponent)/\(name)"
    }

    @objc private func badgeMenuTapped() {
        SwoopLog.write("item: stack menu used \"\(entry.title)\"")
        onBadgeTapped?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downEvent = mouseDownEvent else { return }
        let current = convert(event.locationInWindow, from: nil)
        let start = convert(downEvent.locationInWindow, from: nil)
        // A press starting ON the badge is almost certainly a tap: trackpad taps
        // carry 5–8pt of jitter, and the plain 4pt threshold would silently turn
        // "expand" into "drag the whole stack away". The badge press
        // keeps click semantics until the pointer clearly commits to a drag.
        let threshold: CGFloat = (badge != .none && badgeHitRect.contains(start)) ? 14 : 4
        guard hypot(current.x - start.x, current.y - start.y) > threshold else { return }
        mouseDownEvent = nil
        beginDragOut(with: downEvent)
    }

    // MARK: - Drag out (single item or whole stack in one session)

    private func beginDragOut(with event: NSEvent) {
        // Option held at mouse-down takes the WHOLE shelf, whichever card was grabbed
        // (2026-09-07). The same key also means "force copy" in the Finder, and the modifier-key rule (⌥ copies, ⌘ moves) hands that
        // job to the system — but the two are read at different moments: this reads the key
        // once, off the mouse-down event, while the copy/move decision is the system's and is
        // taken continuously until the drop. Holding option from start to finish therefore
        // gets the whole shelf AND a copy; the one combination it costs is "whole shelf, force
        // move", which needs option down, released, then command before letting go. Decided
        // 2026-09-07 after the alternatives (shift instead, or a 0.4s press) were rendered and
        // compared.
        beginDragOut(with: event, batch: chosenBatch(optionHeld: event.modifierFlags.contains(.option)))
    }

    /// Which payload a drag-out carries. Split out so the probe can drive the real decision
    /// without starting a drag session on the user's screen.
    private func chosenBatch(optionHeld: Bool) -> [(id: UUID, urls: [URL])]? {
        // The whole-shelf payload resolves every card's bookmark, about a millisecond each, so
        // it is built only on the path that uses it: here for ⌥, in `batchPayload` for a plain
        // drag of an unselected card (it used to be built first and thrown away on every plain
        // drag — and a ⌘A drag then resolved the shelf twice).
        if optionHeld {
            let whole = wholeShelfPayload?() ?? []
            if Self.takesWholeShelf(optionHeld: true, shelfCount: whole.count) {
                SwoopLog.write("dragout: option held — whole shelf (\(whole.count) entries)")
                return whole
            }
        }
        return batchPayload?()
    }

    /// A one-card shelf has nothing extra to take, so option changes nothing there and the
    /// plain single-card path runs (it also keeps the log honest).
    static func takesWholeShelf(optionHeld: Bool, shelfCount: Int) -> Bool {
        optionHeld && shelfCount > 1
    }

    #if DEBUG
    /// How many entries a drag-out would carry, without starting one.
    func probeBatchCount(optionHeld: Bool) -> Int { chosenBatch(optionHeld: optionHeld)?.count ?? 0 }
    #endif

    private func beginDragOut(with event: NSEvent, batch: [(id: UUID, urls: [URL])]?) {
        let location = convert(event.locationInWindow, from: nil)
        // Batch drag-out: the selection, or the whole shelf when an unselected card was
        // grabbed (2026-09-30), leaves in one session. Thumbnails for the other cards come
        // from their live cell via the registry.
        if let batch, batch.count > 1 {
            activeDragBatch = batch
            activeDragURLs = batch.flatMap(\.urls)
            // Own card first: migrate cached thumbnails across a rename (index-
            // stable, the same thumbnail-migration lesson as the single path) — without this a
            // renamed-aboard file flies out as a generic type icon in multi drags.
            if let mine = batch.first(where: { $0.id == entry.id }) {
                for (index, url) in mine.urls.enumerated() where dragThumbnails[url] == nil {
                    guard index < entry.urls.count,
                          let cached = dragThumbnails[entry.urls[index]] else { continue }
                    dragThumbnails[url] = cached
                }
            }
            for (entryID, urls) in batch where entryID != entry.id {
                guard let peer = CardViewRegistry.view(for: entryID) else { continue }
                for url in urls where dragThumbnails[url] == nil {
                    dragThumbnails[url] = peer.previewThumbnail(for: url)
                }
            }
            SwoopLog.write("dragout: multi-select batch \(batch.count) entries \(activeDragURLs.count) file(s)")
            beginDraggingSession(at: location, with: event)
            return
        }
        // Bookmark-fresh URLs: if the file was renamed/moved while aboard, deliver
        // the live location, not a dead path.
        let resolved = onResolveForDrag?() ?? []
        activeDragURLs = resolved.isEmpty ? entry.urls : resolved
        activeDragBatch = [(entry.id, activeDragURLs)]
        // A refreshed (renamed/moved) URL still points at the same bytes — migrate
        // the cached thumbnail to the new key (file order is index-stable across the
        // refresh), or the flyover regresses to a generic type icon.
        for (index, url) in activeDragURLs.enumerated() where dragThumbnails[url] == nil {
            guard index < entry.urls.count, let cached = dragThumbnails[entry.urls[index]] else { continue }
            dragThumbnails[url] = cached
        }
        beginDraggingSession(at: location, with: event)
    }

    private func beginDraggingSession(at location: NSPoint, with event: NSEvent) {
        // Link cards leave with a dual identity (file-url + public.url) so
        // browsers open the page instead of rendering plist XML; everything
        // else — including any stack that mixes in a non-webloc file — keeps
        // the plain NSURL writers, byte-for-byte today's behavior.
        // dual= counts dual-identity WRITERS, not webloc files: a mixed or
        // degraded stack deliberately logs dual=0 (diagnosis: that's the
        // all-or-nothing gate, not a detection failure).
        let writers = SnippetDrops.dragOutWriters(for: activeDragURLs)
        let dualCount = writers.filter { $0 is NSPasteboardItem }.count
        let items = activeDragURLs.enumerated().map { index, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: writers[index])
            let image = dragThumbnails[url] ?? (NSWorkspace.shared.icon(forFile: url.path).copy() as! NSImage)
            // Aspect-correct flyover, capped at 64pt on the long side
            let maxSide: CGFloat = 64
            let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
            let width = ratio >= 1 ? maxSide : maxSide * ratio
            let height = ratio >= 1 ? maxSide / ratio : maxSide
            let cascade = CGFloat(min(index, 4))
            item.setDraggingFrame(
                NSRect(x: location.x - width / 2 + cascade * 3, y: location.y - height / 2 - cascade * 3, width: width, height: height),
                contents: image
            )
            return item
        }
        SwoopLog.write("dragout: begin \(activeDragURLs.count) item(s) dual=\(dualCount) \"\(entry.title)\"")
        DragOutState.active = true
        beginDraggingSession(with: items, event: event, source: self)
    }

    /// Offer the full Finder-consistent mask; the destination and modifier keys
    /// (⌥ copy / ⌘ move) decide the actual operation, exactly like dragging in Finder.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .generic, .link, .delete] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        DragOutState.active = false
        SwoopLog.write("dragout: ended operation=\(operation.rawValue)")
        if operation.contains(.delete) {
            // NSDraggingSource contract: when the Trash reports .delete, the SOURCE
            // performs the deletion (the Dock never touches third-party file URLs).
            // trashItem works here via the read-write extension granted at drag-in.
            // Settlement is PER ENTRY: a card whose files all reached the Trash
            // leaves the shelf; a card with any failure stays aboard whole
            // (single-entry semantics unchanged — batch of 1 behaves as before).
            let batch = activeDragBatch.isEmpty ? [(entry.id, entry.urls)] : activeDragBatch
            var fullyTrashed: [UUID] = []
            for (entryID, urls) in batch {
                var entryTrashed = true
                for url in urls {
                    do {
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                        SwoopLog.write("dragout: trashed \(url.lastPathComponent)")
                    } catch {
                        entryTrashed = false
                        SwoopLog.write("dragout: trash FAILED \(url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                if entryTrashed { fullyTrashed.append(entryID) }
            }
            if fullyTrashed.count == batch.count {
                onTrashCompleted?(batch.map(\.id))
            } else if !fullyTrashed.isEmpty {
                SwoopLog.write("dragout: partial trash, \(batch.count - fullyTrashed.count) entr(y/ies) stay aboard")
                onTrashCompleted?(fullyTrashed)
            }
            return
        }
        guard !operation.isEmpty else { return }
        completeDragOut()
    }

    /// A batch session removes every entry that rode along; a plain session keeps
    /// today's single-entry path byte-for-byte.
    private func completeDragOut() {
        if activeDragBatch.count > 1 {
            onMultiDragCompleted?(activeDragBatch.map(\.id))
        } else {
            onDragOutCompleted?()
        }
    }

    @objc private func removeTapped() {
        SwoopLog.write("item: remove button clicked \"\(entry.title)\"")
        onRemove?()
    }

    @objc private func lockTapped() {
        SwoopLog.write("item: lock toggled \"\(entry.title)\" was=\(entry.lockState)")
        onToggleLock?()
    }

    @objc private func revealSingle() { onReveal?(0) }

    @objc private func revealMember(_ sender: NSMenuItem) { onReveal?(sender.tag) }

    #if DEBUG
    /// The lock's disc and the ✕'s must look identical (only the glyph in the middle
    /// differs). Probes compare these two sets value by value.
    var probeDiscBorderWidths: (remove: CGFloat, lock: CGFloat) {
        (removeButton.layer?.borderWidth ?? -1, lockButton.layer?.borderWidth ?? -1)
    }
    var probeDiscBorderColors: (remove: CGColor?, lock: CGColor?) {
        (removeButton.layer?.borderColor, lockButton.layer?.borderColor)
    }
    var probeDiscFills: (remove: CGColor?, lock: CGColor?) {
        (removeButton.layer?.backgroundColor, lockButton.layer?.backgroundColor)
    }

    var probeLockFrame: NSRect { lockButton.frame }
    /// Whether the lock is actually on screen. The geometry assertions elsewhere all
    /// pass while it is hidden, so the rule that decides WHEN it shows — locked only,
    /// never on hover alone (decided 2026-08-16) — needs its own reader.
    var probeLockVisible: Bool { !lockButton.isHidden }
    /// Whether ✕ is on screen — the hover rule's one visible outcome.
    var probeRemoveVisible: Bool { !removeButton.isHidden }
    /// How many mouse-move monitors the hover freeze currently holds (0 or 2).
    static var probeMoveMonitorCount: Int { moveMonitors.count }
    /// The two discs themselves, for the hover-lift assertions.
    var probeControls: (remove: FirstMouseButton, lock: FirstMouseButton) { (removeButton, lockButton) }
    /// Which entry this cell shows, so a probe can tell cards apart in a rendered shelf.
    var probeEntryTitle: String { entry.title }
    #endif

    private func refreshLockButton() {
        let state = entry.lockState
        // Only a locked card carries a lock (decided 2026-08-16). It used to appear on
        // hover for every card, where an open-padlock said "this one is not locked" —
        // which is the default for every file and therefore no information, while
        // costing a second 18pt disc next to ✕ on every hover. Now a lock on screen
        // always means this card is being kept. Locking an unlocked card moves to the
        // right-click menu, next to Show in Finder.
        lockButton.isHidden = state == .unlocked
        let symbol: String
        switch state {
        case .unlocked: symbol = "lock.open"
        case .mixed: symbol = "lock"
        case .locked: symbol = "lock.fill"
        }
        let label = state == .locked ? "Unlock" : "Lock"
        lockButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: ShelfScale.scaledFont(9), weight: .bold))
        lockButton.contentTintColor = lockTint(for: state)
        lockButton.layer?.backgroundColor = ItemCardView.CardChrome.discFill.cgColor
    }

    /// Same rule as the footer's lock-all (`ShelfContentView.lockAllTint`): colour
    /// says what the next click does, not how much is locked. Unlocked and mixed
    /// both mean "clicking locks the whole card", so they share the quiet tint;
    /// only fully-locked is accent. The glyph on this button sits on a white disc
    /// in both appearances, so the quiet tint is dark ink rather than `.secondary`
    /// — that is why this is not literally the same value as the footer's.
    /// The tint rule lives in `CardChrome.LockTint`; card and footer take it from the same place.
    private func lockTint(for state: ShelfEntry.LockState) -> NSColor {
        ItemCardView.CardChrome.LockTint.onDisc(locked: state == .locked)
    }

    private func refreshCard() {
        hosting.rootView = ItemCardView(entry: entry, hovered: hovered, selected: isSelected, badge: badge, metrics: metrics)
        refreshLockButton()
    }
}

/// Renders SwiftUI visuals but never claims mouse events — the parent cell handles them.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The two chrome discs on a card (✕ and lock) share this button.
///
/// First-mouse, because a click in a non-activating panel must land without waiting for an
/// activation that never comes. And a hover lift — 1.1× with a deeper shadow over 0.12 s —
/// the same answer the stack count badge gives the pointer, so the three discs a card can
/// carry all react alike (until 2026-09-05 only the badge did, and the lock, which stays on
/// screen once a card is locked, gave no sign of being a button at all).
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static let liftScale: CGFloat = 1.1
    static let restingShadowAlpha: CGFloat = 0.3
    static let liftedShadowAlpha: CGFloat = 0.45

    private var hoverArea: NSTrackingArea?
    private(set) var isLifted = false
    #if DEBUG
    /// Probe seam: how many tracking areas this button has ever created.
    private(set) var trackingAreasCreated = 0
    #endif

    /// Built once and left in place, like the card's own (2026-09-07): the disc rides on a card
    /// that moves every frame while it lands or while the shelf grows, and AppKit calls this on
    /// every one of those layouts. Rebuilding the area each time made AppKit re-send enter/exit
    /// with the pointer standing still — the ✕ flicker; this disc still had that pattern.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        #if DEBUG
        trackingAreasCreated += 1
        #endif
    }

    /// Same rule as the card's ✕: a pointer that is dragging something is not hovering, and
    /// the answer is where the pointer really is, not which event arrived.
    override func mouseEntered(with event: NSEvent) { refreshLift() }
    override func mouseExited(with event: NSEvent) { refreshLift() }
    private func refreshLift() {
        setLifted(PointerButtons.isOver(self) && !PointerButtons.anyDown)
    }
    /// The disc vanishes with the card hover (✕) or on unlock; a lift must not survive that.
    override func viewDidHide() { super.viewDidHide(); setLifted(false) }

    func setLifted(_ lifted: Bool) {
        guard lifted != isLifted else { return }
        isLifted = lifted
        wantsLayer = true
        guard let layer else { return }
        // The backing layer's anchor is the frame origin, so scale about the centre by hand.
        let half = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(half.x, half.y, 0)
        let scale = lifted ? Self.liftScale : 1
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -half.x, -half.y, 0)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            layer.transform = transform
        }
        shadow = Self.discShadow(alpha: lifted ? Self.liftedShadowAlpha : Self.restingShadowAlpha)
    }

    /// One shadow for both discs — the card used to build it twice, by hand, identically.
    static func discShadow(alpha: CGFloat) -> NSShadow {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(alpha)
        s.shadowBlurRadius = 3
        s.shadowOffset = NSSize(width: 0, height: -1)
        return s
    }

    #if DEBUG
    /// Probes have no pointer: drive the lift directly and read the scale it applied.
    func probeSetHovered(_ hovered: Bool) { setLifted(hovered) }
    var probeLiftScale: CGFloat { layer?.transform.m11 ?? 1 }
    var probeShadowAlpha: CGFloat { shadow?.shadowColor?.alphaComponent ?? 0 }
    #endif
}
