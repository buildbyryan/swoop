import AppKit
import SwiftUI

/// Picture of the trigger rule for the settings screen: a mini screen, the
/// fixed strip along its right edge, and a dashed drag path whose LENGTH grows
/// with the strictness of the tier.
///
/// The path is what moves, because travel distance is what the tiers actually
/// change. An earlier draft widened the strip instead — that would have been a
/// picture of a number the user cannot set, i.e. a lie.
///
/// Rule since 2026-07-31: no units anywhere the user can reach — not in
/// labels, not in help text, and not in the accessibility label either, since
/// that is read aloud. The strip's own geometry is scaled from the real zone;
/// the path lengths are NOT to scale (see `pathLength`).
struct TriggerDiagram: View {
    let level: SwoopSettings.Sensitivity
    let enabled: Bool
    /// Which edge the picture describes. The strip and the drag path both turn
    /// with it — a picture still showing a right-hand strip while the shelf is
    /// docked at the bottom would be teaching the wrong gesture.
    var edge: SwoopSettings.DockEdge = .right

    // Canvas 16:10, the proportions of a real display.
    static let width: CGFloat = 224
    static let height: CGFloat = 140

    /// Strip width to scale: 320 of a 1147-point screen ≈ 28%, snapped to the
    /// 4-point grid the rest of the window uses.
    private let stripWidth: CGFloat = 64
    /// The gaps above and below the strip ARE the corner guard, and they are
    /// drawn to scale: 80 of a 745-point screen is 10.7% at each end, and 16 of
    /// this 140-tall canvas is 11.4%. (An earlier draft used 28 — i.e. 20% —
    /// with a comment claiming that was the true ratio. It was not: the
    /// arithmetic had applied the combined top-and-bottom share to each end
    /// separately. Caught 2026-07-31.)
    private let cornerGap: CGFloat = 16
    private let pathY: CGFloat = 70

    /// Deliberately NOT to scale. The real gates are 4% / 9% / 14% of screen
    /// width, which on a 224-wide canvas is 10 / 20 / 31 points — the shortest
    /// would read as a speck. Enlarged to 36 / 64 / 96 (all on the 4-point
    /// grid), keeping steps of +78% and +50%, both well past the ~25% a
    /// difference needs to be visible at a glance. Two rules hold: strictly
    /// increasing, and the longest start stays inside the canvas.
    private var pathLength: CGFloat {
        switch level {
        case .sensitive: return 36
        case .standard: return 64
        case .strict: return 96
        }
    }

    private var stripMinX: CGFloat { Self.width - 1 - stripWidth }
    private var arrowTipX: CGFloat { stripMinX + 7 }
    private var pathStartX: CGFloat { arrowTipX - pathLength }

    /// Bottom-edge geometry. The zone depth is the same 320 points, but it is now
    /// measured against screen HEIGHT, so it draws shallower than the right strip
    /// draws wide: 320 of a 1080-tall display is 30%, i.e. 40 of this 140 canvas.
    private let stripHeight: CGFloat = 40
    /// Likewise the corner guard now runs along x, where the screen is far wider:
    /// 80 of 1920 is 4.2%, i.e. 8 of this 224 canvas — half the right-edge gap,
    /// and correctly so. (The right edge measures the same 80 against a 745-tall
    /// screen, which is why it gets 16.)
    private let cornerGapX: CGFloat = 8
    private var stripMinY: CGFloat { Self.height - 1 - stripHeight }
    private var arrowTipY: CGFloat { stripMinY + 7 }
    private var pathStartY: CGFloat { arrowTipY - pathLength }
    private var pathX: CGFloat { Self.width / 2 }

