// On-screen proof that the shelf's edge fades follow the scroll position (2026-09-07).
//
// It cannot be done offscreen: `.mask()` becomes a layer mask and `cacheDisplay` renders past
// it — with the mask on and off the bitmaps came back byte-identical while the band was full
// of card. Same lesson as the frosted material (2026-08-05): if offscreen cannot see the thing
// under test, go on screen.
//
// Fills a real shelf past its cap, scrolls it to the start, the middle and the end, and at
// each position photographs it twice — once with the mask disabled (control) and once live —
// then counts the pixels that differ inside the leading band and the trailing band. The rule
// under test is one sentence: a side fades only while content is hidden past it. So at the
// start only the trailing band may differ, in the middle both must, at the end only the
// leading one. A pair of control shots in the same state gives the noise floor.
//
// Both docked edges are covered (the bar reads x where the upright shelf reads y). The
// shelf is glass, so a flat-colour backdrop window sits under it for every shot: without
// one, whatever moves behind the panel between the control shot and the live one (a
// spinner in the app underneath, measured at a few hundred pixels) leaks into the count.
//
// Run WITHOUT `SWOOP_PROBE_HOME`: that seam seals the settings and keeps the panel from
// ordering front, and this script needs the panel on screen. `SWOOP_APP_SUPPORT` alone
// isolates the shelf file. The docked edge is switched through the real setting, in this
// process's own preference domain, which is wiped on exit.
// Usage: verify-fade-live <out-dir>   — prints one PASS/FAIL line per expectation, exits 1
// on any failure.

import AppKit
import SwiftUI

@main
enum VerifyFadeLive {
    static func main() { MainActor.assumeIsolated { run() } }

    static var failures = 0

    static func expect(_ ok: Bool, _ text: String) {
        print((ok ? "PASS  " : "FAIL  ") + text)
        if !ok { failures += 1 }
    }

    @MainActor
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        guard let screen = NSScreen.mainDisplay() ?? NSScreen.main else { exit(1) }

        var files: [URL] = []
        for i in 0..<9 {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("fade-live-\(i).txt")
            try? String(repeating: "swoop ", count: 40).write(to: f, atomically: true, encoding: .utf8)
            files.append(f)
        }
        for edge in [SwoopSettings.DockEdge.right, .bottom] {
            SwoopSettings.dockEdge = edge
            runEdge(edge, files: files, screen: screen, outDir: outDir)
        }
        for f in files { try? FileManager.default.removeItem(at: f) }
        UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
        print(failures == 0 ? "== FADE LIVE PASS ==" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }

