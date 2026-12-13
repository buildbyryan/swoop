// Glass + drop-highlight renders (2026-08-05). Two things it looks at:
//   ① whether the drop highlight looks good on the 14pt corner radius;
//   ② why the light-mode highlight could not be seen at all in offscreen images — the earlier
//      renders put the panel on an **opaque light** background; a 7% white overlay on top of
//      that is already saturated, the pixel difference really was 0, and the images proved nothing.
//
// ⚠️ What this script can answer was corrected once on 2026-08-05;
// read this to the end before changing anything:
//
// The assumption was: production glass is `.behindWindow` and samples the real desktop
// **behind** the window, which offscreen cannot capture; but putting a background image
// **on a lower layer of the same window** gives the glass something to sample.
//
// Measured: this is **false**. Subtracting the panel interior (avoiding corners and edges)
// pixel by pixel across three backgrounds:
//     wallpaper    (background luminance 125)  panel interior 238.91  ← baseline
//     white window (background luminance 243)  panel interior 238.91  max pixel diff 0.000
//     dark window  (background luminance 57)   panel interior 238.91  max pixel diff 0.000
// 186 luminance levels of background difference, and **not a single panel pixel changed**.
// `.withinWindow` samples nothing from the layers below in this offscreen cacheDisplay
// pipeline; it is simply an opaque light plate of fixed luminance.
//
// So the background dimension **has no discriminating power at all**: the panel pixels are
// identical across the three backgrounds, and a set of 20 images really contains only
// 2 appearances × 2 shelf states × 2 highlight states = 8 distinct panel renders; the rest is
// duplicate data. In particular, never treat darkwindow as a check of "light mode on a dark
// background" — under this rendering it **cannot fail**.
// The background dimension is kept for two reasons only: nicer images, and to keep this
// lesson on record so the same useless scenario is not added again.
//
// What it can still answer: **how strong the overlay and hairline signals are on a glass of a
// given luminance**. That is pure compositing arithmetic, independent of where the glass came
// from, so the measured strength comparison (before vs after) is trustworthy.
//
// What it cannot answer: what the real desktop looks like through the glass, or how bright the
// panel will be once Liquid Glass tints itself to the background. The latter is where all the
// risk lands — the darkening approach scales with panel luminance (signal = 0.26 × panel
// luminance) while the white-overlay approach scales inversely (0.35 × (255 − panel
// luminance)); the two cross at **panel luminance 146**. The offscreen plate is at 239, well
// inside the safe zone; if a real machine pulls it below 146, this change should be reverted.

import AppKit
import SwiftUI

@MainActor let panelW = PanelController.width
let wallpaper = "/System/Library/Wallpapers/.default/DefaultAerial.jpg"

