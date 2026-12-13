// Bottom-edge horizontal shelf state matrix, rendered for screenshot checks (2026-08-07).
//
// The state matrix — empty / full / overflow scrolling / stacks / long file names / selected /
// drop-target highlight, one set per appearance.
//
// Compiles the real ShelfContentView / ShelfItemCell / ItemCardView; the width is
// PanelController's own length formula, called directly.
//
// Known limits:
// · Offscreen cacheDisplay cannot capture the real Liquid Glass of macOS 26; the
//   NSVisualEffectView fallback glass is used instead, and in the offscreen pipeline it
//   **does not show the background through at all** (measured 2026-08-05: the pixel-by-pixel
//   difference inside the panel across three backgrounds was 0.000). So the "what is behind
//   the panel" dimension has zero discriminating power: this script uses a single background,
//   and no judgement about translucency or background brightness can be made from these images.
// · Offscreen has no mouse, so the hover state is always false; the ✕ button only appears
//   through the SWOOP_FORCE_HOVER seam.

import AppKit
import SwiftUI

/// The **usable area** (visibleFrame) of one screen, plus a short tag for file names.
///
/// Both points were learned the hard way (what came before them was overturned on 2026-08-07):
/// · The cap must be computed from visibleFrame, not the physical screen size. Production
///   uses `visible.* × 0.75` on both axes, subtracting both the menu bar and the Dock. Using
///   the physical height, the vertical cap on a 1920 screen comes out as 810 while production
///   actually gets 787 — that number never exists in production, so reference images taken
///   with it prove nothing.
/// · Shoot both screen tiers. The shelf has lived on the main display only since 2026-08-13,
///   but which screen is the main display varies (a laptop alone, or an external 1920 screen);
///   in 124 logged appearances before that change, 64 were on the laptop screen.
struct ScreenProfile {
    let tag: String
    let visible: CGSize
    var barCap: CGFloat { (visible.width * 0.75).rounded(.down) }
    var columnCap: CGFloat { (visible.height * 0.75).rounded(.down) }
}

/// Read from the live screen list; never hard-code numbers — hard-coding is where the pitfall
/// above came from.
///
/// But the external-screen tier must still be captured when that screen is unplugged: the
/// bottom-edge feature exists **for external screens** in the first place (the right edge of
/// the left screen is not a wall). If unplugging the screen made it impossible to shoot, the
/// target scenario could never be checked. So a tier rebuilt from measured geometry is
/// appended, with `-offline` in the file name to mark that it was not read live.
///
/// What gets rebuilt is the usable area: external screen 1920×1080, Dock on the left and
/// auto-hidden (takes no width), menu bar only eats height — so the **horizontal cap of 1440
/// does not depend on which screen holds the menu bar**, and this tier can safely be rebuilt;
/// the vertical cap moves with the menu bar (1050 → 787 / 1080 → 810), so the more
/// conservative with-menu-bar value is used.
@MainActor
func liveProfiles() -> [ScreenProfile] {
    var out = NSScreen.screens.map {
        ScreenProfile(tag: "\(Int($0.frame.width))x\(Int($0.frame.height))",
                      visible: $0.visibleFrame.size)
    }
    if !out.contains(where: { $0.visible.width >= 1920 }) {
        out.append(ScreenProfile(tag: "1920x1080-offline", visible: CGSize(width: 1920, height: 1050)))
    }
    return out
}

