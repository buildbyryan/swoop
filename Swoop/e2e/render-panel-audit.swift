// Panel state matrix, rendered for screenshot checks (added 2026-08-05 after the panel narrowed from 280 to 168).
//
// Compiles the real ShelfContentView / ShelfItemCell / ItemCardView at production sizes —
// judging "does the layout still hold after narrowing" has to be done on real code.
//
// Known limits (same as the settings-window set): offscreen
// cannot capture the real frosted glass, an approximate base colour is used instead. The glass
// itself was not touched here; what to check is layout, type size, spacing and proportions.

import AppKit
import SwiftUI

let screenW: CGFloat = 1147
/// Height of the screen these images assume. 745 is the height of the development laptop
/// screen and the baseline behind every vertical-layout number.
/// When shooting scale comparisons (SWOOP_SCALE) it must scale along — otherwise the canvas
/// still computes the 75% cap from 745, the enlarged cards get clipped by that artificial
/// ceiling, and the image looks like "the shelf no longer fits once enlarged", while in the
/// product the cap follows the real screen height and no such thing happens. Hit on 2026-08-25
/// when shooting the first comparison set.
let screenH: CGFloat = ShelfScale.scaled(745)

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
enum RenderPanelAudit {
    /// Calls the production formula directly instead of keeping a copy.
    /// This used to be a copy with a note saying "change one, change the other" — and when
    /// screen scaling was added on 2026-08-25 it was missed: the empty shelf still rendered
    /// 166 high at the enlarged tier while the product was at 268.
    @MainActor
    static func panelHeight(for store: ShelfStore) -> CGFloat {
        // Per store, not per count: since 2026-09-14 a lone picture card has its own height.
        PanelController.contentLength(for: store, edge: .right,
                                      cap: (screenH * 0.75).rounded(.down))
    }

    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            // Every cell must start with a clean shelf. Without this, ShelfStore() restores the
            // content saved by the previous cell from disk and state leaks from cell to cell — in
            // the first render the "stack" cell became three separate entries accumulated by the
            // earlier cells, with neither fan nor badge (measured 2026-08-05).
            UserDefaults.standard.set(true, forKey: "SwoopEphemeralShelf")
            // This switch is only read under DEBUG. If -D DEBUG is forgotten at compile time it
            // silently fails: the five cases pile up cell by cell and get written into the real
            // ~/Library/Application Support/shelf.json (hit on 2026-08-05).
            // Better to fail loudly.
            guard ShelfStore().ephemeral else {
                print("FAIL  isolation not in effect: must be compiled with -D DEBUG, otherwise the real user directory gets polluted")
                exit(2)
            }

