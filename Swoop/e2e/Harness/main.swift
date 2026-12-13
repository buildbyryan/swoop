import AppKit
import UniformTypeIdentifiers

// E2E harness (unsandboxed): a fixed-position window providing
// real drag SOURCES (single file / three files, through the system drag manager)
// and a DROP target accepting file URLs, so Swoop's full in/out loop can be
// exercised by synthetic mouse events inside the isolated GUI session.
//
// Layout (content 400x400, cocoa coords; bands 0..300 keep their historical
// positions so run-e2e.py's hand-synced coordinates stay valid):
//   y 300..400  PROMISE  — drags an NSFilePromiseProvider (browser-image stand-in, file promise)
//   y 200..300  SOURCE1  — drags payload/testfile.txt
//   y 100..200  SOURCE3  — drags payload/multi/{a.txt,b.md,c.log}
//   y   0..100  TARGET   — accepts file URLs, logs received paths

let repoBase = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().path
let logPath = "\(repoBase)/harness-run.log"

func hlog(_ m: String) {
    let line = "[harness \(ISO8601DateFormatter().string(from: Date()))] \(m)\n"
    if let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(toFile: logPath, atomically: true, encoding: .utf8)
    }
}

final class SourceView: NSView, NSDraggingSource {
    let urls: [URL]
    let label: String
    let color: NSColor

    init(frame: NSRect, urls: [URL], label: String, color: NSColor) {
        self.urls = urls
        self.label = label
        self.color = color
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        color.setFill(); bounds.fill()
        (label as NSString).draw(at: NSPoint(x: 10, y: 10),
            withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 14)])
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let items = urls.enumerated().map { index, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(x: CGFloat(index) * 6, y: 0, width: 48, height: 48),
                                  contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        hlog("\(label): mouseDown, beginDraggingSession \(urls.map(\.lastPathComponent))")
        beginDraggingSession(with: items, event: event, source: self)
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        [.copy, .move, .generic, .link]
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) {
        hlog("\(label): session ended operation=\(o.rawValue)")
    }
}

/// A real file-promise drag source, the standard provider pattern — what
/// browsers/Photos/Mail put on the drag pasteboard. Lets an E2E
/// run exercise Swoop's promise receipt end to end without a real browser.
final class PromiseSourceView: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
    private let writeQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()

    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        NSColor.systemTeal.setFill(); bounds.fill()
        ("promise" as NSString).draw(at: NSPoint(x: 10, y: 10),
            withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 14)])
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: self)
        let item = NSDraggingItem(pasteboardWriter: provider)
        item.setDraggingFrame(NSRect(x: 0, y: 0, width: 48, height: 48),
                              contents: NSImage(systemSymbolName: "photo", accessibilityDescription: nil))
        hlog("promise: mouseDown, beginDraggingSession (file promise)")
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        .copy
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) {
        hlog("promise: session ended operation=\(o.rawValue)")
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        "promised.png"
    }
    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { writeQueue }
    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        do {
            try FileManager.default.copyItem(
                at: URL(fileURLWithPath: "\(repoBase)/payload/photo.png"), to: url)
            hlog("promise: wrote \(url.path)")
            completionHandler(nil)
        } catch {
            hlog("promise: write FAILED \(error.localizedDescription)")
            completionHandler(error)
        }
    }
}

/// Webloc dual identity: a stand-in for the Chrome lock-icon drag — an
/// NSPasteboardItem carrying public.url + public.url-name + plain text (what
/// browsers actually put on the pasteboard when the address bar is dragged).
final class URLSourceView: NSView, NSDraggingSource {
    static let url = "https://example.com/"
    static let title = "Swoop E2E Link"

    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        NSColor.systemBrown.setFill(); bounds.fill()
        ("urlsrc" as NSString).draw(at: NSPoint(x: 10, y: 10),
            withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 14)])
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let pbItem = NSPasteboardItem()
        pbItem.setString(Self.url, forType: .URL)
        pbItem.setString(Self.title, forType: NSPasteboard.PasteboardType("public.url-name"))
        pbItem.setString(Self.url, forType: .string)
        let item = NSDraggingItem(pasteboardWriter: pbItem)
        item.setDraggingFrame(NSRect(x: 0, y: 0, width: 48, height: 48),
                              contents: NSImage(systemSymbolName: "link", accessibilityDescription: nil))
        hlog("urlsrc: mouseDown, beginDraggingSession (web url)")
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        .copy
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) {
        hlog("urlsrc: session ended operation=\(o.rawValue)")
    }
}

