import AppKit

/// Cocoa Services entry. The selector name is pinned so Info.plist `NSMessage`
/// `addToSwoop` resolves after a Finder right-click. AppDelegate is a poor
/// services provider for an LSUIElement app — keep this object as `NSApp.servicesProvider`.
final class FinderServiceProvider: NSObject {
    private let store: ShelfStore

    init(store: ShelfStore) {
        self.store = store
        super.init()
    }

    @objc(addToSwoop:userData:error:)
    func addToSwoop(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>?
    ) {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else {
            SwoopLog.write("service: no file URLs on pasteboard")
            error?.pointee = "No files to add to Swoop" as NSString
            return
        }
        Task { @MainActor in
            self.store.add(urls: urls)
            SwoopLog.write("service: added \(urls.count) file(s)")
        }
    }
}