    @MainActor
    static func runEdge(_ edge: SwoopSettings.DockEdge, files: [URL], screen: NSScreen, outDir: URL) {
        let vertical = edge == .right
        let tag = vertical ? "upright" : "bar"
        let store = ShelfStore()
        store.removeAll()
        for f in files { store.add(urls: [f]) }
        let pc = PanelController(store: store)
        pc.probePanel.appearance = NSAppearance(named: .aqua)
        pc.show(on: screen, reason: "fade-evidence")
        RunLoop.main.run(until: Date().addingTimeInterval(1.6))
        let frame = pc.probePanel.frame
        let edges = pc.probeUIState.scrollEdges
        let panel = pc.probePanel
        print("[\(tag)] panel \(NSStringFromRect(frame)) content \(NSStringFromRect(edges.contentFrame))"
              + " visible=\(panel.isVisible) activeSpace=\(panel.isOnActiveSpace) alpha=\(panel.alphaValue)"
              + " occlusion=\(panel.occlusionState.contains(.visible)) level=\(panel.level.rawValue)"
              + " screen=\(NSStringFromRect(screen.frame))")

        func findScrollView(_ view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView { return sv }
            for sub in view.subviews { if let sv = findScrollView(sub) { return sv } }
            return nil
        }
        guard let scroll = findScrollView(pc.probePanel.contentView!) else {
            expect(false, "[\(tag)] found the list's NSScrollView"); return
        }
        let clip = scroll.contentView
        let contentLength = vertical ? edges.contentFrame.height : edges.contentFrame.width
        let viewport = vertical ? clip.bounds.height : clip.bounds.width
        let maxOffset = contentLength - viewport
        expect(maxOffset > 2 * ShelfContentView.endFadeSpan,
               "[\(tag)] nine cards overflow the viewport by more than two fade spans (\(maxOffset))")

        let rect = frame.insetBy(dx: -8, dy: -8).intersection(screen.frame)
        // Flat backdrop one level under the panel, so the glass shows the same thing in
        // every shot of a pair.
        let backdrop = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.backgroundColor = NSColor(calibratedRed: 0.38, green: 0.47, blue: 0.60, alpha: 1)
        backdrop.level = NSWindow.Level(rawValue: pc.probePanel.level.rawValue - 1)
        backdrop.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        backdrop.orderFrontRegardless()
        pc.probePanel.orderFrontRegardless()
        defer { backdrop.orderOut(nil) }
        func shoot(_ name: String) -> URL {
            let topY = screen.frame.maxY - rect.maxY
            let url = outDir.appendingPathComponent(name)
            let t = Process()
            t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            t.arguments = ["-x", "-R", "\(Int(rect.minX)),\(Int(topY)),\(Int(rect.width)),\(Int(rect.height))", url.path]
            try? t.run(); t.waitUntilExit()
            return url
        }
        func scrollTo(_ offset: CGFloat) {
            clip.scroll(to: vertical ? NSPoint(x: 0, y: offset) : NSPoint(x: offset, y: 0))
            scroll.reflectScrolledClipView(clip)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        }
        // Thumbnails arrive asynchronously; settle before the first shot.
        RunLoop.main.run(until: Date().addingTimeInterval(3.5))

        // The list's rectangle inside the shot, in points from the shot's top-left: the panel
        // minus its footer (a 32-tall row under the upright list, a 72-wide cap right of the bar).
        let panelLeft = frame.minX - rect.minX
        let panelTop = rect.maxY - frame.maxY
        let list = vertical
            ? CGRect(x: panelLeft, y: panelTop, width: frame.width, height: frame.height - ShelfScale.scaled(32))
            : CGRect(x: panelLeft, y: panelTop, width: frame.width - ShelfScale.scaled(72), height: frame.height)
        let span = ShelfContentView.endFadeSpan
        // Bands inset 6pt from the panel's sides so the rim and corners stay out of the count.
        let leadBand = vertical
            ? CGRect(x: list.minX + 6, y: list.minY, width: list.width - 12, height: span)
            : CGRect(x: list.minX, y: list.minY + 6, width: span, height: list.height - 12)
        let trailBand = vertical
            ? CGRect(x: list.minX + 6, y: list.maxY - span, width: list.width - 12, height: span)
            : CGRect(x: list.maxX - span, y: list.minY + 6, width: span, height: list.height - 12)

        // Noise floor: two control shots in the same state.
        scrollTo(0)
        edges.probeDisabled = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let noiseA = shoot("\(tag)-noise-a.png")
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let noiseB = shoot("\(tag)-noise-b.png")
        let noise = max(differing(noiseA, noiseB, in: leadBand), differing(noiseA, noiseB, in: trailBand))
        print("[\(tag)] noise floor \(noise) px")
        // Judged as a share of the band, not a count, so the same numbers hold on both edges
        // and both screens (a band is 67600 px on the external upright shelf, 55640 on its
        // bar). A fading band changes 35–75% of its pixels (measured 2026-09-07); a band that
        // is not fading still shows the file-name outlines shifting by up to 45 levels —
        // text loses font smoothing whenever the list's mask stops being trivially opaque —
        // and that comes to about 1.5% of the band at most.
        let scale = CGFloat(NSScreen.mainDisplay()?.backingScaleFactor ?? 2)
        let bandPixels = Int(leadBand.width * leadBand.height * scale * scale)
        let signal = bandPixels / 4
        let quiet = max(bandPixels / 20, noise * 4)

        let positions: [(String, CGFloat, Bool, Bool)] = [
            ("start", 0, false, true),
            ("middle", (maxOffset / 2).rounded(), true, true),
            ("end", maxOffset, true, false),
        ]
        for (name, offset, leadFades, trailFades) in positions {
            scrollTo(offset)
            edges.probeDisabled = true
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let control = shoot("\(tag)-\(name)-control.png")
            edges.probeDisabled = false
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let live = shoot("\(tag)-\(name)-fade.png")
            let overhang = ShelfContentView.overhang(contentFrame: edges.contentFrame,
                                                     viewport: clip.bounds.size,
                                                     axis: vertical ? .vertical : .horizontal)
            let lead = differing(control, live, in: leadBand)
            let trail = differing(control, live, in: trailBand)
            print("[\(tag)] \(name): offset \(offset) overhang \(overhang) lead \(lead) px trail \(trail) px")
            expect(leadFades ? lead >= signal : lead <= quiet,
                   "[\(tag)] \(name): the leading band \(leadFades ? "fades" : "does not fade") (\(lead) of \(bandPixels) px, quiet ≤ \(quiet), signal ≥ \(signal))")
            expect(trailFades ? trail >= signal : trail <= quiet,
                   "[\(tag)] \(name): the trailing band \(trailFades ? "fades" : "does not fade") (\(trail) of \(bandPixels) px, quiet ≤ \(quiet), signal ≥ \(signal))")
        }
        // Scrolled to the end, then most cards removed so the list fits again: the scroll
        // view must re-clamp to the start and both fades must go. Offscreen the clip does not
        // re-clamp, so this can only be judged here (2026-09-07).
        for entry in store.entries.dropFirst(2) { store.remove(entryID: entry.id) }
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        let shrunk = edges.contentFrame
        let shrunkStart = vertical ? shrunk.minY : shrunk.minX
        let after = ShelfContentView.overhang(contentFrame: shrunk, viewport: clip.bounds.size,
                                              axis: vertical ? .vertical : .horizontal)
        print("[\(tag)] shrink-to-fit: panel \(NSStringFromRect(pc.probePanel.frame)) content \(NSStringFromRect(shrunk)) overhang \(after)")
        expect(shrunkStart > -1 && after.leading < 0.5 && after.trailing < 0.5,
               "[\(tag)] shrink-to-fit: two cards left, the list re-clamps to its start and nothing is hidden "
               + "(start \(shrunkStart), overhang \(after))")
        pc.hide(reason: "fade-evidence")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }

