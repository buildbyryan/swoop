// Offscreen render of the settings screen → PNG (NSHostingView in an off-screen window +
// cacheDisplay, never shown on screen), for screenshot checks.
//
// It compiles the **real** TriggerRuleSection / TriggerDiagram / SwoopSettings, not inline
// copies — the screenshots must show what ships.
// Only two rows are stubs: the shortcut recorder and the launch-at-login toggle come from SPM
// packages that bare swiftc cannot resolve. The stubs are placed at the real size of the system
// controls, so the row rhythm, whitespace and height budget of the whole screen can still be checked.

import AppKit
import SwiftUI

/// Canvas kept in sync with SettingsView (change one, change the other).
/// The second command-line argument can temporarily override the height, to measure "how tall
/// does the content naturally want to be" — the final height must be a whole number of points
/// (lesson from 2026-07-22: a window frame with a fractional value renders every hairline in the
/// window fuzzy).
/// NOTE: this script canNOT settle the height — it stubs the shortcut recorder and
/// the launch-at-login toggle with look-alikes of slightly different heights, and a
/// canvas taller than the content cannot be read for the content's own height
/// anyway (lesson from 2026-08-07). The height comes from `-SwoopSettingsMeasure` on
/// the real window; this canvas just follows it.
let canvasWidth: CGFloat = 520
let canvasHeight: CGFloat = CommandLine.arguments.count > 2
    ? CGFloat(Double(CommandLine.arguments[2]) ?? 732)
    : 732

struct RenderedSettings: View {
    let autoTrigger: Bool
    let sensitivity: SwoopSettings.Sensitivity
    // 2026-08-07: since the dock edge became selectable, the settings page has an extra
    // segmented-control row and the explanatory copy differs per edge; both edges must render.
    var dockEdge: SwoopSettings.DockEdge = .right

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    // Stub: KeyboardShortcuts.Recorder (SPM)
                    LabeledContent("Summon shortcut") {
                        Text("⌥⌘S")
                            .font(.system(size: 13))
                            .frame(width: 160, height: 22)
                            .background(RoundedRectangle(cornerRadius: 5)
                                .fill(Color.primary.opacity(0.08)))
                    }
                    // Stub for the launch-at-login toggle
                    Toggle("Launch at login", isOn: .constant(false))
                    // Same structure as SettingsView: the caption shares the ROW with its toggle
                    // (one VStack, spacing 6). As a sibling the grouped Form drew a divider above
                    // it and promoted it to a row of its own — this stub did exactly that until
                    // 2026-09-05 and measured 16pt taller than the real window.
                    // Kept word-for-word in sync with the same copy in SettingsView (that section
                    // lives under App/ and bare swiftc cannot compile it, so it has to be
                    // duplicated — change one, change the other).
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Take the keyboard when I summon the shelf", isOn: .constant(false))
                        Text("Space previews the first card right away and ⌘A selects all — "
                             + "but your typing cursor leaves whatever you were writing in. "
                             + "An empty shelf never takes the keyboard.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle("Tap the trackpad when a drag reaches the shelf", isOn: .constant(true))
                }
                TriggerRuleSection(autoTrigger: .constant(autoTrigger),
                                   sensitivity: .constant(sensitivity),
                                   dockEdge: .constant(dockEdge))
            }
            .formStyle(.grouped)

            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 28, height: 28)
                Text("Swoop").font(.system(size: 15, weight: .semibold))
                Text("Version 0.5.0 (14)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
        .frame(width: canvasWidth, height: canvasHeight)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// AppKit decides whether controls draw in the accent or the grey state by "is the window key".
/// An offscreen window is never key, so toggles and segmented controls all draw as inactive grey
/// — which makes it impossible to check whether "the diagram's blue" and "the system control's
/// blue" harmonise, and that is exactly what this window most needs checked. This only fools the
/// drawing; the process is never actually activated (activating would steal the foreground from
/// whoever is using the machine).
final class KeyForcedWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

@main
enum RenderSettings {
    /// ImageRenderer cannot render a Form — measured: the whole block comes out blank and only
    /// the pure-SwiftUI footer renders (2026-07-31). Form(.grouped) is backed by real AppKit-hosted
    /// controls and only draws through a real view hierarchy. Approach: park the window outside
    /// the screen, then cacheDisplay — the same "parked offscreen" trick as the panel's hidden
    /// state; nothing flashes on screen and no screen-recording permission is needed.
    @MainActor
    static func snapshot(_ view: some View, appearance: NSAppearance) -> Data? {
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = NSRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
        host.appearance = appearance

        let window = KeyForcedWindow(contentRect: host.frame, styleMask: [.borderless],
                                     backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        window.isOpaque = true
        // Parked to the right of the main screen: still inside a screen's coordinate space (gets the 2x backing store), but entirely invisible.
        if let screen = NSScreen.main {
            window.setFrameOrigin(NSPoint(x: screen.frame.maxX + 80, y: screen.frame.minY))
        }
        window.orderFrontRegardless()

        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        return rep.representation(using: .png, properties: [:])
    }

    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)   // never in the Dock, never steals the foreground

            let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1
                             ? CommandLine.arguments[1]
                             : URL(fileURLWithPath: #filePath)
                                .deletingLastPathComponent()
                                .deletingLastPathComponent()
                                .deletingLastPathComponent()
                                .appendingPathComponent("screenshots/settings", isDirectory: true)
                                .path)
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            let cases: [(name: String, auto: Bool,
                         level: SwoopSettings.Sensitivity, edge: SwoopSettings.DockEdge)] = [
                ("standard", true, .standard, .right),
                ("sensitive", true, .sensitive, .right),
                ("strict", true, .strict, .right),
                ("off", false, .standard, .right),
                // Bottom edge (2026-08-07): one extra segmented-control row, and both the diagram
                // and the two explanatory paragraphs change, so it must be rendered and checked
                // separately — the right-edge images prove nothing about how the bottom-edge version looks.
                ("bottom-standard", true, .standard, .bottom),
                ("bottom-off", false, .standard, .bottom),
            ]
            let schemes: [(String, NSAppearance.Name, ColorScheme)] = [
                ("light", .aqua, .light),
                ("dark", .darkAqua, .dark),
            ]

            var written = 0
            for (schemeName, appearanceName, scheme) in schemes {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                for item in cases {
                    // NSColor dynamic colours (windowBackgroundColor / controlAccentColor) only
                    // follow the drawing appearance, not SwiftUI's colorScheme — both must be set,
                    // otherwise light accent colours leak into the dark images.
                    let view = RenderedSettings(autoTrigger: item.auto, sensitivity: item.level,
                                                dockEdge: item.edge)
                        .environment(\.colorScheme, scheme)
                        // Without this line SwiftUI draws controls as "window not in front": toggles
                        // and segmented controls are all grey, and it cannot be checked whether the
                        // accent colour clashes with the diagram.
                        .environment(\.controlActiveState, .key)
                    guard let png = snapshot(view, appearance: appearance) else { continue }
                    let url = outDir.appendingPathComponent("settings-\(schemeName)-\(item.name).png")
                    try? png.write(to: url)
                    written += 1
                }
            }
            print("written \(written) png(s) to \(outDir.path)")
            exit(written == cases.count * schemes.count ? 0 : 1)
        }
    }
}
