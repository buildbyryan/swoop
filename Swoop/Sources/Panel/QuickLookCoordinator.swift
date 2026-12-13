import AppKit
import Quartz

/// QLPreviewPanel plumbing for the selected shelf entry. The system panel is
/// wired through the responder chain (ShelfPanel.beginPreviewPanelControl hands
/// it this object), so QL keeps its native behavior — space closes it, arrows
/// walk a stack — without Swoop ever activating.
@MainActor
final class QuickLookCoordinator: NSObject,
    @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    /// URLs being previewed — bookmark-fresh at present() time (rename tracking).
    private(set) var items: [URL] = []
    /// Screen frame the zoom animation grows out of (the selected card).
    var sourceFrameProvider: (() -> NSRect)?
    /// Card thumbnail for the zoom transition — the real content from frame one.
    var transitionImageProvider: ((URL) -> NSImage?)?
    /// Arrow keys pressed while the QL panel itself holds the keyboard — routed
    /// up so the selection moves across cards, Finder-style.
    var onArrowKey: ((Int) -> Void)?
    /// Stack entries keep QL's native in-list paging instead of moving selection.
    var selectionIsStack: (() -> Bool)?

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func present(urls: [URL]) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        items = urls
        // Direct wiring BEFORE ordering front. The responder-chain handshake
        // (begin/endPreviewPanelControl) never fires in an accessory app with no
        // main window — probed on this machine: acceptsPreviewPanelControl is
        // simply never asked, leaving a blank preview. The chain
        // overrides on ShelfPanel stay as a harmless second wire.
        panel.dataSource = self
        panel.delegate = self
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
        SwoopLog.write("quicklook: shown \(urls.count) item(s)")
    }

    func dismiss() {
        guard isVisible else { return }
        let panel = QLPreviewPanel.shared()!
        panel.orderOut(nil)
        // The shared panel is system-wide; leave no stale wiring behind.
        panel.dataSource = nil
        panel.delegate = nil
        SwoopLog.write("quicklook: dismissed")
    }

    /// Arrow-key paging for a stack preview when the shelf (not QL) holds key.
    func step(by delta: Int) {
        guard isVisible, items.count > 1, let panel = QLPreviewPanel.shared() else { return }
        let next = panel.currentPreviewItemIndex + delta
        guard (0..<items.count).contains(next) else { return }
        panel.currentPreviewItemIndex = next
    }

    // MARK: - QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        items[index] as NSURL
    }

    // MARK: - QLPreviewPanelDelegate (zoom transition)

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        sourceFrameProvider?() ?? .zero
    }

    func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: QLPreviewItem!,
                      contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
        guard let url = (item as? NSURL) as URL? else { return nil }
        return transitionImageProvider?(url)
    }

    // MARK: - QLPreviewPanelDelegate (key events while QL holds the keyboard)

    /// QL handles space/esc natively (close). Arrows are ours: move the selection
    /// across cards — except stacks, whose multi-item list QL pages itself.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        switch event.keyCode {
        case 123, 126:  // left, up
            if selectionIsStack?() == true { return false }
            onArrowKey?(-1)
            return true
        case 124, 125:  // right, down
            if selectionIsStack?() == true { return false }
            onArrowKey?(1)
            return true
        case 49, 53:
            // QL closes itself on space/esc — log it, or a native close is
            // indistinguishable from the v1 "shown→shown" ghost in the log
            // (the 05:10:29 blind spot).
            SwoopLog.write("quicklook: native close key (code \(event.keyCode))")
            return false
        default:
            return false
        }
    }

    /// QLPreviewPanelDelegate is an NSWindowDelegate — a close-button close
    /// lands here (orderOut-style native closes are covered by the key log above).
    func windowWillClose(_ notification: Notification) {
        SwoopLog.write("quicklook: closed natively (window)")
    }
}