    var body: some View {
        Canvas { context, _ in
            let screen = CGRect(x: 0.5, y: 0.5, width: Self.width - 1, height: Self.height - 1)

            context.fill(Path(roundedRect: screen, cornerRadius: 8), with: .color(screenFill))
            context.stroke(Path(roundedRect: screen, cornerRadius: 8),
                           with: .color(screenStroke), lineWidth: 1)

            // Menu bar: the one cue that says "this is a screen, not a box".
            context.fill(
                Path(CGRect(x: 1, y: 8, width: Self.width - 2, height: 1)),
                with: .color(menuBarHairline)
            )

            // Strip, then the drag path: dot at the pick-up point, dashes across,
            // arrow into the strip. Dashes stop SHORT of the strip's edge line and
            // the arrow's flat base sits exactly on it — otherwise the dashes
            // punch a notch through that 1pt line and the arrow straddles it
            // (visible from about 4x; 2026-07-31). Both edges follow the
            // same construction, one axis apart.
            var line = Path()
            var arrow = Path()
            switch edge {
            case .right:
                let strip = CGRect(x: stripMinX, y: cornerGap,
                                   width: stripWidth, height: Self.height - cornerGap * 2)
                context.fill(Path(strip), with: .color(stripFill))
                context.fill(
                    Path(CGRect(x: stripMinX, y: cornerGap, width: 1, height: strip.height)),
                    with: .color(stripEdge)
                )

                line.move(to: CGPoint(x: pathStartX, y: pathY))
                line.addLine(to: CGPoint(x: stripMinX - 2, y: pathY))
                context.fill(
                    Path(ellipseIn: CGRect(x: pathStartX - 2, y: pathY - 2, width: 4, height: 4)),
                    with: .color(pathDot)
                )
                arrow.move(to: CGPoint(x: arrowTipX, y: pathY))
                arrow.addLine(to: CGPoint(x: stripMinX, y: pathY - 3.5))
                arrow.addLine(to: CGPoint(x: stripMinX, y: pathY + 3.5))

            case .bottom:
                let strip = CGRect(x: cornerGapX, y: stripMinY,
                                   width: Self.width - cornerGapX * 2, height: stripHeight)
                context.fill(Path(strip), with: .color(stripFill))
                context.fill(
                    Path(CGRect(x: cornerGapX, y: stripMinY, width: strip.width, height: 1)),
                    with: .color(stripEdge)
                )

                line.move(to: CGPoint(x: pathX, y: pathStartY))
                line.addLine(to: CGPoint(x: pathX, y: stripMinY - 2))
                context.fill(
                    Path(ellipseIn: CGRect(x: pathX - 2, y: pathStartY - 2, width: 4, height: 4)),
                    with: .color(pathDot)
                )
                arrow.move(to: CGPoint(x: pathX, y: arrowTipY))
                arrow.addLine(to: CGPoint(x: pathX - 3.5, y: stripMinY))
                arrow.addLine(to: CGPoint(x: pathX + 3.5, y: stripMinY))
            }
            context.stroke(line, with: .color(pathColor),
                           style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            arrow.closeSubpath()
            context.fill(arrow, with: .color(arrowColor))
        }
        .frame(width: Self.width, height: Self.height)
        // 0.7, not 0.4: the strip and path are ALREADY de-coloured when disabled,
        // so a heavy container fade dims them twice and the picture all but
        // disappears on a dark card — the user can no longer tell what it is
        // they have switched off. Disabled must be lighter than enabled,
        // not invisible.
        .opacity(enabled ? 1 : 0.7)
        .animation(.easeOut(duration: 0.18), value: level)
        .animation(.easeOut(duration: 0.18), value: enabled)
        .animation(.easeOut(duration: 0.18), value: edge)
        // The picture only restates the picker sitting right above it; announcing
        // it again would just be noise, and any wording would have to name a
        // distance out loud.
        .accessibilityHidden(true)
    }

    // MARK: - Colors

    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }

    /// Hue-preserving lift instead of the panel's hard-coded blue: the picker and
    /// the toggle sitting beside this drawing use the REAL accent colour, so a
    /// user running a red or graphite accent would otherwise see two different
    /// "accents" side by side. 0.28 rather than the panel's heavier lift — the
    /// panel is compensating for glass darkening, this surface is opaque.
    private var accent: Color {
        let base = NSColor.controlAccentColor
        guard dark else { return Color(nsColor: base) }
        let lifted = base.usingColorSpace(.sRGB)?.blended(withFraction: 0.28, of: .white)
        return Color(nsColor: lifted ?? base)
    }

    private var screenFill: Color { dark ? Color(white: 1, opacity: 0.075) : Color(white: 0, opacity: 0.055) }
    /// Required in dark mode: a dark rectangle on a dark card vanishes without it.
    private var screenStroke: Color { dark ? Color(white: 1, opacity: 0.18) : Color(white: 0, opacity: 0.14) }
    private var menuBarHairline: Color { dark ? Color(white: 1, opacity: 0.14) : Color(white: 0, opacity: 0.10) }

    /// Switched off, the strip and path lose their colour rather than turning
    /// into a solid grey block — a solid grey would read HEAVIER than the live
    /// state and make the disabled control the loudest thing on the card.
    /// Disabled greys are per-scheme, not one shared number. Measured off the
    /// rendered pixels: a single value that reads correctly on the dark card
    /// (65% of the enabled weight) comes out at 95% on the light card, because
    /// grey-on-white carries almost the same luminance contrast the tinted strip
    /// does, while grey-on-near-black carries far less. Both schemes are tuned to
    /// land near half the enabled weight.
    private func off(_ light: Double, _ darkValue: Double) -> Color {
        Color.primary.opacity(dark ? darkValue : light)
    }

    private var stripFill: Color {
        enabled ? accent.opacity(dark ? 0.26 : 0.20) : off(0.08, 0.13)
    }
    private var stripEdge: Color {
        enabled ? accent.opacity(dark ? 0.70 : 0.55) : off(0.14, 0.22)
    }
    private var pathColor: Color {
        enabled ? accent.opacity(dark ? 0.58 : 0.45) : off(0.12, 0.20)
    }
    private var pathDot: Color {
        enabled ? accent.opacity(dark ? 0.70 : 0.55) : off(0.16, 0.26)
    }
    private var arrowColor: Color {
        enabled ? accent.opacity(dark ? 0.85 : 0.70) : off(0.18, 0.30)
    }
}