@MainActor
func glassShot(background: NSView, targeted: Bool, appearance: NSAppearance,
               scheme: ColorScheme, panelH: CGFloat, canvas: NSSize, cards: Int) -> Data? {
    let root = NSView(frame: NSRect(origin: .zero, size: canvas))
    root.appearance = appearance
    background.frame = root.bounds
    background.autoresizingMask = [.width, .height]
    root.addSubview(background)

    let store = ShelfStore()
    // The empty shelf (cards = 0) is what the first dropped file sees, and the state in which
    // the highlight appears most often — added 2026-08-05: until then every image in this set
    // had "one card already", which missed exactly the most frequent scenario.
    // With no card occupying the empty shelf, the whole panel is that glass layer, so the
    // darkening signal covers the largest area.
    if cards > 0 {
        store.add(urls: [URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("payload/photo.png")])
    }
    let ui = ShelfUIState()
    ui.isDropTargeted = targeted
    let content = ShelfContentView(store: store, ui: ui, showsRim: !PanelController.usesLiquidGlass)
        .environment(\.colorScheme, scheme)
        .environment(\.controlActiveState, .key)
    let host = NSHostingView(rootView: AnyView(content))
    host.sizingOptions = []

    // Flush with the right edge, vertically centred — same placement as PanelController.targetFrame (edgeMargin = 0)
    let panelFrame = NSRect(x: canvas.width - panelW, y: (canvas.height - panelH)/2,
                            width: panelW, height: panelH)
    // Always use NSVisualEffectView, even on a macOS 26 machine. Measured: NSGlassEffectView
    // under offscreen cacheDisplay renders as one block of **pure white** and covers every card
    // in the contentView — Liquid Glass is GPU-composited, and the bitmap cache cannot get at it.
    //
    // So these images use the macOS 14–15 frosted-glass fallback path, **not the glass this
    // machine actually uses**. What they can answer is "are the 7% white overlay and the 35%
    // white hairline still visible through translucent glass on this background" — which is
    // largely independent of the glass implementation, as long as it is translucent.
    // They cannot answer "does it look good under Liquid Glass"; that still needs a real machine.
    let effect = NSVisualEffectView(frame: panelFrame)
    effect.material = .popover
    effect.blendingMode = .withinWindow      // the offscreen key: sample the layers below in the same window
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
    if let screen = NSScreen.main {   // parked outside every screen, never shown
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
enum RenderGlassAudit {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            UserDefaults.standard.set(true, forKey: "SwoopEphemeralShelf")
            // Hard assertion: the isolation seam is DEBUG-only; if -D DEBUG is forgotten at
            // compile time it silently fails and test content is written into the real user directory.
            guard ShelfStore().ephemeral else {
                print("FAIL  isolation not in effect: must be compiled with -D DEBUG")
                exit(2)
            }
            let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                             ? CommandLine.arguments[1]
                             : NSTemporaryDirectory() + "swoop-glass-audit")
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            let canvas = NSSize(width: 460, height: 300)
            // One photo card, sized by the production formula (a lone picture card has its own
            // height since 2026-09-14 — the photo card is 113 and the shelf sits at its 166 floor).
            let oneCard = ShelfStore()
            oneCard.removeAll()
            oneCard.add(urls: [URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("payload/photo.png")])
            let panelH = PanelController.contentLength(for: oneCard, edge: .right, cap: .greatestFiniteMagnitude)
            oneCard.removeAll()
            // The empty shelf's floor, from the same formula (166 on the baseline screen, scaled elsewhere).
            let emptyPanelH = PanelController.contentLength(for: oneCard, edge: .right, cap: .greatestFiniteMagnitude)
            var written = 0

            for (schemeName, appearanceName, scheme) in [
                ("light", NSAppearance.Name.aqua, ColorScheme.light),
                ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
            ] {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                // darkwindow: originally added for the "light mode + dark background" risk — a
                // light appearance does not guarantee the glass is light; running light mode by
                // day with a dark IDE underneath is perfectly normal, the glass is then darker,
                // and "darkening" could fail entirely.
                //
                // But see the file header: under this offscreen rendering the glass **does not
                // show the background through**, so this cell is pixel-identical to the light
                // background cell — **zero discriminating power**. It stays not because it
                // verifies anything but to mark the pitfall: the risk is real, it just has to be
                // checked on a real machine; adding more offscreen backgrounds does nothing.
                let backgrounds = scheme == .light
                    ? ["wallpaper", "appwindow", "darkwindow"]
                    : ["wallpaper", "appwindow"]
                for bg in backgrounds {
                  for cards in [0, 1] {
                    for targeted in [false, true] {
                        let background: NSView
                        if bg == "wallpaper" {
                            let iv = NSImageView()
                            iv.image = NSImage(contentsOfFile: wallpaper)
                            iv.imageScaling = .scaleAxesIndependently
                            background = iv
                        } else {
                            // A maximised ordinary app window: near-white in light, near-black in
                            // dark, each with one divider — imitating a chat window's large flat
                            // area plus a little structure.
                            let darkBG = (bg == "darkwindow") || scheme == .dark
                            let v = NSView()
                            v.wantsLayer = true
                            v.layer?.backgroundColor = darkBG
                                ? NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
                                : NSColor(calibratedWhite: 0.98, alpha: 1).cgColor
                            let stripe = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
                            stripe.wantsLayer = true
                            stripe.layer?.backgroundColor = darkBG
                                ? NSColor(calibratedWhite: 0.17, alpha: 1).cgColor
                                : NSColor(calibratedWhite: 0.94, alpha: 1).cgColor
                            v.addSubview(stripe)
                            background = v
                        }
                        guard let png = glassShot(background: background, targeted: targeted,
                                                  appearance: appearance, scheme: scheme,
                                                  panelH: cards == 0 ? emptyPanelH : panelH,
                                                  canvas: canvas, cards: cards) else { continue }
                        let tag = targeted ? "on" : "off"
                        let seat = cards == 0 ? "empty" : "onecard"
                        try? png.write(to: outDir.appendingPathComponent("glass-\(schemeName)-\(bg)-\(seat)-\(tag).png"))
                        written += 1
                    }
                  }
                }
            }
            // The panel's real size per seat, for diff-highlight.py to crop by (2026-09-25). It used
            // to keep its own copy of these numbers and missed the build 49 change (one card 194 →
            // 166): the crop took in 14pt of backdrop above and below, and the rim band measured
            // the backdrop instead of the panel's edge.
            let sizes: [String: Any] = [
                "canvas": [canvas.width, canvas.height],
                "panelW": PanelController.width,
                "panelH": ["empty": emptyPanelH, "onecard": panelH],
            ]
            if let json = try? JSONSerialization.data(withJSONObject: sizes, options: [.prettyPrinted, .sortedKeys]) {
                try? json.write(to: outDir.appendingPathComponent("panel-sizes.json"))
            }
            print("written \(written) glass shot(s) → \(outDir.path)")
            exit(written == 0 ? 1 : 0)
        }
    }
}
