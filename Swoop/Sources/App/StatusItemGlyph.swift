import AppKit

/// The menu bar glyph, and the two system-behavior contracts it must uphold.
///
/// A file of its own with no dependency on anything else in the project, so the headless
/// probes can compile it — the `StatusItemController` chain pulls in `SettingsView`, which
/// imports KeyboardShortcuts (an SPM package), so that whole chain cannot enter a probe
/// built with bare swiftc. Moving the testable part out beats writing "confirm by reading
/// the code" against code that cannot be tested.
enum StatusItemGlyph {
    /// The menu bar glyph. **Must be a template image** — that is the bit the system relies
    /// on to invert it while the menu is open. From v0.7.9 to v0.8.0 build 35 the icon was a
    /// plain bitmap drawn by the overlay, outside this mechanism, so Swoop was the one icon
    /// in the menu bar that did not highlight when its menu opened.
    static func image(accepting: Bool) -> NSImage? {
        let name = accepting ? "tray.and.arrow.down.fill" : "tray.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Swoop")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    /// Whether this mouse-down should be handed back, untouched, to the system's
    /// status-item button.
    ///
    /// ⌘-drag is the system gesture for rearranging menu bar icons, and that chain relies
    /// on the button's own event tracking; an overlay that overrides `mouseDown` without
    /// calling super swallows it whole (v0.7.9 did exactly that, and Swoop's icon became
    /// the one menu bar icon that could not be moved).
    ///
    /// The test is on the event's modifier flags, **not in hitTest**: in drag and drop ⌘ is
    /// the "force move" modifier, and testing in hitTest would break "⌘-drag a file onto
    /// the icon" entirely (a specified behavior: ⌥ copies, ⌘ moves).
    static func forwardsToSystem(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.contains(.command)
    }
}