            let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                             ? CommandLine.arguments[1]
                             : NSTemporaryDirectory() + "swoop-panel-audit")
            // Only overwrites the PNGs it produces. **Callers must not wipe this directory** — it
            // may hold notes.
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            let e2e = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
            let photo = URL(fileURLWithPath: "\(e2e)/payload/photo.png")
            // Second and third files for the multi-file stack; if missing, degrade to single files without affecting the other cells.
            let extras = (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: "\(e2e)/payload/multi"),
                includingPropertiesForKeys: nil)) ?? []

            struct Case { let name: String; let urls: [[URL]]; let targeted: Bool }
            var cases: [Case] = [
                Case(name: "empty", urls: [], targeted: false),
                Case(name: "one", urls: [[photo]], targeted: false),
                Case(name: "one-droptarget", urls: [[photo]], targeted: true),
            ]
            if extras.count >= 2 {
                cases.append(Case(name: "three", urls: [[photo], [extras[0]], [extras[1]]], targeted: false))
                cases.append(Case(name: "stack", urls: [[photo, extras[0], extras[1]]], targeted: false))
            }
            // Real long file names (CJK, plus a screenshot name with spaces). Checking "does the
            // text get clipped" with an 8-character name like photo.png checks nothing — noticed
            // on 2026-08-05.
            //
            // Note: these files are **empty shells** that exist only for their names. So the PDF
            // and Excel cards in this cell show the generic system type icon — the normal
            // degradation when QuickLook cannot produce a preview for an empty file, **not product
            // behaviour**. This cell can only verify file-name layout, not thumbnails (otherwise
            // it gets misread as "degraded into a plain icon list").
            let longNames = ((try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: "\(e2e)/payload/longnames"),
                includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            if !longNames.isEmpty {
                cases.append(Case(name: "longnames", urls: longNames.map { [$0] }, targeted: false))
            }

            var written = 0
            for (schemeName, appearanceName, scheme) in [
                ("light", NSAppearance.Name.aqua, ColorScheme.light),
                ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
            ] {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                for c in cases {
                    let store = ShelfStore()
                    for group in c.urls { store.add(urls: group) }
                    let ui = ShelfUIState()
                    ui.isDropTargeted = c.targeted
                    let height = panelHeight(for: store)
                    let view = ShelfContentView(store: store, ui: ui,
                                                showsRim: !PanelController.usesLiquidGlass)
                        .frame(width: PanelController.width, height: height)
                        .background(
                            RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                        )
                        .environment(\.colorScheme, scheme)
                        .environment(\.controlActiveState, .key)
                    guard let png = snapshot(view,
                                             size: NSSize(width: PanelController.width, height: height),
                                             appearance: appearance) else { continue }
                    try? png.write(to: outDir.appendingPathComponent("panel-\(schemeName)-\(c.name).png"))
                    written += 1
                }
            }
            // The card's own interaction states: hover (✕ appears, badge enlarges) and selected
            // (accent ring). Shot through the FULL path — ShelfContentView → ShelfItemNSView —
            // with the SWOOP_FORCE_HOVER seam standing in for the pointer. Until 2026-09-05 these
            // three cells rendered the SwiftUI ItemCardView on its own, which has no ✕ (that is
            // AppKit chrome), so "how crowded is a hovered card" had no image.
            // Selection goes through ShelfUIState the way a click does.
            for (schemeName, appearanceName, scheme) in [
                ("light", NSAppearance.Name.aqua, ColorScheme.light),
                ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
            ] {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                guard extras.count >= 2 else {
                    print("FAIL  payload/multi needs two files for the badge-hover cell")
                    exit(3)
                }
                for (name, hovered, selected, urls) in [
                    ("card-hover", true, false, [photo]),
                    ("card-selected", false, true, [photo]),
                    ("card-badge-hover", true, false, [photo, extras[0], extras[1]]),
                ] {
                    if hovered { setenv("SWOOP_FORCE_HOVER", "1", 1) } else { unsetenv("SWOOP_FORCE_HOVER") }
                    let store = ShelfStore()
                    store.add(urls: urls)
                    guard store.entries.count == 1 else {
                        print("FAIL  \(name): expected one card, \(store.entries.count) landed"); exit(3)
                    }
                    let ui = ShelfUIState()
                    if selected, let id = store.entries.first?.id {
                        ui.selectedEntryID = id
                        ui.selectedEntryIDs = [id]
                    }
                    let height = panelHeight(for: store)
                    let view = ShelfContentView(store: store, ui: ui,
                                                showsRim: !PanelController.usesLiquidGlass)
                        .frame(width: PanelController.width, height: height)
                        .background(
                            RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                        )
                        .environment(\.colorScheme, scheme)
                        .environment(\.controlActiveState, .key)
                    guard let png = snapshot(view, size: NSSize(width: PanelController.width, height: height),
                                             appearance: appearance) else { continue }
                    try? png.write(to: outDir.appendingPathComponent("panel-\(schemeName)-\(name).png"))
                    written += 1
                }
                unsetenv("SWOOP_FORCE_HOVER")
            }

            // ✕ remove button × content-shape matrix (2026-08-05): use a 4:3 photo
            // and see whether the ✕ covers the image.
            //
            // The earlier note "✕ cannot be captured offscreen, real machine only" was wrong.
            // cacheDisplay does draw NSButton — the card-state images above have no ✕ because they
            // bypass the AppKit layer and render the SwiftUI ItemCardView directly; and in the set
            // that goes through the full path ✕ is absent because `removeButton.isHidden = !hovered`
            // and offscreen has no mouse. The SWOOP_FORCE_HOVER seam pins the hover state, which
            // removes both causes.
            //
            // Must be shot per shape: whether ✕ covers the image depends entirely on the content
            // shape. The thumbnail area is 124 wide × 88 high (ratio 1.409) and the image is
            // aspect-fit inside it: narrower than 1.409 is height-limited and sits top-left; wider
            // than 1.409 is width-limited and its top edge moves down. ✕ occupies an 18pt disc in
            // the top-left corner, so only a middle band of ratios gets covered.
            //
            // If the fixtures are missing this section is silently skipped. Rebuild the six ratios from payload/photo.png (512×384):
            //   cd e2e/payload && mkdir -p shapes && cp photo.png shapes/ratio-1.333-4x3.png
            //   sips -c 288 512 photo.png --out shapes/ratio-1.778-16x9.png
            //   sips -c 341 512 photo.png --out shapes/ratio-1.500-3x2.png
            //   sips -c 363 512 photo.png --out shapes/ratio-1.409-worst.png
            //   sips -c 384 384 photo.png --out shapes/ratio-1.000-square.png
            //   sips -c 384 288 photo.png --out shapes/ratio-0.750-portrait.png
            setenv("SWOOP_FORCE_HOVER", "1", 1)
            let shapes = ((try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: "\(e2e)/payload/shapes"),
                includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for (schemeName, appearanceName, scheme) in [
                ("light", NSAppearance.Name.aqua, ColorScheme.light),
                ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
            ] {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                for shape in shapes {
                    let store = ShelfStore()
                    store.add(urls: [shape])
                    let ui = ShelfUIState()
                    let height = panelHeight(for: store)
                    let view = ShelfContentView(store: store, ui: ui,
                                                showsRim: !PanelController.usesLiquidGlass)
                        .frame(width: PanelController.width, height: height)
                        .background(
                            RoundedRectangle(cornerRadius: PanelController.cornerRadius)
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                        )
                        .environment(\.colorScheme, scheme)
                        .environment(\.controlActiveState, .key)
                    guard let png = snapshot(view,
                                             size: NSSize(width: PanelController.width, height: height),
                                             appearance: appearance) else { continue }
                    // The file name carries the ratio, so no lookup is needed when reading the images
                    let tag = shape.deletingPathExtension().lastPathComponent
                    try? png.write(to: outDir.appendingPathComponent("xbtn-\(schemeName)-\(tag).png"))
                    written += 1
                }
            }
            unsetenv("SWOOP_FORCE_HOVER")

            print("written \(written) panel state shot(s) → \(outDir.path)")
            exit(written == 0 ? 1 : 0)
        }
    }
}
