import AppKit

// Snippet headless probe: compiled against REAL sources. Pins down the snippet
// materializers (text/.txt naming, URL/.webloc round-trip, image transcoding),
// their integration with swoopOwned ownership + the launch sweep, multi-item
// payloads, and the panel's receive priority (fileURL > url > png > tiff >
// text — the anti-double-landing contract) via a mock NSDraggingInfo.
// Isolation: SWOOP_APP_SUPPORT / SWOOP_PROBE_HOME env, compiled -D DEBUG;
// the panel is never ordered front (no screen, no input).

@main @MainActor struct Probe5 {
    static var failures = 0
    static func check(_ cond: Bool, _ name: String) {
        print((cond ? "PASS" : "FAIL") + "  " + name)
        if !cond { failures += 1 }
    }

    static func main() {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        guard let injectedRoot = env["SWOOP_APP_SUPPORT"],
              SwoopPaths.applicationSupport.path == injectedRoot,
              PromiseDrops.root.path.hasPrefix(injectedRoot) else {
            print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect — aborting before touching real files")
            exit(1)
        }
        check(true, "isolation: snippet root is under the injected scratch dir")

        ShelfPersistence.save([])
        try? fm.contentsOfDirectory(at: PromiseDrops.root, includingPropertiesForKeys: nil)
            .forEach { try? fm.removeItem(at: $0) }

        // ---- Scenario 1: text materialization + naming
        let store = ShelfStore()
        check(store.addSnippet(.text(["Meeting notes for Tuesday\nsecond line"])), "text snippet lands")
        check(store.entries.count == 1, "text snippet becomes an entry")
        let textFile = store.entries[0].urls[0]
        check(textFile.lastPathComponent == "Meeting notes for Tuesday.txt", "txt named after first line")
        check((try? String(contentsOf: textFile, encoding: .utf8))?.contains("second line") == true, "txt keeps full content")
        check(store.entries[0].files[0].swoopOwned, "text snippet is swoop-owned")

        // Naming edge: slashes/colons sanitized, long text capped, whitespace-only rejected
        check(SnippetDrops.fileName(fromSnippet: "a/b:c", fallback: "T") == "a-b-c", "name sanitizes / and :")
        check(SnippetDrops.fileName(fromSnippet: String(repeating: "x", count: 100), fallback: "T").count == 40, "name capped at 40")
        check(SnippetDrops.fileName(fromSnippet: "   ", fallback: "T") == "T", "blank name falls back")
        check(SnippetDrops.fileName(fromSnippet: ".env secrets", fallback: "T") == "env secrets", "leading dot stripped (no hidden files)")
        check(!store.addSnippet(.text(["   \n  "])), "whitespace-only text rejected")

        // Naming edge: APFS caps names at 255 UTF-16 units — a first line of
        // ZWJ-combined emoji (11 UTF-16 units per Character) must still write.
        let zwjLine = String(repeating: "👨‍👩‍👧‍👦", count: 30)
        check(SnippetDrops.fileName(fromSnippet: zwjLine, fallback: "T").utf16.count <= 80, "name capped at 80 utf16 units")
        check(store.addSnippet(.text([zwjLine + "\nbody"])), "ZWJ-emoji first line still lands")
        check(store.entries[1].urls[0].lastPathComponent.utf16.count <= 84, "ZWJ file name within APFS limit")

        // ---- Scenario 2: web URL -> .webloc round-trip
        let web = URL(string: "https://example.com/some/page?q=1")!
        check(store.addSnippet(.webURL([(url: web, title: "Example Page")])), "url snippet lands")
        let webloc = store.entries[2].urls[0]
        check(webloc.lastPathComponent == "Example Page.webloc", "webloc named by title")
        if let data = try? Data(contentsOf: webloc),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] {
            check(plist["URL"] == web.absoluteString, "webloc round-trips the URL")
        } else {
            check(false, "webloc round-trips the URL")
        }
        check(store.addSnippet(.webURL([(url: URL(string: "https://no-title.example.org")!, title: nil)])), "untitled url lands")
        check(store.entries[3].urls[0].lastPathComponent == "no-title.example.org.webloc", "webloc falls back to host")
        check(store.addSnippet(.webURL([(url: URL(string: "https://blank-title.example.org")!, title: "  \n ")])), "blank-titled url lands")
        check(store.entries[4].urls[0].lastPathComponent == "blank-title.example.org.webloc", "whitespace-only title falls back to host")

