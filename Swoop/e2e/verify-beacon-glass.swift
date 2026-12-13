// **On-screen** material verification for the menu-bar drop plate (StatusDropBeacon) —
// offscreen rendering physically cannot answer this question.
//
// [Why it must run on a real screen]
// When an NSVisualEffectView / NSGlassEffectView is captured offscreen via cacheDisplay, the glass
// never samples the content beneath it; the capture is always an opaque slab of fixed brightness.
// So the transparencyProbe in render-drop-beacon.swift reported "not transparent" under **any**
// implementation — it could falsify (a hand-drawn opaque slab is certainly not transparent), but it
// could never prove "this is glass now". To answer "does this plate actually let light through",
// the plate has to be genuinely displayed on screen, the system compositor has to do its work, and
// the pixels have to be read back from the screen.
//
// [How it verifies]
// Put a solid-colour backdrop window in the bottom-right corner of the screen, show the real
// StatusDropBeacon on top of it and take a screencapture; swap the backdrop to a colour of the
// opposite hue and capture again. Subtract the two captures per channel inside the plate body:
//   diff ≈ 0        → the plate is opaque; the backdrop changed and it did not budge = a colour slab
//                     (the state as of v0.8.0 build 35)
//   diff clearly >0 → the backdrop colour really shows through = glass
// The discriminating power of this axis is self-evidencing: the same ruler must read close to 0 on
// "before the change" and clearly non-zero on "after the change". The "before" run is the mutation
// test for this assertion (the hard rule in CONTRIBUTING.md: a new assertion must be
// seen to fail on broken code before it is trusted).
//
// [It is also the only image source for this plate]
// Since 2026-08-25 `render-drop-beacon.swift` has been deleted; every image of the drop plate comes
// from here. Both versions of that offscreen script produced useless images (the 08-16 version drew
// the plate body outside the canvas; the 08-17 rewrite captured nothing but a line of text). The root
// cause: it could not capture the object under test, yet still gave a confident answer. The plate is
// glass, and offscreen `cacheDisplay` does not sample glass, so the only way for it to produce an
// image was to draw a fake plate body itself.
// **An inspection instrument that has to fake its subject in order to work — this project has paid
// for that twice.** Every pixel captured here comes from the real screen: shape, text, shadow,
// translucency, light/dark and the target wash are all captured in one go.
//
// [What this verification cannot answer]
// Whether the plate looks good on a real wallpaper, and its position relative to the
// shelf — this script uses a solid-colour backdrop, not the real desktop, and no menu bar is included.
// "Can the plate overlap the shelf" is pinned by probe6's geometry assertion.
//
// Usage:
//   ./verify-beacon-glass.sh            (compile + run + compare in one step; the source list
//                                        lives there only)

import AppKit

@MainActor
final class Harness {
    let outDir: URL
    let screen: NSScreen
    var backdrop: NSWindow!
    var beacon: StatusDropBeacon!

    init(outDir: URL, screen: NSScreen) {
        self.outDir = outDir
        self.screen = screen
    }

    /// The plate appears in the bottom-right corner of the screen, covering as little as possible
    /// of what the user is looking at.
    ///
    /// The `clamped` case pins the fake icon to the right edge of the screen: `show(under:)` clamps
    /// the plate back inside the screen and the caret ends up offset relative to the plate body —
    /// that piece of geometry is only reached in this case; in the centred case the caret offset is always 0.
    func layout(clamped: Bool) -> (plate: NSRect, capture: NSRect, caretOffset: CGFloat) {
        let iconX = clamped ? screen.frame.maxX - 30 : screen.frame.maxX - 260
        let iconFrame = NSRect(x: iconX, y: screen.frame.minY + 200, width: 28, height: 22)
        beacon = StatusDropBeacon()
        beacon.show(under: iconFrame)
        beacon.alphaValue = 1                       // skip the 0.14s fade-in and go straight to the steady state
        let plate = beacon.frame
        // The backdrop window is 40pt larger than the plate on every side so the whole plate body
        // sits on solid colour; in the case pinned to the right edge the right side would poke out,
        // so clamp it back inside — screencapture cannot grab anything beyond the screen.
        var capture = plate.insetBy(dx: -40, dy: -40)
        capture = capture.intersection(screen.frame)
        // Read the offset production computed itself rather than re-deriving it from the formula
        // here — re-deriving would be self-proof, and a broken clamp inside show() would go unnoticed.
        return (plate, capture, beacon.probeCaretOffset)
    }

