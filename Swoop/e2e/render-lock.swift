// Lock position + one-tap lock in the footer: offscreen renders, light and dark sets.
// Usage (must be -D DEBUG + SWOOP_APP_SUPPORT isolation, following the run-headless.sh rule):
//   SRC=../Sources && swiftc -D DEBUG -parse-as-library -o render-lock render-lock.swift \
//     $SRC/Views/ShelfItemCell.swift $SRC/Views/ItemCardView.swift \
//     $SRC/Views/ShelfContentView.swift \
//     $SRC/Shelf/ShelfStore.swift $SRC/Shelf/ShelfEntry.swift \
//     $SRC/Shelf/ShelfPersistence.swift $SRC/Shelf/PromiseDrop.swift \
//     $SRC/Shelf/SnippetDrop.swift $SRC/Shelf/ShelfDrop.swift \
//     $SRC/Panel/PanelController.swift $SRC/Panel/ShelfPanel.swift \
//     $SRC/Panel/QuickLookCoordinator.swift $SRC/Drag/DragMonitor.swift \
//     $SRC/Support/SwoopLog.swift $SRC/Support/SwoopSettings.swift \
//     $SRC/Support/OnboardingCard.swift \
//     $SRC/Views/TriggerDiagram.swift $SRC/Views/TriggerRuleSection.swift \
//     && SWOOP_APP_SUPPORT=<scratch> ./render-lock <outdir>

import AppKit
import SwiftUI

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
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    window.orderOut(nil)
    return rep.representation(using: .png, properties: [:])
}

@main
enum RenderLock {
    /// The production formula for what is on the store — a lone picture card has its own
    /// height since 2026-09-14, so this cannot be a count times a constant.
    @MainActor
    static func panelHeight(for store: ShelfStore) -> CGFloat {
        PanelController.contentLength(for: store, edge: .right, cap: (745 * 0.75).rounded(.down))
    }

    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            UserDefaults.standard.set(true, forKey: "SwoopEphemeralShelf")
            guard ShelfStore().ephemeral else {
                print("FAIL  isolation not in effect: must be compiled with -D DEBUG, otherwise the real user directory gets polluted")
                exit(2)
            }
            guard let injectedRoot = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"],
                  SwoopPaths.applicationSupport.path == injectedRoot else {
                print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect")
                exit(1)
            }

