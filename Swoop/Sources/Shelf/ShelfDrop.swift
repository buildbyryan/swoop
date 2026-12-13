import AppKit

/// Shared ingest for the shelf panel, the menu-bar icon, and (via pasteboard
/// already populated by the system) the Finder service. One priority order:
/// file URL > file promise > web URL > image > text. The panel used to own
/// this; splitting it out keeps the status-item drop from growing a second
/// type-judgement path.
@MainActor
enum ShelfPasteboard {
    static let promiseTypes: [NSPasteboard.PasteboardType] =
        NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    static let snippetTypes: [NSPasteboard.PasteboardType] = [.URL, .png, .tiff, .string]
    /// Everything a drop target of ours registers for — the shelf, the menu-bar icon and the
    /// menu-bar drop plate. One list, so the three can never disagree about what they take.
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL] + promiseTypes + snippetTypes

    static func canAccept(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: acceptedTypes) != nil
    }

    #if DEBUG
    /// Probe seam: which leg of the priority order the last `ingest` took.
    ///
    /// probe5's seventeen priority assertions used to drive `ShelfPanel`'s own copy of
    /// this ladder — a copy production stopped executing the moment the ingest moved
    /// here (v0.7.9), because `PanelController` always sets `dropStore`. So the order
    /// settled on 2026-07-12 (fileURL > promise > web URL > image > text, one
    /// landing per drop) had no assertion anywhere on the live path, and the two new
    /// doors — menu-bar drop and the Finder service — had none at all. Reading the
    /// branch back is what lets those assertions test the code that actually runs.
    struct ProbeIngest {
        var branch = ""
        var urls: [URL] = []
        var promises = 0
        var snippet: SnippetPayload?
    }
    static var probeLast = ProbeIngest()
    private static func note(_ branch: String, urls: [URL] = [], promises: Int = 0,
                             snippet: SnippetPayload? = nil) {
        probeLast = ProbeIngest(branch: branch, urls: urls, promises: promises, snippet: snippet)
    }
    #else
    private static func note(_ branch: String, urls: [URL] = [], promises: Int = 0,
                             snippet: SnippetPayload? = nil) {}
    #endif

    @discardableResult
    static func ingest(
        _ pasteboard: NSPasteboard,
        into store: ShelfStore,
        source: String
    ) -> Bool {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        if !urls.isEmpty {
            note("fileURL", urls: urls)
            SwoopLog.write("\(source): performDragOperation urls=\(urls.count)")
            store.add(urls: urls, announceDuplicates: true)
            return true
        }
        let receivers = pasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver] ?? []
        if !receivers.isEmpty {
            note("promise", promises: receivers.count)
            SwoopLog.write("\(source): performDragOperation urls=0 promises=\(receivers.count)")
            return store.receivePromises(receivers)
        }
        let items = pasteboard.pasteboardItems ?? []
        let urlNameType = NSPasteboard.PasteboardType("public.url-name")
        var webLinks: [(url: URL, title: String?)] = items.compactMap { item in
            guard let raw = item.string(forType: .URL),
                  let url = URL(string: raw), !url.isFileURL else { return nil }
            return (url, item.string(forType: urlNameType))
        }
        if webLinks.isEmpty {
            webLinks = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? [])
                .filter { !$0.isFileURL }
                .map { ($0, pasteboard.string(forType: urlNameType)) }
        }
        if !webLinks.isEmpty {
            note("webURL", snippet: .webURL(webLinks))
            SwoopLog.write("\(source): performDragOperation snippet=url x\(webLinks.count)")
            return store.addSnippet(.webURL(webLinks))
        }
        var images: [(data: Data, uti: String)] = items.compactMap { item in
            if let png = item.data(forType: .png) { return (png, "public.png") }
            if let tiff = item.data(forType: .tiff) { return (tiff, "public.tiff") }
            return nil
        }
        if images.isEmpty, let png = pasteboard.data(forType: .png) {
            images = [(png, "public.png")]
        }
        if images.isEmpty, let tiff = pasteboard.data(forType: .tiff) {
            images = [(tiff, "public.tiff")]
        }
        if !images.isEmpty {
            note("image", snippet: .image(images))
            SwoopLog.write("\(source): performDragOperation snippet=image x\(images.count) (\(images[0].uti))")
            return store.addSnippet(.image(images))
        }
        var texts: [String] = items.compactMap { item in
            guard let text = item.string(forType: .string),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        if texts.isEmpty, let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            texts = [text]
        }
        if !texts.isEmpty {
            note("text", snippet: .text(texts))
            SwoopLog.write("\(source): performDragOperation snippet=text x\(texts.count)")
            return store.addSnippet(.text(texts))
        }
        note("none")
        SwoopLog.write("\(source): performDragOperation nothing readable")
        return false
    }

    static func acceptOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        let mask = sender.draggingSourceOperationMask
        let hasFilePayload = sender.draggingPasteboard
            .availableType(from: [.fileURL] + promiseTypes) != nil
        if !hasFilePayload {
            return mask.contains(.copy) ? .copy : []
        }
        for candidate: NSDragOperation in [.generic, .copy, .link] where mask.contains(candidate) {
            return candidate
        }
        return []
    }
}
