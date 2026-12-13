// Live measurement of panel brightness under real Liquid Glass (2026-08-05).
//
// The strength of a darkening highlight is
// proportional to the panel's own brightness (hairline signal = 0.26 × panel brightness), while
// added white is inversely proportional (0.35 × (255 − panel brightness)); the two cross at
// **panel brightness 146**. NSGlassEffectView cannot be captured offscreen (GPU composited;
// cacheDisplay yields one solid white block), so how bright that panel really is on screen has
// been where all of the risk landed.
//
// If offscreen cannot get it, **go on screen** — without touching the system appearance: giving
// the window its own aqua appearance measures light-mode glass even while the machine is running
// in dark mode. The window sits in a corner of the screen for little more than a second, and the
// capture covers only that small area, leaving the rest of the screen alone.
//
// The key is a **dark** backdrop: light appearance + dark background is the only risky combination
// (Liquid Glass tints adaptively to its background; if it pulls the panel below 146, this darkening
// scheme should fall back to added white). A light backdrop is placed alongside as a control, to
// see how much the adaptation actually moves.

import AppKit

let W: CGFloat = 168, H: CGFloat = 166

@MainActor
func show(backgroundWhite: CGFloat, tag: String, origin: NSPoint) -> NSWindow {
    let win = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: W + 80, height: H + 80)),
                       styleMask: [.borderless], backing: .buffered, defer: false)
    win.appearance = NSAppearance(named: .aqua)      // force light appearance without touching system settings
    win.isOpaque = true
    win.level = .floating
    win.ignoresMouseEvents = true

    let root = NSView(frame: NSRect(x: 0, y: 0, width: W + 80, height: H + 80))
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor(calibratedWhite: backgroundWhite, alpha: 1).cgColor
    win.contentView = root

    if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView(frame: NSRect(x: 40, y: 40, width: W, height: H))
        glass.cornerRadius = 14
        root.addSubview(glass)
    }
    win.orderFrontRegardless()
    return win
}

@main
enum MeasureLiveGlass {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            guard #available(macOS 26.0, *) else {
                print("SKIP  not macOS 26 on this machine; production takes the NSVisualEffectView fallback path")
                exit(0)
            }
            guard let screen = NSScreen.main else { exit(1) }
            // Top-left corner, away from the right edge (where Swoop's own panel lives)
            let y = screen.frame.maxY - (H + 80) - 60
            let darkWin = show(backgroundWhite: 0.12, tag: "dark", origin: NSPoint(x: 60, y: y))
            let lightWin = show(backgroundWhite: 0.98, tag: "light",
                                origin: NSPoint(x: 60 + W + 100, y: y))
            // give the GPU a moment to composite the glass
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))

            // Capture only the strip containing these two windows, leaving the rest of the screen alone.
            // screencapture uses top-left-origin screen coordinates.
            let capY = screen.frame.maxY - y - (H + 80)
            let rect = "60,\(Int(capY)),\(Int(W * 2 + 180)),\(Int(H + 80))"
            let out = NSTemporaryDirectory() + "swoop-live-glass.png"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-R", rect, out]
            try? p.run()
            p.waitUntilExit()
            darkWin.orderOut(nil); lightWin.orderOut(nil)
            print(p.terminationStatus == 0 ? "CAPTURED \(out)" : "FAIL screencapture exit code \(p.terminationStatus)")
            exit(p.terminationStatus == 0 ? 0 : 2)
        }
    }
}