    /// Pixels inside `band` (points, shot-relative, top-left origin) that differ between the
    /// two shots by more than 2 levels on any channel. Two, not ten: a card's body sits only
    /// 2–5 levels off the glass around it, and a fade over card body alone (no thumbnail, no
    /// text in the band) is exactly what the middle position shows. The backdrop window keeps
    /// the noise floor at zero, so the low threshold costs nothing.
    static func differing(_ a: URL, _ b: URL, in band: CGRect) -> Int {
        guard let ia = NSBitmapImageRep(data: try! Data(contentsOf: a)),
              let ib = NSBitmapImageRep(data: try! Data(contentsOf: b)) else { return -1 }
        let scale = CGFloat(ia.pixelsWide) / CGFloat(ia.size.width)
        var count = 0
        let x0 = Int(band.minX * scale), x1 = Int(band.maxX * scale)
        let y0 = Int(band.minY * scale), y1 = Int(band.maxY * scale)
        for y in y0..<min(y1, ia.pixelsHigh) {
            for x in x0..<min(x1, ia.pixelsWide) {
                guard let ca = ia.colorAt(x: x, y: y), let cb = ib.colorAt(x: x, y: y) else { continue }
                if abs(ca.redComponent - cb.redComponent) > 0.008
                    || abs(ca.greenComponent - cb.greenComponent) > 0.008
                    || abs(ca.blueComponent - cb.blueComponent) > 0.008 { count += 1 }
            }
        }
        return count
    }
}