    func makeBackdrop(_ rect: NSRect) {
        backdrop = NSWindow(contentRect: rect, styleMask: [.borderless],
                            backing: .buffered, defer: false)
        backdrop.level = .floating                  // below the beacon's .statusBar (25)
        backdrop.isOpaque = true
        backdrop.hasShadow = false
        backdrop.ignoresMouseEvents = true
        backdrop.collectionBehavior = [.canJoinAllSpaces, .stationary]
        backdrop.setFrame(rect, display: true)
    }

    func paint(_ color: NSColor) {
        let view = NSView(frame: NSRect(origin: .zero, size: backdrop.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = color.cgColor
        backdrop.contentView = view
        backdrop.backgroundColor = color
        backdrop.displayIfNeeded()
    }

    /// AppKit's origin is bottom-left, screencapture's is top-left; convert once here.
    func shoot(_ rect: NSRect, to name: String) {
        let topY = screen.frame.maxY - rect.maxY
        let arg = "\(Int(rect.minX)),\(Int(topY)),\(Int(rect.width)),\(Int(rect.height))"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-R", arg, outDir.appendingPathComponent(name).path]
        try? task.run()
        task.waitUntilExit()
    }

    func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

@main
enum VerifyBeaconGlass {
    static func main() { MainActor.assumeIsolated { run() } }

    @MainActor
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let outDir = CommandLine.arguments.count > 1
            ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        guard let screen = NSScreen.mainDisplay() ?? NSScreen.screens.first else {
            fputs("no screen\n", stderr); exit(1)
        }

        // When the display is asleep the system stops compositing, and pixels read back from the
        // screen are meaningless (the animation variant of the same lesson: once the screen sleeps,
        // probe6's three assertions go red while the code is perfectly fine). Skip explicitly rather
        // than give a fake answer that looks like a conclusion.
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            fputs("SKIP: main display is asleep; the screen is no longer compositing, so captured pixels do not count. Wake the display and re-run.\n", stderr)
            exit(2)
        }

        // Warm / cool backdrops: opposite hue and very different brightness, so any translucency leaves a signal between the two captures.
        let warm = NSColor(srgbRed: 0.85, green: 0.35, blue: 0.10, alpha: 1)
        let cool = NSColor(srgbRed: 0.05, green: 0.20, blue: 0.75, alpha: 1)

        var geometry: [String] = []
        for (posName, clamped) in [("centered", false), ("clamped", true)] {
            let harness = Harness(outDir: outDir, screen: screen)
            let (plate, capture, caretOffset) = harness.layout(clamped: clamped)
            harness.makeBackdrop(capture)
            harness.backdrop.orderFrontRegardless()
            harness.beacon.orderFrontRegardless()

            // Light and dark system appearance × target wash on/off. The dark half is mandatory:
            // the plate's base colour and the wash both branch on appearance, so verifying light only verifies half.
            for (schemeName, appearanceName) in [("light", NSAppearance.Name.aqua),
                                                 ("dark", NSAppearance.Name.darkAqua)] {
                harness.beacon.appearance = NSAppearance(named: appearanceName)
                for (stateName, targeted) in [("idle", false), ("targeted", true)] {
                    harness.beacon.setIconTargeted(targeted)
                    for (bgName, color) in [("warm", warm), ("cool", cool)] {
                        harness.paint(color)
                        harness.settle(0.5)          // let the compositor settle the glass
                        harness.shoot(capture, to: "live-\(posName)-\(schemeName)-\(stateName)-on-\(bgName).png")
                    }
                }
            }
            harness.beacon.setIconTargeted(false)

            // Plate position inside the capture (origin at the capture's top-left, logical points; the Python side converts for the Retina scale).
            geometry.append("""
            [\(posName)]
            plate_in_capture=\(Int(plate.minX - capture.minX)),\(Int(capture.maxY - plate.maxY)),\(Int(plate.width)),\(Int(plate.height))
            caret_offset=\(String(format: "%.1f", caretOffset))
            plate_width=\(Int(plate.width))
            """.replacingOccurrences(of: "            ", with: ""))

            harness.beacon.orderOut(nil)
            harness.backdrop.orderOut(nil)
        }

        let text = """
        caret_height=7
        label_band_from_plate_bottom=0,26
        backdrop_scale=\(screen.backingScaleFactor)

        """.replacingOccurrences(of: "        ", with: "") + geometry.joined(separator: "\n") + "\n"
        try? text.write(to: outDir.appendingPathComponent("geometry.txt"),
                        atomically: true, encoding: .utf8)
        print(text, terminator: "")
        exit(0)
    }
}
