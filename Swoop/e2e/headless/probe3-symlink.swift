import Foundation
@main @MainActor struct Probe3 {
    static var failures = 0
    static func check(_ c: Bool, _ n: String) { print((c ? "PASS" : "FAIL") + "  " + n); if !c { failures += 1 } }
    static func main() {
        let fm = FileManager.default
        // Isolation self-check first: the ShelfStore() below persists + sweeps; if the injected root is not in effect, it is writing to the real user directory
        guard let injectedRoot = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"],
              SwoopPaths.applicationSupport.path == injectedRoot else {
            print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect — aborting before touching real files")
            exit(1)
        }
        // The exact scenario from the original bug: /tmp and /private/tmp both point at the same file
        let tmpForm = URL(fileURLWithPath: "/tmp/swoop-p1-probe.txt")
        let privForm = URL(fileURLWithPath: "/private/tmp/swoop-p1-probe.txt")
        try? fm.removeItem(at: tmpForm)
        try! "x".write(to: tmpForm, atomically: true, encoding: .utf8)
        let store = ShelfStore()
        store.removeAll()
        store.add(urls: [tmpForm])
        guard let entry = store.entries.last else { print("FAIL landed"); exit(1) }
        let stored = entry.files[0].url
        // Key assertion 1: the refresh before the first drag-out must not be misread as a rename (otherwise the thumbnail cache misses and the generic icon regresses)
        let refreshed = store.refreshResolvedURLs(entryID: entry.id)
        check(refreshed == [stored], "first drag-out refresh is no-op (no false rename)")
        // Key assertion 2: dragging in the other symlink form of the same file must be deduplicated
        let before = store.entries.count
        store.add(urls: [privForm])
        check(store.entries.count == before, "/private twin deduped against /tmp original")
        try? fm.removeItem(at: tmpForm)
        store.removeAll()
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }
}
