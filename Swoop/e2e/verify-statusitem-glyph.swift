// **On-screen** verification of the menu-bar glyph: does it actually invert while the menu is open.
//
// [Why it must run on a real screen]
// "A template image inverts automatically when highlighted" is something AppKit does inside the
// real menu bar; no offscreen pipeline can reproduce it. A probe can only pin "this image's
// isTemplate bit is true" — a necessary condition, not the outcome. Here a status item is created
// in the real menu bar, highlighted and then un-highlighted, the small strip of menu bar it occupies
// is captured each time, and the captures are subtracted per channel. A clear difference = the
// inversion really happened.
//
// [Why this deserves its own verification]
// From v0.7.9 to v0.8.0 build 35 the icon was a plain bitmap drawn by an overlay layer
// (`button.image = nil`) and did not take part in this mechanism — Swoop was the only menu-bar
// icon that opened a menu without highlighting. The fix draws the icon back into the system button,
// which also brought VoiceOver and ⌘-drag reordering back with it (those two are pinned by probe6).
//
// [What it cannot answer]
// Only "are the highlighted and idle states distinguishable on screen". Whether the highlight
// colour is right and consistent with other menu-bar icons needs a look on a real machine — this
// captures only Swoop's own slot, with no neighbouring icons for comparison.
//
// Usage:
//   ./verify-statusitem-glyph.sh

import AppKit

@main
enum VerifyStatusItemGlyph {
    static func main() { MainActor.assumeIsolated { run() } }

    @MainActor
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                         ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath,
                         isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // When the display is asleep the system stops compositing and captured pixels do not count.
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            fputs("SKIP: main display is asleep; the screen is no longer compositing. Wake it and re-run.\n", stderr)
            exit(2)
        }

        let item = NSStatusBar.system.statusItem(withLength: 28)
        guard let button = item.button else { fputs("no button\n", stderr); exit(1) }
        button.image = StatusItemGlyph.image(accepting: false)
        button.imagePosition = .imageOnly

        // Let the menu bar lay it out so the coordinates are final.
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let window = button.window else { fputs("no window\n", stderr); exit(1) }

        // Capture **the whole right half of the menu bar** instead of guessing which slot the icon is in.
        //
        // The first version captured only the icon's slot via `button.window!.frame.minX` and gave
        // two completely different readings on two runs, 21.30 and 0.75 — the second capture was off
        // target: the image showed the highlight background of the neighbouring status item, and this
        // icon was not in the frame at all. The status-item window's frame is unreliable on dual
        // displays anyway (its reported y lies above the main screen's frame), and x shifts with how
        // the icons in the menu bar are arranged. Capture wide, then find the slot that changed from
        // the difference between the two images, and nothing depends on a guess.
        let display = CGDisplayBounds(CGMainDisplayID())
        guard let mainScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) else {
            fputs("no zero-origin screen\n", stderr); exit(1)
        }
        let menuBarHeight = mainScreen.frame.maxY - mainScreen.visibleFrame.maxY
        let shot = CGRect(x: display.midX, y: display.minY,
                          width: display.width / 2, height: menuBarHeight)

        func capture(_ name: String) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-R",
                              "\(Int(shot.minX)),\(Int(shot.minY)),\(Int(shot.width)),\(Int(shot.height))",
                              outDir.appendingPathComponent(name).path]
            try? task.run()
            task.waitUntilExit()
        }

        button.highlight(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        capture("menubar-idle.png")

        button.highlight(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        capture("menubar-highlighted.png")

        button.highlight(false)
        NSStatusBar.system.removeStatusItem(item)

        let report = """
        capture_size=\(Int(shot.width)),\(Int(shot.height))
        menu_bar_height=\(Int(menuBarHeight))
        backdrop_scale=\(mainScreen.backingScaleFactor)
        is_template=\(StatusItemGlyph.image(accepting: false)?.isTemplate ?? false)

        """.replacingOccurrences(of: "        ", with: "")
        try? report.write(to: outDir.appendingPathComponent("geometry.txt"),
                          atomically: true, encoding: .utf8)
        print(report, terminator: "")
        exit(0)
    }
}