@MainActor
func hshot(cards: [[URL]], profile: ScreenProfile, emptyWidthOverride: CGFloat? = nil,
           targeted: Bool = false, selectAll: Bool = false, pending: Int = 0,
           expandStack: Bool = false,
           appearance: NSAppearance, scheme: ColorScheme) -> Data? {
    let store = ShelfStore()
    for group in cards { store.add(urls: group) }
    // The render seam must verify it actually took effect: add() dedupes by path, so feeding
    // duplicate URLs silently drops cards from that cell while the image still renders and
    // looks perfectly plausible. Better to fail loudly.
    guard store.entries.count == cards.count else {
        print("FAIL  expected \(cards.count) card(s), \(store.entries.count) landed on the shelf (dedupe?)")
        exit(3)
    }
    // Expand the stack: this cell wants the **collapse badge** (chevron), which only appears
    // on the first card of the expanded group — and that card is a **single-file full-size
    // thumbnail**, the worst-case carrier for ✕ and the badge landing on picture pixels rather
    // than blank space. The count badge (the "stack"
    // cell) sits on the fanned stack image, which is smaller than a full image and leaves the
    // top-right corner empty; the two cannot stand in for each other. It must go through the
    // real toggleStack entry point, not a hand-placed .collapse badge: the latter cannot show
    // how many slots the expanded cards take in the row or how wide the panel grows.
    if expandStack {
        guard let stacked = store.entries.first(where: { $0.isStack }) else {
            print("FAIL  expandStack: no expandable stack entry in this cell"); exit(3)
        }
        let files = stacked.files.count
        let before = store.entries.count
        store.toggleStack(entryID: stacked.id)
        guard store.entries.count == before - 1 + files,
              store.entries.contains(where: { $0.stackGroup != nil }) else {
            print("FAIL  expandStack: expansion did not take effect (\(before) → \(store.entries.count) cards, expected \(before - 1 + files))")
            exit(3)
        }
    }
    // Placeholder card (the "file being written" cell). Goes through the real beginPendingDrop
    // entry point, not a hand-placed PendingDropCardView — the latter can only show what the
    // card looks like, not the slot and width it takes in the row. No file is delivered, so
    // the placeholder stays put (the watchdog only acts after tens of seconds).
    for _ in 0..<pending {
        _ = store.beginPendingDrop(expectedFiles: 1,
                                   directory: FileManager.default.temporaryDirectory)
    }
    guard store.pendingDrops.count == pending else {
        print("FAIL  expected \(pending) placeholder card(s), got \(store.pendingDrops.count)")
        exit(3)
    }
    let ui = ShelfUIState()
    ui.isDropTargeted = targeted
    if selectAll { ui.selectedEntryIDs = Set(store.entries.map(\.id)) }

    let panelH = PanelController.barHeight
    let panelW = emptyWidthOverride
        ?? barWidth(cards: store.entries.count + store.pendingDrops.count, profile: profile)
    // Leave margin around the canvas so the shelf's own corners and edges are visible
    let canvas = NSSize(width: panelW + 80, height: panelH + 80)

    let root = NSView(frame: NSRect(origin: .zero, size: canvas))
    root.appearance = appearance
    let bg = NSView(frame: root.bounds)
    bg.wantsLayer = true
    bg.layer?.backgroundColor = scheme == .light
        ? NSColor(calibratedWhite: 0.98, alpha: 1).cgColor   // light-mode worst case: a large near-white window
        : NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
    bg.autoresizingMask = [.width, .height]
    root.addSubview(bg)

    let view = ShelfContentView(store: store, ui: ui,
                                showsRim: !PanelController.usesLiquidGlass,
                                axis: .horizontal)
        .environment(\.colorScheme, scheme)
        .environment(\.controlActiveState, .key)
    let host = NSHostingView(rootView: AnyView(view))
    host.sizingOptions = []

    let effect = NSVisualEffectView(frame: NSRect(x: 40, y: 40, width: panelW, height: panelH))
    effect.material = .popover
    effect.blendingMode = .withinWindow
    effect.state = .active
    effect.maskImage = .roundedRectMask(radius: PanelController.cornerRadius)
    host.frame = effect.bounds
    host.autoresizingMask = [.width, .height]
    effect.addSubview(host)
    root.addSubview(effect)

    return capture(root, appearance: appearance)
}

/// Same formula as the .bottom branch of PanelController.preferredLength.
@MainActor
func barWidth(cards: Int, profile: ScreenProfile) -> CGFloat {
    // Call the production formula directly instead of keeping a copy (see the note in render-panel-audit).
    PanelController.contentLength(cards: cards, edge: .bottom, cap: profile.barCap)
}

/// For the vertical reference; likewise calls the production formula directly.
@MainActor
func columnHeight(for store: ShelfStore, profile: ScreenProfile) -> CGFloat {
    // Per store, not per count: since 2026-09-14 a lone picture card has its own height.
    PanelController.contentLength(for: store, edge: .right, cap: profile.columnCap)
}

@MainActor
func capture(_ view: NSView, appearance: NSAppearance) -> Data? {
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = view
    if let screen = NSScreen.main {
        window.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
    }
    window.orderFrontRegardless()
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    window.orderOut(nil)
    return rep.representation(using: .png, properties: [:])
}

