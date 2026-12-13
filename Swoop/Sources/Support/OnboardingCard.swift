import AppKit

/// First-launch welcome card (decided 2026-07-21): the shelf teaches itself. One
/// real PNG lands aboard on the very first regular launch — its face carries the
/// three core moves, and dragging it out (the natural "get rid of this" gesture)
/// performs the product's core loop once. Never shown again: the flag is set the
/// moment the card is materialized, and the file lives in a Drops folder so the
/// launch sweep reclaims it after dismissal.
@MainActor
enum OnboardingCard {
    static let defaultsKey = "SwoopDidOnboard"

    /// Renders the instruction face and writes it into a fresh Drops folder.
    /// Nil on any failure — onboarding silently skips rather than ever blocking
    /// a launch (zero-distraction applies to our own card too).
    static func materialize() -> URL? {
        // Render BEFORE touching disk: a failed render must not leave an empty
        // Drops folder lingering until the next launch sweep.
        guard let png = renderFace(),
              let directory = PromiseDrops.makeDropDirectory() else { return nil }
        let url = directory.appendingPathComponent("Welcome to Swoop.png")
        do {
            try png.write(to: url)
            return url
        } catch {
            SwoopLog.write("onboarding: welcome card write FAILED (\(error.localizedDescription))")
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
    }

    /// 944×560 px (2x of the 472×280 card-thumbnail aspect): calm graphite
    /// gradient, the app's tray glyph, three instruction lines, dismiss hint.
    private static func renderFace() -> Data? {
        let size = NSSize(width: 944, height: 560)
        let image = NSImage(size: size, flipped: false) { rect in
            let gradient = NSGradient(
                starting: NSColor(calibratedRed: 0.16, green: 0.19, blue: 0.26, alpha: 1),
                ending: NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.14, alpha: 1)
            )
            gradient?.draw(in: rect, angle: -90)

            func draw(_ text: String, font: NSFont, color: NSColor, y: CGFloat) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
                ]
                NSAttributedString(string: text, attributes: attributes)
                    .draw(in: NSRect(x: 40, y: y, width: rect.width - 80, height: 70))
            }

            // Type sizes are chosen for the CARD, not the file: the face displays
            // at 236pt wide (2x downscale), so body text needs ~40px here to land
            // at a readable ~10pt on the shelf. Copy is short for the same reason.
            if let glyph = NSImage(
                systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil
            )?.withSymbolConfiguration(.init(pointSize: 64, weight: .light)) {
                let tinted = NSImage(size: glyph.size, flipped: false) { glyphRect in
                    glyph.draw(in: glyphRect)
                    NSColor(calibratedWhite: 1, alpha: 0.9).set()
                    glyphRect.fill(using: .sourceAtop)
                    return true
                }
                // Top inset: the glyph must not graze the card top.
                tinted.draw(in: NSRect(x: (rect.width - 110) / 2, y: 444, width: 110, height: 92))
            }

            draw("Welcome to Swoop", font: .systemFont(ofSize: 54, weight: .semibold),
                 color: .white, y: 360)
            let body = NSFont.systemFont(ofSize: 38, weight: .regular)
            let bodyColor = NSColor(calibratedWhite: 1, alpha: 0.85)
            // Must match the CURRENT trigger rule. The original line, "Drag a
            // file — I slide in by myself", was written for v0.3.0 when any drag
            // summoned the shelf; the 2026-07-31 edge rule made it false, and a
            // new user's very first sentence about the product would have been
            // wrong (drag left, nothing happens, conclude it is broken).
            draw("Drag toward the right edge — I appear", font: body, color: bodyColor, y: 270)
            draw("⌥⌘S  summons the shelf", font: body, color: bodyColor, y: 198)
            draw("Click a card + Space previews", font: body, color: bodyColor, y: 126)
            draw("Drag me out to dismiss", font: .systemFont(ofSize: 30, weight: .medium),
                 color: NSColor(calibratedWhite: 1, alpha: 0.55), y: 34)
            return true
        }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