            let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                             ? CommandLine.arguments[1]
                             : NSTemporaryDirectory() + "swoop-lock-audit")
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("swoop-lock-fixtures", isDirectory: true)
            try? FileManager.default.removeItem(at: scratch)
            try! FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

            func writeFilledPNG(name: String, width: Int, height: Int) -> URL {
                let url = scratch.appendingPathComponent(name)
                let image = NSImage(size: NSSize(width: width, height: height))
                image.lockFocus()
                NSColor(calibratedRed: 0.22, green: 0.48, blue: 0.86, alpha: 1).setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
                NSColor.white.setFill()
                NSBezierPath(rect: NSRect(x: 8, y: 8, width: width - 16, height: height - 16)).fill()
                image.unlockFocus()
                let tiff = image.tiffRepresentation!
                let rep = NSBitmapImageRep(data: tiff)!
                try! rep.representation(using: .png, properties: [:])!.write(to: url)
                return url
            }

            // Zone is 124×88 (ratio 1.409). A fill at that ratio is the worst
            // lock-occlusion case — the disc sits on pixels, not leftover gutter.
            let fill = writeFilledPNG(name: "fill-124x88.png", width: 248, height: 176)
            // The bar's zone is 124×56 (ratio 2.214): a fill at the UPRIGHT ratio would be
            // height-limited there, 79pt wide and centred, and the lock disc would land on
            // empty gutter — which is what this case rendered until 2026-09-05. The worst
            // shape follows the zone, so the bar gets its own fill.
            let barFill = writeFilledPNG(name: "fill-124x56.png", width: 248, height: 112)
            let longA = writeFilledPNG(name: "Panel width and clipping review for the compact layout.png", width: 248, height: 176)
            let longB = writeFilledPNG(name: "Product planning presentation_final_review_v3.png", width: 248, height: 176)
            let longC = writeFilledPNG(name: "IMG_20260914_8f3c2a91b7d4e6a0f5c2.png", width: 248, height: 176)

            struct Case {
                let name: String
                let urls: [[URL]]
                let lockFirst: Int
                let hover: Bool
                let axis: Axis
                /// The pointer resting ON the discs: ✕ and lock lifted 1.1× with a deeper
                /// shadow (2026-09-05). Rides on the hover seam, so `hover` must be true too.
                var lifted: Bool = false
            }

            var cases: [Case] = []
            let sample = [longA, longB, longC]
            cases.append(Case(name: "hover-unlocked",
                              urls: [[sample[0]]], lockFirst: 0, hover: true, axis: .vertical))
            cases.append(Case(name: "locked",
                              urls: [[sample[0]]], lockFirst: 1, hover: false, axis: .vertical))
            cases.append(Case(name: "locked-hover",
                              urls: [[sample[0]]], lockFirst: 1, hover: true, axis: .vertical))
            cases.append(Case(name: "locked-hover-lifted",
                              urls: [[sample[0]]], lockFirst: 1, hover: true, axis: .vertical, lifted: true))
            cases.append(Case(name: "fill-locked",
                              urls: [[fill]], lockFirst: 1, hover: false, axis: .vertical))
            cases.append(Case(name: "three-locked",
                              urls: sample.map { [$0] },
                              lockFirst: 3, hover: false, axis: .vertical))
            cases.append(Case(name: "three-mixed",
                              urls: sample.map { [$0] },
                              lockFirst: 1, hover: false, axis: .vertical))
            cases.append(Case(name: "bar-locked",
                              urls: [[sample[0]], [barFill]],
                              lockFirst: 2, hover: false, axis: .horizontal))
            // Lock and stack count badge on one card: the two discs sit on opposite corners
            // of the zone and this is the only cell that shows both at once.
            cases.append(Case(name: "stack-locked",
                              urls: [[sample[0], sample[1], sample[2]]],
                              lockFirst: 1, hover: false, axis: .vertical))
            cases.append(Case(name: "bar-stack-locked",
                              urls: [[barFill, sample[1], sample[2]], [sample[0]]],
                              lockFirst: 2, hover: false, axis: .horizontal))

            var written = 0
            for (schemeName, appearanceName, scheme) in [
                ("light", NSAppearance.Name.aqua, ColorScheme.light),
                ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
            ] {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                for c in cases {
                    if c.hover { setenv("SWOOP_FORCE_HOVER", "1", 1) }
                    else { unsetenv("SWOOP_FORCE_HOVER") }
                    if c.lifted { setenv("SWOOP_FORCE_CONTROL_HOVER", "1", 1) }
                    else { unsetenv("SWOOP_FORCE_CONTROL_HOVER") }

                    let store = ShelfStore()
                    for group in c.urls { store.add(urls: group) }
                    // add() dedupes by path and drops cards silently; a cell with fewer cards
                    // than requested still renders and looks plausible. Fail loudly instead.
                    guard store.entries.count == c.urls.count else {
                        print("FAIL  \(c.name): expected \(c.urls.count) card(s), \(store.entries.count) landed (dedupe?)")
                        exit(3)
                    }
                    guard c.lockFirst <= store.entries.count else {
                        print("FAIL  \(c.name): asks to lock \(c.lockFirst) cards but only \(store.entries.count) exist")
                        exit(3)
                    }
                    for i in 0..<c.lockFirst {
                        store.setLocked(true, entryID: store.entries[i].id)
                    }
                    let ui = ShelfUIState()
                    let view: AnyView
                    let size: NSSize
                    if c.axis == .vertical {
                        let height = panelHeight(for: store)
                        size = NSSize(width: PanelController.width, height: height)
                        view = AnyView(
                            ShelfContentView(store: store, ui: ui,
                                             showsRim: !PanelController.usesLiquidGlass)
                                .frame(width: size.width, height: size.height)
                                .background(
                                    RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                                )
                                .environment(\.colorScheme, scheme)
                                .environment(\.controlActiveState, .key)
                        )
                    } else {
                        let width = PanelController.barMinWidth
                        let height = PanelController.barHeight
                        size = NSSize(width: width, height: height)
                        view = AnyView(
                            ShelfContentView(store: store, ui: ui,
                                             showsRim: !PanelController.usesLiquidGlass,
                                             axis: .horizontal)
                                .frame(width: size.width, height: size.height)
                                .background(
                                    RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                                )
                                .environment(\.colorScheme, scheme)
                                .environment(\.controlActiveState, .key)
                        )
                    }
                    guard let png = snapshot(view, size: size, appearance: appearance) else { continue }
                    try? png.write(to: outDir.appendingPathComponent("lock-\(schemeName)-\(c.name).png"))
                    written += 1
                }
            }
            unsetenv("SWOOP_FORCE_HOVER")
            print("written \(written) lock shot(s) → \(outDir.path)")
            exit(written == 0 ? 1 : 0)
        }
    }
}