        // ---- Scenario 3: image data — png kept, tiff transcoded to png
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemRed.setFill(); rect.fill(); return true
        }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            check(false, "test image built"); finish(); return
        }
        check(store.addSnippet(.image([(data: png, uti: "public.png")])), "png snippet lands")
        check(store.entries[5].urls[0].lastPathComponent == "Image.png", "png keeps format")
        check((try? Data(contentsOf: store.entries[5].urls[0])) == png, "png bytes untouched")
        check(store.addSnippet(.image([(data: tiff, uti: "public.tiff")])), "tiff snippet lands")
        let transcoded = store.entries[6].urls[0]
        check(transcoded.lastPathComponent == "Image.png", "tiff transcoded to png")
        check(NSBitmapImageRep(data: (try? Data(contentsOf: transcoded)) ?? Data()) != nil, "transcoded png decodes")
        let dropFoldersBefore = (try? fm.contentsOfDirectory(atPath: PromiseDrops.root.path))?.count ?? -1
        check(!store.addSnippet(.image([(data: Data([0x00, 0x01]), uti: "public.tiff")])), "garbage image data rejected")
        let dropFoldersAfter = (try? fm.contentsOfDirectory(atPath: PromiseDrops.root.path))?.count ?? -2
        check(dropFoldersBefore == dropFoldersAfter, "failed materialization leaves no empty drop folder")

        // ---- Scenario 4: multi-item payloads land whole, as one entry (a stack, like a multi-file drop)
        let multiWeb: [(url: URL, title: String?)] = [
            (URL(string: "https://one.example.org")!, "First Bookmark"),
            (URL(string: "https://two.example.org")!, "Second Bookmark"),
        ]
        check(store.addSnippet(.webURL(multiWeb)), "two bookmarks land")
        check(store.entries[7].files.count == 2, "two bookmarks become one 2-file entry")
        check(Set(store.entries[7].urls.map(\.lastPathComponent)) ==
              ["First Bookmark.webloc", "Second Bookmark.webloc"], "both bookmarks materialized")
        check(store.addSnippet(.image([(data: png, uti: "public.png"), (data: png, uti: "public.png")])), "two images land")
        check(store.entries[8].files.count == 2, "two images become one 2-file entry")
        check(Set(store.entries[8].urls.map(\.path)).count == 2, "two same-named images do not collide (per-item folders)")
        check(store.addSnippet(.text(["alpha snippet", "beta snippet"])), "two texts land")
        check(store.entries[9].files.count == 2, "two texts become one 2-file entry")
        // A partly-bad batch keeps its good items instead of snapping back whole.
        check(store.addSnippet(.image([(data: png, uti: "public.png"), (data: Data([0x00]), uti: "public.tiff")])), "mixed good/bad batch lands the good item")
        check(store.entries[10].files.count == 1, "bad item dropped, good item kept")

        // ---- Scenario 5: snippets survive restart + sweep keeps their folders
        let store2 = ShelfStore()
        check(store2.entries.count == 11, "snippets restored after restart")
        check(store2.entries.allSatisfy { $0.files.allSatisfy(\.swoopOwned) }, "restored snippets stay swoop-owned")
        check(fm.fileExists(atPath: textFile.path), "text file survives sweep (referenced)")

        // ---- Scenario 6: Clear All + restart sweeps every snippet folder.
        //
        // This is only true because Clear All stays out of Recall (decided 2026-08-17).
        // v0.7.9 briefly fed the whole shelf into Recall on a clear, which forced the
        // launch sweep to keep those files alive and quietly stopped "clear" from
        // reclaiming any disk. Recall covers ✕ and drag-out; a ✕'d file's folder does
        // survive the next launch, and probe7 scenario 8b pins that half.
        store2.removeAll()
        _ = ShelfStore()
        let children = (try? fm.contentsOfDirectory(atPath: PromiseDrops.root.path)) ?? []
        check(children.isEmpty, "cleared snippets swept at next launch")

        // ---- Scenario 7: panel receive priority (fileURL > url > png > tiff > text)
        checkPanelPriority()

        // ---- Scenario 8: webloc drag-out leaves with BOTH identities
        checkWeblocDragOut()

        finish()
    }

    // ---- Scenario 7 impl: drive the REAL ShelfPanel.performDragOperation with a
    // mock NSDraggingInfo over synthetic pasteboards. The anti-double-landing
    // contract: exactly ONE callback fires per drop, in priority order. The
    // promise leg is synthesizable too: readObjects decodes an
    // NSFilePromiseReceiver from a written NSFilePromiseProvider — only the
    // actual file receipt needs a live drag session, and priority assertions
    // never call receivePromisedFiles.
    static func checkPanelPriority() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let panel = ShelfPanel()
        // Drive the path production actually takes. These assertions used to observe
        // ShelfPanel's own copy of the priority ladder via onDropURLs/onDropPromises/
        // onDropSnippet — but PanelController always sets `dropStore`, so that copy has
        // not run in the app since v0.7.9. Seventeen assertions were guarding dead
        // code while the live ingest (which the menu-bar drop and the Finder service
        // also use) had none. Now the panel gets a store, the drop goes through
        // ShelfPasteboard.ingest, and the branch it chose is read back from there.
        let priorityStore = ShelfStore()
        panel.dropStore = priorityStore
        var urlDrops: [[URL]] = []
        var snippetDrops: [SnippetPayload] = []
        var promiseDrops = 0

        func drop(_ objects: [NSPasteboardWriting]) {
            urlDrops = []
            snippetDrops = []
            promiseDrops = 0
            ShelfPasteboard.probeLast = ShelfPasteboard.ProbeIngest()
            let pb = NSPasteboard(name: NSPasteboard.Name("probe5-" + UUID().uuidString))
            pb.clearContents()
            pb.writeObjects(objects)
            _ = panel.performDragOperation(DragInfoMock(pasteboard: pb))
            pb.releaseGlobally()
            // Re-shape the one recorded ingest into the three counters the assertions
            // below already speak, so the contract they express is untouched.
            let last = ShelfPasteboard.probeLast
            switch last.branch {
            case "fileURL": urlDrops = [last.urls]
            case "promise": promiseDrops = last.promises
            case "webURL", "image", "text": if let s = last.snippet { snippetDrops = [s] }
            default: break
            }
        }
        func item(_ build: (NSPasteboardItem) -> Void) -> NSPasteboardItem {
            let it = NSPasteboardItem()
            build(it)
            return it
        }

        let fm = FileManager.default
        let realFile = fm.temporaryDirectory.appendingPathComponent("probe5-priority.txt")
        try? "x".write(to: realFile, atomically: true, encoding: .utf8)
        let pngData = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!.representation(using: .png, properties: [:])!

        // fileURL beats every snippet flavor
        drop([item {
            $0.setString(realFile.absoluteString, forType: .fileURL)
            $0.setData(pngData, forType: .png)
            $0.setString("shadow text", forType: .string)
        }])
        check(urlDrops.count == 1 && snippetDrops.isEmpty && promiseDrops == 0, "priority: fileURL wins, snippet stays silent")

        // fileURL beats promise (sources offering both
        // land the reference, not a second copy)
        drop([
            NSFilePromiseProvider(fileType: "public.png", delegate: PromiseProviderStub.shared),
            item { $0.setString(realFile.absoluteString, forType: .fileURL) },
        ])
        check(urlDrops.count == 1 && promiseDrops == 0 && snippetDrops.isEmpty, "priority: fileURL beats promise")

        // promise beats web url/image/text (a browser image drag carries all of
        // these — the promised file must land exactly once)
        drop([
            NSFilePromiseProvider(fileType: "public.png", delegate: PromiseProviderStub.shared),
            item {
                $0.setString("https://example.com/promised", forType: .URL)
                $0.setData(pngData, forType: .png)
                $0.setString("shadow text", forType: .string)
            },
        ])
        check(promiseDrops == 1 && urlDrops.isEmpty && snippetDrops.isEmpty, "priority: promise beats url/image/text")

        // link drag (url + title-as-text) lands once, as a URL
        drop([item {
            $0.setString("https://example.com/a", forType: .URL)
            $0.setString("Example A", forType: NSPasteboard.PasteboardType("public.url-name"))
            $0.setString("Example A", forType: .string)
        }])
        if case .webURL(let links)? = snippetDrops.first, snippetDrops.count == 1 {
            check(links.count == 1 && links[0].title == "Example A", "priority: link drag lands once as url (title kept)")
        } else {
            check(false, "priority: link drag lands once as url (title kept)")
        }

        // two bookmarks in one drag — both land
        drop([
            item {
                $0.setString("https://one.example.org", forType: .URL)
                $0.setString("One", forType: NSPasteboard.PasteboardType("public.url-name"))
            },
            item {
                $0.setString("https://two.example.org", forType: .URL)
                $0.setString("Two", forType: NSPasteboard.PasteboardType("public.url-name"))
            },
        ])
        if case .webURL(let links)? = snippetDrops.first {
            check(links.count == 2 && links.map(\.title) == ["One", "Two"], "priority: multi-bookmark drag lands whole")
        } else {
            check(false, "priority: multi-bookmark drag lands whole")
        }

        // png beats tiff on the same item, and image beats text
        drop([item {
            $0.setData(pngData, forType: .png)
            $0.setData(Data([0x4D, 0x4D]), forType: .tiff)
            $0.setString("caption", forType: .string)
        }])
        if case .image(let images)? = snippetDrops.first, snippetDrops.count == 1 {
            check(images.count == 1 && images[0].uti == "public.png", "priority: png beats tiff and text")
        } else {
            check(false, "priority: png beats tiff and text")
        }

        // tiff-only image still beats text
        drop([item {
            $0.setData(Data([0x4D, 0x4D]), forType: .tiff)
            $0.setString("caption", forType: .string)
        }])
        if case .image(let images)? = snippetDrops.first {
            check(images[0].uti == "public.tiff", "priority: tiff beats text")
        } else {
            check(false, "priority: tiff beats text")
        }

        // two images in one drag — both land
        drop([
            item { $0.setData(pngData, forType: .png) },
            item { $0.setData(pngData, forType: .png) },
        ])
        if case .image(let images)? = snippetDrops.first {
            check(images.count == 2, "priority: multi-image drag lands whole")
        } else {
            check(false, "priority: multi-image drag lands whole")
        }

        // text is the last resort, and multi-item text lands whole
        drop([
            item { $0.setString("first snippet", forType: .string) },
            item { $0.setString("second snippet", forType: .string) },
        ])
        if case .text(let texts)? = snippetDrops.first, snippetDrops.count == 1 {
            check(texts == ["first snippet", "second snippet"], "priority: multi-text drag lands whole")
        } else {
            check(false, "priority: multi-text drag lands whole")
        }

        // A dual-identity link card dropped back on the shelf lands as its FILE,
        // exactly once — defense in depth beyond the draggingSource==nil gate.
        let dualWebloc = fm.temporaryDirectory.appendingPathComponent("probe5-dual.webloc")
        if let plist = try? PropertyListSerialization.data(
            fromPropertyList: ["URL": "https://example.com/dual"], format: .xml, options: 0) {
            try? plist.write(to: dualWebloc)
        }
        drop([SnippetDrops.dragOutWriter(for: dualWebloc)])
        check(urlDrops.count == 1 && snippetDrops.isEmpty && promiseDrops == 0,
              "priority: dual-identity webloc lands as file, once")
        try? fm.removeItem(at: dualWebloc)

        try? fm.removeItem(at: realFile)
    }

    // ---- Scenario 8 impl: the drag-out writer. A .webloc card must carry
    // file-url AND public.url (+url-name, +plain text) so browsers open the
    // page instead of rendering plist XML; every other file keeps the plain
    // single-identity NSURL writer, byte-for-byte the pre-fix behavior.
    static func checkWeblocDragOut() {
        let fm = FileManager.default
        let web = URL(string: "https://example.com/dual?x=1")!
        guard let webloc = SnippetDrops.materialize(webURL: web, title: "Dual Identity") else {
            check(false, "webloc dragout: materialized fixture"); return
        }
        check(SnippetDrops.weblocTarget(of: webloc) == web, "webloc dragout: plist URL read back")
        check(SnippetDrops.dragOutWriter(for: webloc) is NSPasteboardItem, "webloc dragout: dual-identity writer chosen")

        func writeOut(_ url: URL) -> NSPasteboard {
            let pb = NSPasteboard(name: NSPasteboard.Name("probe5-out-" + UUID().uuidString))
            pb.clearContents()
            pb.writeObjects([SnippetDrops.dragOutWriter(for: url)])
            return pb
        }

        let pb = writeOut(webloc)
        let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        check(files.map(\.path) == [webloc.path], "webloc dragout: file identity intact (Finder still lands the file)")
        check(pb.string(forType: .URL) == web.absoluteString, "webloc dragout: public.url carries the page (browser opens it)")
        check(pb.string(forType: NSPasteboard.PasteboardType("public.url-name")) == "Dual Identity",
              "webloc dragout: url-name is the file name")
        check(pb.string(forType: .string) == web.absoluteString, "webloc dragout: plain text inserts the address")
        pb.releaseGlobally()

        // Plain files keep the single file identity — no phantom web url.
        let plain = fm.temporaryDirectory.appendingPathComponent("probe5-plain.txt")
        try? "x".write(to: plain, atomically: true, encoding: .utf8)
        check(SnippetDrops.dragOutWriter(for: plain) is NSURL, "plain dragout: plain NSURL writer kept")
        let pb2 = writeOut(plain)
        check((pb2.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?
            .first?.path == plain.path, "plain dragout: file identity intact")
        let phantom = pb2.string(forType: .URL).flatMap(URL.init(string:))
        check(phantom == nil || phantom?.isFileURL == true, "plain dragout: no phantom web identity")
        pb2.releaseGlobally()
        try? fm.removeItem(at: plain)

        // Malformed webloc bytes fall back to the file-only identity.
        let corrupt = fm.temporaryDirectory.appendingPathComponent("probe5-corrupt.webloc")
        try? Data([0x00, 0x01]).write(to: corrupt)
        check(SnippetDrops.weblocTarget(of: corrupt) == nil, "corrupt webloc: no web identity")
        check(SnippetDrops.dragOutWriter(for: corrupt) is NSURL, "corrupt webloc: falls back to plain writer")
        try? fm.removeItem(at: corrupt)

        // A webloc whose plist target is itself a file: URL must not gain
        // a web identity (it would leak a path as a clickable "page").
        let fileTarget = fm.temporaryDirectory.appendingPathComponent("probe5-filetarget.webloc")
        if let plist = try? PropertyListSerialization.data(
            fromPropertyList: ["URL": "file:///etc/hosts"], format: .xml, options: 0) {
            try? plist.write(to: fileTarget)
        }
        check(SnippetDrops.weblocTarget(of: fileTarget) == nil, "file-target webloc: no web identity")
        try? fm.removeItem(at: fileTarget)

        // Size gate: a huge file merely NAMED .webloc must not be read at
        // drag-begin (main thread) — it keeps the plain file identity.
        let huge = fm.temporaryDirectory.appendingPathComponent("probe5-huge.webloc")
        try? Data(count: 64 * 1024).write(to: huge)
        check(SnippetDrops.weblocTarget(of: huge) == nil, "oversized webloc: metadata gate skips the read")
        try? fm.removeItem(at: huge)

        // Mixed stack (plain file + webloc in one drag): the url/text flavors
        // advertise pasteboard-WIDE, so a text-first receiver would insert the
        // link text and never land the other file — every writer stays plain.
        let mixedPlain = fm.temporaryDirectory.appendingPathComponent("probe5-mixed.txt")
        try? "x".write(to: mixedPlain, atomically: true, encoding: .utf8)
        let mixed = SnippetDrops.dragOutWriters(for: [mixedPlain, webloc])
        check(mixed.count == 2 && mixed.allSatisfy { $0 is NSURL },
              "mixed stack dragout: all writers stay single-identity")
        // …while an all-webloc stack keeps the dual identity on every item.
        let allWebloc = SnippetDrops.dragOutWriters(for: [webloc, webloc])
        check(allWebloc.count == 2 && allWebloc.allSatisfy { $0 is NSPasteboardItem },
              "all-webloc stack dragout: every item dual-identity")
        try? fm.removeItem(at: mixedPlain)

        // One unreadable item inside an all-webloc stack degrades the WHOLE
        // stack: a lone plain writer next to a dual one re-creates the exact
        // mixed-flavor failure the gate exists to prevent.
        let broken = fm.temporaryDirectory.appendingPathComponent("probe5-broken.webloc")
        try? Data([0x00, 0x01]).write(to: broken)
        let degraded = SnippetDrops.dragOutWriters(for: [webloc, broken])
        check(degraded.count == 2 && degraded.allSatisfy { $0 is NSURL },
              "half-broken webloc stack dragout: whole stack degrades to plain")
        try? fm.removeItem(at: broken)
    }

    static func finish() {
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }
}

/// Never asked to write: priority assertions decode receivers but never call
/// receivePromisedFiles (that part DOES need a live drag session).
final class PromiseProviderStub: NSObject, NSFilePromiseProviderDelegate {
    static let shared = PromiseProviderStub()
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { "probe.png" }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) { completionHandler(nil) }
}

/// Minimal NSDraggingInfo for driving performDragOperation headlessly.
final class DragInfoMock: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination: Bool = false
    var numberOfValidItemsForDrop: Int = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [],
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
