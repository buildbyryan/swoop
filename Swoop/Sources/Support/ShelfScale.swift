import AppKit

/// Scale factor for the whole shelf geometry — the shelf follows the screen instead
/// of occupying the same fixed number of points on every display.
///
/// Why this exists (2026-08-25)
/// After an external 4K display was attached, the shelf read as "too small". The cause
/// was not font scaling: Swoop uses the same logical points as the menu bar and Finder,
/// and the system's resolution presets treat it the same way. The real cause was that
/// every layout number was **fixed**: the log showed the shelf's frame at 168×166 on both
/// a 1920×1080 and a 1147×745 screen, to the point. That same 168 takes 14.6% of the
/// width on the laptop screen (which runs a larger-text resolution preset) and only
/// 8.75% on the external one — a 40% drop.
///
/// Which screen is the baseline
/// 1147×719 (visible area). The upright width of 168 (2026-08-05) and the bar height of
/// 140 (2026-08-08) were chosen on this screen, and every other tuned visual number was
/// settled on it. **On this screen the factor must be exactly 1.0**; not a pixel may
/// move: those numbers were picked step by step from candidate renders, and the real
/// drop-point data behind the bar's 15pt landing margin was gathered here too (lesson
/// from 2026-08-05: any change to the panel frame must be re-checked for coverage
/// against real drop points). probe6 pins this down.
///
/// Why the diagonal
/// Scaling by width alone blows the cards up on ultra-wide screens (3440×1440 and the
/// like); scaling by height alone leaves the shelf too narrow on wide screens. The
/// diagonal takes both dimensions in, so neither extreme runs away. The external display
/// in daily use (visible area 1920×1050) comes out at 1.617: shelf width 272, 14.2% of
/// the screen width — essentially the 14.6% the laptop screen had.
///
/// Why it only grows, never shrinks
/// The floor is locked at 1.0. Shrinking the shelf on a screen smaller than the baseline
/// runs straight into this project's most expensive lesson: shrinking the panel frame
/// for visual reasons is the number-one cause of lost drops (2026-08-05, measured:
/// shrinking the empty shelf from 166 to 130 sent about 9% of drop points outside the
/// frame, and neither screenshots nor probes could detect it).
///
/// Shape follows `SwoopSettings`: a bare `enum`, **not** `@MainActor`. The readers —
/// `PanelController` / `DragMonitor` / `ItemCardView` — are already on the main actor,
/// so reading a non-isolated static is frictionless; isolating this type would instead
/// force a chain of call sites to follow and block the headless probes' static assertions.
/// Writes happen only in `adopt(_:)`, which is called only from the positioning path on
/// the main actor.
enum ShelfScale {
    /// Visible area of the baseline screen the visual numbers were tuned on. Changing
    /// these two numbers redefines every tuned visual number; leave them alone.
    static let baseWidth: CGFloat = 1147
    static let baseHeight: CGFloat = 719

    /// Grows only, never shrinks; the 2.0 ceiling is a safety cap, not a design intent —
    /// a 6K Pro Display XDR (visible area about 3008×1662) computes to 2.53 and is clamped here.
    static let minFactor: CGFloat = 1.0
    static let maxFactor: CGFloat = 2.0

    /// The factor currently in effect. Updated by `adopt(_:)` when the shelf is positioned
    /// or the screen parameters change.
    ///
    /// Global state on purpose: the shelf lives on the main display only (decided
    /// 2026-08-13), so exactly one factor is in effect at any time, while the constants
    /// that need scaling are spread across SwiftUI views, AppKit views, PanelController
    /// and DragMonitor. Passing instances instead would buy nothing but parameters
    /// threaded through four layers.
    private(set) static var current: CGFloat = {
        #if DEBUG
        // Seam for the render scripts: `SWOOP_SCALE=1.6166` reproduces the external-display
        // look on the laptop. Without it every render-*.swift could only capture the current
        // screen, and what a visual change needs checking on is precisely the other screen.
        // Production goes through `adopt(_:)`, which overrides this initial value.
        if let raw = ProcessInfo.processInfo.environment["SWOOP_SCALE"], let value = Double(raw) {
            // Lock at the same time: the render scripts want "pretend to be on that screen",
            // and the screen the process actually runs on must not override that. Running the
            // base tier with the external display attached would otherwise let the first
            // adopt turn 1.0 into 1.6166.
            locked = true
            return min(max(CGFloat(value), minFactor), maxFactor)
        }
        #endif
        return 1
    }()

    /// Compute the factor for a visible area. Pure function taking an `NSRect` rather than
    /// asking NSScreen itself — the probes feed synthetic sizes to cover both the clamped
    /// and the unclamped side (lesson from 2026-08-08: assertions must not depend on the
    /// screen currently attached).
    static func factor(for visible: NSRect) -> CGFloat {
        guard visible.width > 0, visible.height > 0 else { return 1 }
        let base = (baseWidth * baseWidth + baseHeight * baseHeight).squareRoot()
        let here = (visible.width * visible.width + visible.height * visible.height).squareRoot()
        return min(max(here / base, minFactor), maxFactor)
    }

    /// Update on a screen change / resolution change. Returns whether the factor actually
    /// changed — the caller uses that to decide whether to rebuild the views, because card
    /// sizes and font sizes are baked into the SwiftUI view tree at construction.
    @discardableResult
    static func adopt(_ visible: NSRect) -> Bool {
        #if DEBUG
        // While a probe holds the factor, the real screen must not interfere: otherwise the
        // assertions' expected values drift with whatever display the test machine happens to
        // have attached (seen 2026-08-25 — with an external display attached, a dozen old
        // assertions pinned to 148 / 116 / 140 went red at once while the code was entirely
        // correct). The same thing was learned on 2026-08-08: assertions must not depend on
        // "the current screen"; screen size has to be a parameter.
        if locked { return false }
        #endif
        let next = factor(for: visible)
        guard abs(next - current) > 0.001 else { return false }
        current = next
        return true
    }

    /// Convert a baseline-screen size to the current screen. **Rounded to whole points** —
    /// lesson from 2026-07-22: a fractional frame in either dimension puts the whole window
    /// on a half pixel, and 1-2pt strokes get rendered fuzzy by subpixel interpolation.
    static func scaled(_ value: CGFloat) -> CGFloat {
        (value * current).rounded()
    }

    /// Font sizes are not rounded: SwiftUI accepts fractional sizes, and rounding would
    /// accumulate visible line-spacing jumps once scaled up.
    static func scaledFont(_ size: CGFloat) -> CGFloat {
        size * current
    }

    #if DEBUG
    private static var locked = false

    /// For probes / render scripts: pin the factor; `adopt(_:)` has no effect afterwards.
    /// Production code always goes through `adopt(_:)` and never reaches this.
    static func probeOverride(_ factor: CGFloat) {
        current = min(max(factor, minFactor), maxFactor)
        locked = true
    }

    /// Release the pin so `adopt(_:)` follows the real screen again.
    static func probeUnlock() { locked = false }
    #endif
}