final class DropView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        NSColor.systemGreen.setFill(); bounds.fill()
        ("TARGET drop here" as NSString).draw(at: NSPoint(x: 10, y: 10),
            withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 14)])
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        hlog("target: draggingEntered mask=\(s.draggingSourceOperationMask.rawValue)")
        return .copy
    }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let pb = s.draggingPasteboard
        let urls = pb.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        hlog("target: RECEIVED \(urls.map(\.lastPathComponent).sorted())")
        // Webloc dual identity: log every flavor the drag carried so the
        // e2e run can assert file-url + public.url + url-name + text (or their
        // absence on a plain-file drag) on a REAL drag session.
        let webURL = pb.string(forType: .URL) ?? "-"
        let urlName = pb.string(forType: NSPasteboard.PasteboardType("public.url-name")) ?? "-"
        let text = pb.string(forType: .string) ?? "-"
        hlog("target: FLAVORS url=\(webURL) urlName=\(urlName) text=\(text)")
        return !urls.isEmpty
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var backdrop: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        // `open Harness.app --args backdrop` (white) / `backdrop-black` (near-black, to check the panel outline against a dark background)
        let wantsBlack = CommandLine.arguments.contains("backdrop-black")
        if CommandLine.arguments.contains("backdrop") || wantsBlack, let screen = NSScreen.main {
            let b = NSWindow(contentRect: NSRect(x: screen.frame.midX - 80, y: 0,
                                                 width: screen.frame.width / 2 + 80, height: screen.frame.height),
                             styleMask: [.borderless], backing: .buffered, defer: false)
            b.backgroundColor = wantsBlack ? NSColor(white: 0.06, alpha: 1) : .white
            b.level = .normal
            b.orderFrontRegardless()
            backdrop = b
            hlog("backdrop shown (\(wantsBlack ? "black" : "white"))")
        }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: "\(repoBase)/payload/multi", withIntermediateDirectories: true)
        // The single-file source uses a real gradient image — the thumbnail check needs an image card close to the reference
        let single = URL(fileURLWithPath: "\(repoBase)/payload/photo.png")
        if !fm.fileExists(atPath: single.path) {
            let size = NSSize(width: 512, height: 384)
            let image = NSImage(size: size, flipped: false) { rect in
                NSGradient(colors: [NSColor.systemOrange, NSColor.systemPink, NSColor.systemIndigo])?
                    .draw(in: rect, angle: -30)
                NSColor(white: 1, alpha: 0.9).setFill()
                NSBezierPath(ovalIn: NSRect(x: 60, y: 250, width: 70, height: 70)).fill()
                return true
            }
            if let tiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: single)
            }
        }
        let multi = ["a.txt", "b.md", "c.log"].map { URL(fileURLWithPath: "\(repoBase)/payload/multi/\($0)") }
        for url in multi { try? "payload \(url.lastPathComponent)".write(to: url, atomically: true, encoding: .utf8) }

        // Height 500: URLSRC rides on top (y 400..500); the historical bands
        // 0..400 keep their cocoa positions so run-e2e.py's coords stay valid.
        window = NSWindow(contentRect: NSRect(x: 20, y: 60, width: 400, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Swoop E2E Harness"
        let content = window.contentView!
        let w = content.bounds.width
        content.addSubview(URLSourceView(frame: NSRect(x: 0, y: 400, width: w, height: 100)))
        content.addSubview(PromiseSourceView(frame: NSRect(x: 0, y: 300, width: w, height: 100)))
        content.addSubview(SourceView(frame: NSRect(x: 0, y: 200, width: w, height: 100),
                                      urls: [single], label: "source1", color: .systemBlue))
        content.addSubview(SourceView(frame: NSRect(x: 0, y: 100, width: w, height: 100),
                                      urls: multi, label: "source3", color: .systemPurple))
        content.addSubview(DropView(frame: NSRect(x: 0, y: 0, width: w, height: 100)))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let contentF = window.convertToScreen(content.convert(content.bounds, to: nil))
        hlog("contentFrame=(\(Int(contentF.minX)),\(Int(contentF.minY)),\(Int(contentF.width)),\(Int(contentF.height))) screenH=\(Int(NSScreen.main?.frame.height ?? 745))")
        hlog("ready")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
