// File-type badge render sheet (added 2026-09-05): the real ShelfContentView with document
// files of the kinds that actually land on the shelf, so the badge can be judged on the
// upright shelf and the bottom bar in both appearances. The photo card carries the frosted badge (2026-09-06).
//
// Sample files are written into the isolated scratch root at run time (md, html, csv, log,
// txt) — QuickLook renders each as a white page, which is exactly the case the badge exists
// for. The photo comes from payload/photo.png.
//
// [What these images cannot answer] Offscreen capture cannot show the real Liquid Glass; the
// card base is an approximation. Judge the badge's size, position, legibility and how much of
// the thumbnail it covers — not the glass.
//
// Usage:
//   swiftc -D DEBUG -parse-as-library -o render-typebadge render-typebadge.swift \
//     Sources/{Drag,Panel,Shelf,Support,Views}/*.swift \
//     && SWOOP_APP_SUPPORT=<scratch> ./render-typebadge <outdir>

import AppKit
import SwiftUI

let screenW: CGFloat = 1147
let screenH: CGFloat = 745

@MainActor
func snapshot(_ view: some View, size: NSSize, appearance: NSAppearance) -> Data? {
    let host = NSHostingView(rootView: AnyView(view))
    host.frame = NSRect(origin: .zero, size: size)
    host.appearance = appearance
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    window.isOpaque = false
    window.backgroundColor = .clear
    if let screen = NSScreen.main {
        window.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
    }
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(2.0))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    window.orderOut(nil)
    return rep.representation(using: .png, properties: [:])
}

@main
enum RenderTypeBadge {
    static func main() {
        MainActor.assumeIsolated { run() }
    }

    @MainActor
    static func run() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        ShelfScale.probeOverride(1.0)
        UserDefaults.standard.set(true, forKey: "SwoopEphemeralShelf")
        guard ShelfStore().ephemeral else {
            print("FAIL  isolation not in effect: compile with -D DEBUG"); exit(2)
        }
        guard let scratch = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"] else {
            print("FAIL  SWOOP_APP_SUPPORT must point at a scratch directory"); exit(2)
        }
        let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                         ? CommandLine.arguments[1] : NSTemporaryDirectory() + "swoop-typebadge")
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let samples = URL(fileURLWithPath: scratch).appendingPathComponent("typebadge-samples")
        try? FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        func sample(_ name: String, _ body: String) -> URL {
            let url = samples.appendingPathComponent(name)
            try? body.data(using: .utf8)?.write(to: url)
            return url
        }
        let e2e = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
        let photo = URL(fileURLWithPath: "\(e2e)/payload/photo.png")
        guard FileManager.default.fileExists(atPath: photo.path) else {
            print("FAIL  payload/photo.png missing — the frosted-badge card cannot be rendered"); exit(3)
        }
        let setA = [sample("Meeting notes 0905.md", "# Notes\n\nSecond line.\n"),
                    sample("Evaluation feedback.csv", "item,score\ncase 1,3\n"),
                    sample("Report draft.html", "<html><body><h1>Report</h1></body></html>")]
        let setB = [sample("app.log", "line 1\nline 2\n"), sample("readme.txt", "hello\n"), photo]
        let bar  = [photo, setA[0], setA[1], setB[0]]

        var written = 0
        for (schemeName, appearanceName, scheme) in [
            ("light", NSAppearance.Name.aqua, ColorScheme.light),
            ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
        ] {
            guard let appearance = NSAppearance(named: appearanceName) else { continue }
            for (setName, urls) in [("a", setA), ("b", setB)] {
                let store = ShelfStore()
                for u in urls { store.add(urls: [u]) }
                guard store.entries.count == urls.count else {
                    print("FAIL  expected \(urls.count) card(s) in \(setName), got \(store.entries.count) (dedupe?)"); exit(3)
                }
                let height = PanelController.contentLength(for: store, edge: .right,
                                                           cap: (screenH * 0.75).rounded(.down))
                let view = ShelfContentView(store: store, ui: ShelfUIState(),
                                            showsRim: !PanelController.usesLiquidGlass)
                    .frame(width: PanelController.width, height: height)
                    .background(RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
                    .environment(\.colorScheme, scheme)
                    .environment(\.controlActiveState, .key)
                if let png = snapshot(view, size: NSSize(width: PanelController.width, height: height), appearance: appearance) {
                    try? png.write(to: outDir.appendingPathComponent("typebadge-\(schemeName)-\(setName).png")); written += 1
                }
            }
            let store = ShelfStore()
            for u in bar { store.add(urls: [u]) }
            guard store.entries.count == bar.count else {
                print("FAIL  expected \(bar.count) card(s) in bar, got \(store.entries.count) (dedupe?)"); exit(3)
            }
            let width = PanelController.contentLength(cards: bar.count, edge: .bottom,
                                                      cap: (screenW * 0.75).rounded(.down))
            let view = ShelfContentView(store: store, ui: ShelfUIState(),
                                        showsRim: !PanelController.usesLiquidGlass, axis: .horizontal)
                .frame(width: width, height: PanelController.barHeight)
                .background(RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
                .environment(\.colorScheme, scheme)
                .environment(\.controlActiveState, .key)
            if let png = snapshot(view, size: NSSize(width: width, height: PanelController.barHeight), appearance: appearance) {
                try? png.write(to: outDir.appendingPathComponent("typebadge-\(schemeName)-bar.png")); written += 1
            }
        }
        print("wrote \(written) images to \(outDir.path)")
        exit(written == 6 ? 0 : 4)
    }
}
