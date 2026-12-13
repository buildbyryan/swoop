// Highlight × shelf-state supplementary test (2026-08-05).
//
// render-glass-audit only covered the "empty shelf" and "one card" states. In real use the shelf
// often holds several cards — dragging one more item onto a shelf that already has three is an
// ordinary action, and at that point the panel height is near the 75%-of-screen-height cap, the
// card list scrolls, and the area and proportions covered by the highlight wash differ from the
// first two states.
//
// Two previously uncaptured combinations are added as well:
//   pending  — the placeholder card while files are being received (PendingDropCardView), the instant a drop lands
//   selected — dropping while a card is selected. ShelfContentView has the line
//               `selected: ...contains(entry.id) && !ui.isDropTargeted`,
//               i.e. the selection ring is deliberately suppressed while the drop highlight is lit.
//               This state verifies that line actually works — if both rings light up at once,
//               "one visual language is promising two things".
//
// The output directory is separate from the main glass render so the two batches do not overwrite each other.

import AppKit
import SwiftUI

@MainActor let panelW = PanelController.width

@MainActor
func statesShot(cards: Int, pending: Bool, selected: Bool, targeted: Bool,
                appearance: NSAppearance, scheme: ColorScheme) -> Data? {
    let payload = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("payload").path
    let store = ShelfStore()
    for i in 0..<cards {
        // A different file for each card; the list's structure only shows if the thumbnails differ
        let names = ["photo.png", "shapes/ratio-1.778-16x9.png", "shapes/ratio-0.750-portrait.png",
                     "shapes/ratio-1.000-square.png"]
        store.add(urls: [URL(fileURLWithPath: "\(payload)/\(names[i % names.count])")])
    }
    if pending {
        _ = store.beginPendingDrop(expectedFiles: 2,
                                   directory: URL(fileURLWithPath: NSTemporaryDirectory()))
    }

    let ui = ShelfUIState()
    ui.isDropTargeted = targeted
    if selected, let first = store.entries.first {
        ui.selectedEntryID = first.id
        ui.selectedEntryIDs = [first.id]
    }

    // The production formula itself (per card since 2026-09-14, not count × 148).
    let panelH = PanelController.contentLength(for: store, edge: .right, cap: .greatestFiniteMagnitude)
    let canvas = NSSize(width: 460, height: panelH + 106)

    let root = NSView(frame: NSRect(origin: .zero, size: canvas))
    root.appearance = appearance
    let bg = NSView(frame: root.bounds)     // light-mode worst case: a large near-white window
    bg.wantsLayer = true
    bg.layer?.backgroundColor = scheme == .light
        ? NSColor(calibratedWhite: 0.98, alpha: 1).cgColor
        : NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
    bg.autoresizingMask = [.width, .height]
    root.addSubview(bg)

    let view = ShelfContentView(store: store, ui: ui, showsRim: !PanelController.usesLiquidGlass)
        .environment(\.colorScheme, scheme)
        .environment(\.controlActiveState, .key)
    let host = NSHostingView(rootView: AnyView(view))
    host.sizingOptions = []

    let effect = NSVisualEffectView(frame: NSRect(x: canvas.width - panelW,
                                                 y: (canvas.height - panelH)/2,
                                                 width: panelW, height: panelH))
    effect.material = .popover
    effect.blendingMode = .withinWindow
    effect.state = .active
    effect.maskImage = .roundedRectMask(radius: PanelController.cornerRadius)
    host.frame = effect.bounds
    host.autoresizingMask = [.width, .height]
    effect.addSubview(host)
    root.addSubview(effect)

    let window = NSWindow(contentRect: root.frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = root
    if let screen = NSScreen.main {
        window.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
    }
    window.orderFrontRegardless()
    root.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))
    guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
    root.cacheDisplay(in: root.bounds, to: rep)
    window.orderOut(nil)
    return rep.representation(using: .png, properties: [:])
}

@main
enum RenderGlassStates {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            UserDefaults.standard.set(true, forKey: "SwoopEphemeralShelf")
            guard ShelfStore().ephemeral else {
                print("FAIL  isolation not in effect: must be compiled with -D DEBUG"); exit(2)
            }
            let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                             ? CommandLine.arguments[1]
                             : NSTemporaryDirectory() + "swoop-glass-states")
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            let cases: [(name: String, cards: Int, pending: Bool, selected: Bool)] = [
                ("three", 3, false, false),
                ("four", 4, false, false),
                ("pending", 1, true, false),
                ("selected", 2, false, true),
            ]
            var written = 0
            for (schemeName, appearanceName, scheme) in [
                ("light", NSAppearance.Name.aqua, ColorScheme.light),
                ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
            ] {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                for c in cases {
                    for targeted in [false, true] {
                        guard let png = statesShot(cards: c.cards, pending: c.pending,
                                                   selected: c.selected, targeted: targeted,
                                                   appearance: appearance, scheme: scheme)
                        else { continue }
                        let tag = targeted ? "on" : "off"
                        try? png.write(to: outDir.appendingPathComponent(
                            "states-\(schemeName)-\(c.name)-\(tag).png"))
                        written += 1
                    }
                }
            }
            print("written \(written) state shot(s) → \(outDir.path)")
            exit(written == 0 ? 1 : 0)
        }
    }
}