@main
enum RenderHorizontalAudit {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            // Every cell must start with a clean shelf, otherwise ShelfStore() restores the
            // previous cell's content from disk. Hard-assert that the isolation actually took
            // effect — the line above alone is as good as nothing, because it only works under
            // the easily forgotten -D DEBUG.
            UserDefaults.standard.set(true, forKey: "SwoopEphemeralShelf")
            guard ShelfStore().ephemeral else {
                print("FAIL  isolation not in effect: must be compiled with -D DEBUG"); exit(2)
            }

            let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                             ? CommandLine.arguments[1]
                             : NSTemporaryDirectory() + "swoop-h-audit")
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            let e2e = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
            let photo = URL(fileURLWithPath: "\(e2e)/payload/photo.png")
            let shapes = ((try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: "\(e2e)/payload/shapes"), includingPropertiesForKeys: nil))
                ?? []).filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            let extras = ((try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: "\(e2e)/payload/multi"), includingPropertiesForKeys: nil)) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            // Real long file names (CJK, plus a screenshot name with spaces). Checking "does the
            // text get clipped" with an 8-character name like photo.png checks nothing. Note
            // these files are empty shells, so their thumbnails degrade to the system type icon —
            // this cell can only verify file-name layout, not thumbnails.
            let longNames = ((try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: "\(e2e)/payload/longnames"), includingPropertiesForKeys: nil))
                ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }

            /// Shape rotation: four copies of the same image in a row say nothing about how
            /// aspect-fit behaves in the horizontal row.
            ///
            /// Beyond the number of fixtures, **copies at distinct paths** must be made; wrapping
            /// with `% count` does not work: `ShelfStore.add` dedupes by resolved path, so adding
            /// the same URL twice is silently dropped (hit in practice — the nine-card cell came
            /// out byte-identical to the six-card one).
            func mixed(_ n: Int) -> [[URL]] {
                let pool = shapes.isEmpty ? [photo] : shapes
                guard n > pool.count else { return (0..<n).map { [pool[$0]] } }
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("swoop-h-audit-copies", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                return (0..<n).map { i in
                    let source = pool[i % pool.count]
                    let copy = dir.appendingPathComponent(
                        String(format: "%02d-", i + 1) + source.lastPathComponent)
                    if !FileManager.default.fileExists(atPath: copy.path) {
                        try? FileManager.default.copyItem(at: source, to: copy)
                    }
                    return [copy]
                }
            }

            /// n copies of the same shape fixture at **distinct paths**. The opposite purpose of
            /// mixed: that one rotates shapes, this one pins the whole row to a single worst-case
            /// shape. Likewise cannot rely on duplicate URLs — add dedupes by path and silently
            /// drops cards.
            func repeated(_ source: URL, _ n: Int) -> [[URL]] {
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("swoop-h-audit-copies", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                return (0..<n).map { i in
                    let copy = dir.appendingPathComponent(
                        String(format: "same%02d-", i + 1) + source.lastPathComponent)
                    if !FileManager.default.fileExists(atPath: copy.path) {
                        try? FileManager.default.copyItem(at: source, to: copy)
                    }
                    return [copy]
                }
            }
            /// The horizontal thumbnail area is 124×56 (ratio 2.214), so the worst-case shape that
            /// "fills the whole area, top-right corner included" is 2.214 in the horizontal layout,
            /// not the vertical layout's 1.409 (124×88). Both the badge and ✕ land in the top-right
            /// corner, so only a fixture of this ratio produces the worst-case carrier.
            let barWorst = shapes.first { $0.lastPathComponent.hasPrefix("ratio-2.214") }

            struct Case {
                let name: String
                let cards: [[URL]]
                var emptyWidth: CGFloat? = nil
                var targeted = false
                var selected = false
                var pending = 0
                var expandStack = false
            }

            let baseCases: [Case] = [
                // Empty shelf — the most frequent drop-highlight scenario, and the only state with no content to set the width
                Case(name: "empty", cards: []),
                Case(name: "empty-droptarget", cards: [], targeted: true),
                // 1 or 2 cards have a natural width of only 230/384, both below the 480 minimum —
                // these two cells check whether "the shelf does not shrink; the empty space on the
                // right waits for the next file" reads correctly
                Case(name: "one", cards: mixed(1)),
                Case(name: "two", cards: mixed(2)),
                // From 3 cards on, the shelf grows with its content
                Case(name: "three", cards: mixed(3)),
                Case(name: "three-droptarget", cards: mixed(3), targeted: true),
                Case(name: "three-selected", cards: mixed(3), selected: true),
                Case(name: "four", cards: mixed(4)),
                // Placeholder card: one real card + one placeholder still receiving, to check the
                // slot and width it takes in the row (the first version listed this cell under
                // "full state coverage" without ever rendering it).
                Case(name: "one-plus-pending", cards: mixed(1), pending: 1),
            ]

            let schemes: [(String, NSAppearance.Name, ColorScheme)] = [
                ("light", .aqua, .light),
                ("dark", .darkAqua, .dark),
            ]

            var written = 0
            // One set per screen. The shelf lands on the screen the mouse is on, and the 75% caps
            // of the two screens differ a lot (external 1920 → 1440, MacBook 1147 → 860), so
            // overflow starts at a completely different card count.
            for profile in liveProfiles() {
                // Overflow start: the smallest n where the content 154n+76 exceeds this screen's cap.
                let overflowN = (1...40).first { 154 * $0 + 76 > Int(profile.barCap) } ?? 40
                // Width of the "round to whole cards" candidate: the widest whole-card width not exceeding the cap.
                let wholeCardW = CGFloat(154 * (overflowN - 1) + 76)
                var cases = baseCases
                cases.append(Case(name: "overflow-\(overflowN)cards", cards: mixed(overflowN)))
                // The same cards, capped at whole cards instead — one candidate fix for the overflow
                // cut, rendered for side-by-side comparison. Note that it shrinks the landing width
                // from the cap to \(wholeCardW), and there is still no real bottom-edge landing data
                // at all (shrinking the target is the number-one cause of lost drops, and neither
                // screenshots nor probes can detect it).
                cases.append(Case(name: "overflow-\(overflowN)cards-wholecard",
                                  cards: mixed(overflowN), emptyWidth: wholeCardW))
                if extras.count >= 2 {
                    // One entry holding three files → count badge (stack)
                    cases.append(Case(name: "stack",
                                      cards: [[photo, extras[0], extras[1]], mixed(1)[0]]))
                    // The same cards expanded → collapse badge (chevron) sitting on a **single-file
                    // full-size thumbnail**. This is the state the "stack" cell cannot prove: the
                    // count badge sits on the fan (smaller than a full image, top-right corner
                    // empty), the collapse badge sits on a full image that fills the thumbnail area.
                    // The first state matrix missed this cell, so badges landing on picture
                    // pixels in the horizontal layout had only been covered by the fan half.
                    //
                    // The first file is the 2.214 fixture rather than photo.png: the horizontal
                    // thumbnail area is wide and flat, and photo.png (1.333) is height-limited
                    // inside it, only 75pt wide, leaving the top-right corner empty — the badge
                    // would land on blank space and the cell would be wasted. Only a ratio that
                    // fills 124×56 makes the badge actually sit on pixels.
                    cases.append(Case(name: "stack-expanded",
                                      cards: [[barWorst ?? photo, extras[0], extras[1]], mixed(1)[0]],
                                      expandStack: true))
                }
                if !longNames.isEmpty {
                    cases.append(Case(name: "longnames", cards: longNames.map { [$0] }))
                }

                for (schemeName, appearanceName, scheme) in schemes {
                    guard let appearance = NSAppearance(named: appearanceName) else { continue }
                    for c in cases {
                        guard let png = hshot(cards: c.cards, profile: profile,
                                              emptyWidthOverride: c.emptyWidth,
                                              targeted: c.targeted, selectAll: c.selected,
                                              pending: c.pending, expandStack: c.expandStack,
                                              appearance: appearance, scheme: scheme) else { continue }
                        try? png.write(to: outDir.appendingPathComponent(
                            "h-\(profile.tag)-\(schemeName)-\(c.name).png"))
                        written += 1
                    }

                    // Position of the ✕ remove button in the horizontal row (✕ landing on picture pixels). The
                    // card itself is unchanged, but it is now only 10pt from its right neighbour; the
                    // question is whether "✕ reads as sitting on the neighbouring card".
                    setenv("SWOOP_FORCE_HOVER", "1", 1)
                    if let png = hshot(cards: mixed(3), profile: profile,
                                       appearance: appearance, scheme: scheme) {
                        try? png.write(to: outDir.appendingPathComponent(
                            "h-\(profile.tag)-\(schemeName)-three-hover.png"))
                        written += 1
                    }
                    // Worst-case hover shot: a whole row of 2.214 images, thumbnails filling the
                    // 124×56 area, so ✕ and the badge sit on **pixels** rather than blank space. The
                    // cell above rotates shapes via mixed, none of which fills the area, which
                    // sidesteps the worst case.
                    if let barWorst,
                       let png = hshot(cards: repeated(barWorst, 3), profile: profile,
                                       appearance: appearance, scheme: scheme) {
                        try? png.write(to: outDir.appendingPathComponent(
                            "h-\(profile.tag)-\(schemeName)-worst-hover.png"))
                        written += 1
                    }
                    unsetenv("SWOOP_FORCE_HOVER")

                    // The same state in the vertical layout, for the "same thing turned 90 degrees" anchor check.
                    if let png = verticalReference(cards: mixed(3), profile: profile,
                                                   appearance: appearance, scheme: scheme) {
                        try? png.write(to: outDir.appendingPathComponent(
                            "v-\(profile.tag)-\(schemeName)-three.png"))
                        written += 1
                    }
                    // The vertical layout's own overflow state. Only by comparing against it can one
                    // tell whether the horizontal cut is "inherited" or "only got ugly when turned sideways".
                    // Found by summing the real card heights (a lone picture card has its own since
                    // 2026-09-14), not "158 per card": with the constant, the 1920 tier's five mixed cards
                    // fit whole (702 < 787) and the "overflow" image no longer overflowed (2026-09-14).
                    let vOverflowN = (1...40).first { n in
                        let probe = ShelfStore()
                        for group in mixed(n) { probe.add(urls: group) }
                        return PanelController.contentLength(for: probe, edge: .right, cap: .greatestFiniteMagnitude) > profile.columnCap
                    } ?? 40
                    if let png = verticalReference(cards: mixed(vOverflowN), profile: profile,
                                                   appearance: appearance, scheme: scheme) {
                        try? png.write(to: outDir.appendingPathComponent(
                            "v-\(profile.tag)-\(schemeName)-overflow-\(vOverflowN)cards.png"))
                        written += 1
                    }
                }
                print("  \(profile.tag): visible \(Int(profile.visible.width))x\(Int(profile.visible.height))"
                    + " horizontal cap \(Int(profile.barCap)) (overflow from card \(overflowN), whole-card cap \(Int(wholeCardW)))"
                    + " vertical cap \(Int(profile.columnCap))")
            }

            print("written \(written) horizontal audit shot(s) → \(outDir.path)")
            exit(written == 0 ? 1 : 0)
        }
    }

    /// Vertical reference: same cards, same rendering pipeline, only the axis changes.
    @MainActor
    static func verticalReference(cards: [[URL]], profile: ScreenProfile,
                                  appearance: NSAppearance, scheme: ColorScheme) -> Data? {
        let store = ShelfStore()
        for group in cards { store.add(urls: group) }
        guard store.entries.count == cards.count else {
            print("FAIL  vertical reference expected \(cards.count) card(s), \(store.entries.count) landed on the shelf (dedupe?)")
            exit(3)
        }
        let ui = ShelfUIState()
        // The cap must be computed from visibleFrame, as in production — using the physical
        // height gives a number that never exists in production (1920 screen: physical 810 vs actual 787).
        let panelH = columnHeight(for: store, profile: profile)
        let panelW = PanelController.width
        let canvas = NSSize(width: panelW + 80, height: panelH + 80)

        let root = NSView(frame: NSRect(origin: .zero, size: canvas))
        root.appearance = appearance
        let bg = NSView(frame: root.bounds)
        bg.wantsLayer = true
        bg.layer?.backgroundColor = scheme == .light
            ? NSColor(calibratedWhite: 0.98, alpha: 1).cgColor
            : NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        bg.autoresizingMask = [.width, .height]
        root.addSubview(bg)

        let view = ShelfContentView(store: store, ui: ui,
                                    showsRim: !PanelController.usesLiquidGlass,
                                    axis: .vertical)
            .environment(\.colorScheme, scheme)
            .environment(\.controlActiveState, .key)
        let host = NSHostingView(rootView: AnyView(view))
        host.sizingOptions = []
        let effect = NSVisualEffectView(frame: NSRect(x: 40, y: 40, width: panelW, height: panelH))
        effect.material = .popover
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.maskImage = .roundedRectMask(radius: PanelController.cornerRadius)
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        root.addSubview(effect)

        return capture(root, appearance: appearance)
    }
}
