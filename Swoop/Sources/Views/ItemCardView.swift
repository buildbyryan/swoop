import SwiftUI
import UniformTypeIdentifiers
import QuickLookThumbnailing

/// The circular control at a card's top-right. `.count` doubles as the expand
/// button (badge-as-button, 2026-07-21): tapping the number spreads the stack
/// in place; `.collapse` is the same disc showing a chevron, tapping folds the
/// group back. Position never moves between the two — the affordance and the
/// answer are the same object.
enum CardBadge: Equatable {
    case none
    case count(Int)
    case collapse

    /// Shared geometry for SwiftUI drawing and AppKit hit-testing (ShelfItemNSView).
    /// 20, down from 26 with the 2026-08-05 narrowing: on the smaller thumbnail
    /// the old disc took 18% of the card width and became the loudest thing on
    /// it — the count is a hint, not the subject, and floating controls
    /// must not swamp the content they sit on.
    /// Scaled with the screen like the ✕ / lock discs (2026-09-05: it was a literal 20 while
    /// those two had grown to 29 on the 1.6× display, and the digit inside no longer fit).
    static var diameter: CGFloat { ShelfScale.scaled(20) }
    static var inset: CGFloat { ShelfScale.scaled(2) }
}

/// Pure visuals for one shelf card — hit-testing and dragging live in ShelfItemNSView.
/// Anchor layout (the chosen design): big thumbnail filling the card width, filename
/// centered below, stacks fanned with a count badge.
struct ItemCardView: View {
    /// Card proportions, which now differ by dock edge (since 2026-08-08).
    ///
    /// They did not used to, and the reason they must is structural: on the
    /// bottom edge the CARD HEIGHT IS THE SHELF'S HEIGHT. The bar is
    /// 12 + card + 12, so nothing else can make it shorter. In real
    /// use the bar was still too tall and took too much screen area, while
    /// extra length was fine — and height is the one dimension only the card
    /// controls.
    ///
    /// The upright shelf is deliberately left alone: it works well as it is,
    /// and its card is the one tuned on 2026-08-05 (88-tall thumbnail after a
    /// shrink was measured to cost a 4:3 photo 25% of its area; two-line names
    /// after middle-truncation was found eating whole wide-glyph document titles).
    /// Shrinking it here to keep the two edges identical would undo both.
    struct CardMetrics: Equatable {
        let thumbnailHeight: CGFloat
        /// Lines the name slot reserves. 0 drops the name entirely.
        let nameLines: Int

        var nameSlotHeight: CGFloat { nameLines <= 0 ? 0 : CGFloat(nameLines) * ShelfScale.scaled(16) }
        /// 10 + thumbnail + 8 + name slot + 10, or 10 + thumbnail + 10 with no name.
        var cardHeight: CGFloat {
            ShelfScale.scaled(10) + thumbnailHeight
                + (nameLines > 0 ? ShelfScale.scaled(8) + nameSlotHeight : 0)
                + ShelfScale.scaled(10)
        }

        /// Right edge: unchanged since 2026-08-05. Card 148.
        ///
        /// The 88 has been wrong twice, both times for a reason that sounded
        /// good, so it is worth knowing before touching it. It was first derived
        /// from a content width of 144 — but 144 is the CARD width and the card
        /// spends 10 a side on its own padding, so the zone is 124 wide. Then it
        /// was cut to 76 to "restore the 1.6:1 of a photo", which does not
        /// survive checking: a 16:9 screenshot is width-constrained in both a
        /// 1.41 and a 1.63 zone and renders 124×70 either way, while every shape
        /// narrower than 1.63 genuinely lost area (a 4:3 photo went 117×88 →
        /// 101×76, down 25%). The 12pt it bought back bought nothing: at the
        /// 75%-of-screen cap the shelf showed the same 3 whole cards either way.
        /// 88 is the value on the baseline screen (1147×719); the actual height is that
        /// times the current scale factor (`ShelfScale`). On the baseline screen the factor
        /// is exactly 1.0, and this number does not move.
        static var upright: CardMetrics { CardMetrics(thumbnailHeight: ShelfScale.scaled(88), nameLines: 2) }
        /// Bottom edge: card 116, so the bar stands 140 (picked from six
        /// rendered candidates spanning 116–172). Chosen against real logged drops.
        ///
        /// The landing heights, re-derived properly after the first pass got them
        /// wrong (2026-08-08). Selection rule: a session whose summon
        /// logged `edge=bottom` AND that reached `performDragOperation`, taking
        /// the y of that session's `drag: metrics to=`. Ten immediate samples:
        ///
        ///     32 · 72 · 73 · 77 · 101 · 105 · 108 · 116 · 119 · 125
        ///
        /// so 140 clears every one of them with 15 points to spare, and 124 would
        /// already have missed one.
        ///
        /// Three things the first pass got wrong, kept here so they are not
        /// repeated: **123 is not on this list** — that was a right-edge session
        /// (`edge=right x=835`, panel frame 168×166) thirty seconds before the
        /// edge was switched, and it never landed; 101 and 116 were missed
        /// entirely though they predate the change; and there were eleven
        /// landings, not four.
        ///
        /// An eleventh sample reads 139, and it is deliberately NOT in the list
        /// above or in the probe's array. Its `drag: metrics` line was written
        /// AFTER its `performDragOperation`, and `logTelemetry` reads the mouse
        /// at write time — so 139 is an upper bound on that release, late by up
        /// to the 0.2s poll interval, which at that drag's 1093 pt/s is 219
        /// points of travel. Asserting against it would pin the bar at ≥139 on
        /// the strength of the one sample that cannot be trusted.
        ///
        /// Two limits on the whole set: three of the eleven were recorded on a
        /// 1512×982 display and the rest on 1147×745; and **all eleven were aimed
        /// at a 172-tall shelf**. People aim at the edge they can see, so this
        /// distribution is evidence for 140 being safe today, not a permanent
        /// floor. Re-derive it from fresh logs after a stretch of use at 140.
        ///
        /// Height is the cheap axis to cut here, and that is why this is safe:
        /// the bottom of the screen is a wall, so trimming the bar's DEPTH costs
        /// aim nothing — it only shortens how early a release still lands. Width
        /// is the aiming dimension and it is untouched.
        ///
        /// 116 can be spent two ways, and WHICH way was its own decision
        /// (2026-08-08, both rendered and compared side by side):
        ///   · 72-tall thumbnail + one-line name
        ///   · 56-tall thumbnail + two-line name  ← this one
        /// The first was tried first and dropped, because a one-line
        /// slot re-opens the exact bug the two-line slot was introduced to fix on
        /// 2026-08-05: middle-truncation eats a wide-glyph document title whole
        /// (the CJK equivalent of "A long example document name 2026-08-05.md" came out
        /// as "A long…-08-05.md"; "Another long example file name_final_v3.xlsx" kept
        /// only its first and last few characters). Documents
        /// are precisely the files whose thumbnails cannot be told apart, so the
        /// name is their only channel. A 56-tall thumbnail still reads: all six
        /// shape ratios remain identifiable at that size (rendered and checked).
        /// 56 is the value on the baseline screen (1147×719); the actual height is that
        /// times the current scale factor (`ShelfScale`). On the baseline screen the factor
        /// is exactly 1.0, and the 140-tall bar picked from six candidates does not move.
        static var bar: CardMetrics { CardMetrics(thumbnailHeight: ShelfScale.scaled(56), nameLines: 2) }

        static func forAxis(_ axis: Axis) -> CardMetrics {
            axis == .horizontal ? .bar : .upright
        }

        /// Picture-first cards on the upright shelf (2026-09-14, picked from four rendered
        /// candidates — "the card is as tall as the picture needs").
        ///
        /// A week of logs after build 48: 84 of the 93 files that landed were pictures dragged
        /// out of a chat app, named with long machine-generated IDs. The two-line name slot spent
        /// 40pt of every card on a string with no information in it, and the 88pt zone showed
        /// a phone screenshot 41pt wide. So a single-file picture card drops the name (the
        /// full name stays on hover) and takes the height its picture needs at the zone's
        /// width, between `pictureMinHeight` and `pictureMaxHeight`:
        ///
        ///     phone screenshot 9:19.5   128 (capped) → 59 wide, was 41
        ///     3:4 photo                 128 (capped) → 96 wide, was 66
        ///     4:3 photo                  93         → card 113, was 148
        ///     16:9 window screenshot     70         → card 90, was 148
        ///
        /// A shelf of window screenshots shows five whole cards where it showed three. The
        /// rejected alternative (name gone, zone fixed at 128, card still 148) gained nothing
        /// for landscape pictures — they are width-bound at 124 either way — and left 35pt of
        /// empty card above and below each one.
        ///
        /// Everything that is not a lone picture keeps the tuned 88 + two lines: documents
        /// (the name is their only channel), stacks, folders, and pictures whose size cannot
        /// be read. The bottom bar is untouched — its card height is the bar's height.
        static var pictureMinHeight: CGFloat { ShelfScale.scaled(64) }
        /// 128 on the baseline screen. Defined as "the tuned card minus its padding" rather
        /// than `scaled(128)`: `scaled` rounds each term on its own, so at about a quarter of
        /// the scale factors in [1, 2] a `scaled(128)` zone made the picture card 1–2pt taller
        /// than the tuned card (2026-09-14). This way they are equal at every factor.
        static var pictureMaxHeight: CGFloat { upright.cardHeight - 2 * CardChrome.cardPad }

        /// The picture-card height for a picture of this size, or nil when the rule does not
        /// apply (a stack, not an image, size unreadable). Pure, so the probes can pin it.
        static func pictureHeight(for size: CGSize?) -> CGFloat? {
            guard let size, size.width > 0, size.height > 0 else { return nil }
            let fitted = (CardHeroThumbnail.width * size.height / size.width).rounded()
            return min(max(fitted, pictureMinHeight), pictureMaxHeight)
        }

        static func upright(for entry: ShelfEntry) -> CardMetrics {
            guard !entry.isStack, TypeBadge.isImage(entry.urls[0]),
                  let height = pictureHeight(for: PictureSize.of(entry.urls[0])) else { return .upright }
            return CardMetrics(thumbnailHeight: height, nameLines: 0)
        }

        static func forAxis(_ axis: Axis, entry: ShelfEntry) -> CardMetrics {
            axis == .horizontal ? .bar : upright(for: entry)
        }
    }

    /// Shared geometry for the AppKit chrome that sits on the card (✕ and lock).
    /// The lock used to live at the card's bottom-left and sat on the filename;
    /// it now mirrors ✕ — a disc on the thumbnail, above the name slot.
    enum CardChrome {
        /// The disc under the lock and the ✕. **Both controls share this one definition** —
        /// same 18pt, same white fill, same shadow, only the glyph in the middle differs;
        /// any mismatch reads as "these two are different kinds of thing". The 2026-08-16
        /// check found the lock's disc had an 18% black border and the ✕'s had none: on a
        /// light image the lock disc's edge measured a constant (209,209,209) while the ✕
        /// disc jumped straight from the card background to 255.
        ///
        /// The fix is **to give ✕ the border**, not to take the lock's away: the border is
        /// what keeps a white disc outlined on a light thumbnail, and removing it would let
        /// ✕ dissolve into a white-background image. A functional element's first duty is
        /// to be told apart at a glance; take the higher contrast, not the lower.
        static let discFill = NSColor.white
        static let discBorder = NSColor.black.withAlphaComponent(0.18)
        static let discBorderWidth: CGFloat = 1

        /// Tint for the three-state lock, **taken from this one place by card and footer
        /// alike** (the 2026-08-16 check found each writing its own: the card used
        /// `.controlAccentColor` for both appearances, the footer switched to a separate
        /// hand-written blue in dark).
        ///
        /// The split stays, but its reason is written here and decided by the background
        /// carrying the lock, not improvised on each side: the card's lock sits on a white
        /// disc, where the system accent has enough contrast; the footer's lock sits directly
        /// on the glass, where the system accent blue reaches only about 2.2:1 on tinted dark
        /// glass and has to be lightened to be legible.
        ///
        /// The color encodes only "what happens on tap": unlocked and partially locked both
        /// mean "tapping locks everything" and share the quiet tint; only fully locked — the
        /// one state where a tap **unlocks** — gets the accent.
        enum LockTint {
            /// On a white disc (the card).
            static func onDisc(locked: Bool) -> NSColor {
                locked ? .controlAccentColor : .black.withAlphaComponent(0.75)
            }

            /// Directly on the glass (the footer).
            static func onGlass(locked: Bool, dark: Bool) -> Color {
                guard locked else { return .secondary }
                return accentOnGlass(dark: dark)
            }

            /// The accent for anything drawn straight on the glass (the footer's locked lock and
            /// its Clear): system accent blue reads ~2.2:1 on tinted dark glass, so dark mode
            /// lifts it. One copy — the Clear button used to spell the same value out itself.
            static func accentOnGlass(dark: Bool) -> Color {
                dark ? Color(red: 0.45, green: 0.68, blue: 1.0) : Color.accentColor
            }
        }

        static var controlSize: CGFloat { ShelfScale.scaled(18) }
        static var controlInset: CGFloat { ShelfScale.scaled(2) }
        static var cardPad: CGFloat { ShelfScale.scaled(10) }
        static var thumbToName: CGFloat { ShelfScale.scaled(8) }

        static func nameSlotFrame(in bounds: NSRect, metrics: CardMetrics) -> NSRect {
            guard metrics.nameLines > 0 else { return .zero }
            return NSRect(
                x: cardPad,
                y: cardPad,
                width: max(0, bounds.width - cardPad * 2),
                height: metrics.nameSlotHeight
            )
        }

        static func thumbnailFrame(in bounds: NSRect, metrics: CardMetrics) -> NSRect {
            let nameBlock = metrics.nameLines > 0 ? thumbToName + metrics.nameSlotHeight : 0
            return NSRect(
                x: cardPad,
                y: cardPad + nameBlock,
                width: max(0, bounds.width - cardPad * 2),
                height: metrics.thumbnailHeight
            )
        }

        /// Bottom-**right** of the thumbnail, diagonally opposite ✕ (2026-08-16,
        /// picked from a four-candidate render sheet).
        ///
        /// The corner was chosen for reading, not for area: all three corners cover
        /// exactly the same 10×18 = 180pt² of the thumbnail, because the disc is 18
        /// wide and the zone starts 10pt in from the card edge. What differed is that
        /// at the old bottom-**left** spot the lock sat directly under ✕ on the same
        /// left edge — two identical 18pt white discs in one column, where the top one
        /// deletes the card and the bottom one keeps it. The gap between them was 26pt
        /// on the bar card and 58pt on the upright one; the bar card is the tight case
        /// and the one that decided this.
        ///
        /// Top-right was the other diagonal candidate and is unusable: the stack count
        /// badge already lives there (`ShelfItemNSView.badgeHitRect`), so it would
        /// collide on every multi-file card.
        ///
        /// Vertically above the name slot — the two frames must not intersect, and the
        /// lock must never sit on the filename (2026-08-13, the reason it moved off
        /// the name row in the first place). probe6 pins both.
        static func lockFrame(in bounds: NSRect, metrics: CardMetrics) -> NSRect {
            let thumb = thumbnailFrame(in: bounds, metrics: metrics)
            return NSRect(
                x: bounds.width - controlInset - controlSize,
                y: thumb.minY + controlInset,
                width: controlSize,
                height: controlSize
            )
        }

        static func removeFrame(in bounds: NSRect) -> NSRect {
            NSRect(
                x: controlInset,
                y: bounds.height - controlInset - controlSize,
                width: controlSize,
                height: controlSize
            )
        }
    }
    /// File-type badge on document cards (added 2026-09-05, style picked from a five-way
    /// render sheet).
    ///
    /// Three weeks of shelf logs showed that, apart from images, what lands here is dmg,
    /// md, html, xlsx — files whose QuickLook thumbnail is a blank page, so the
    /// two-line name was the only way to tell them apart. The badge is the uppercase
    /// extension on a pill tinted by file family, pinned to the bottom-left corner of the
    /// fitted QuickLook thumbnail (the image's own corner, not the zone's, so it reads as
    /// part of the file). Images carry the badge too since 2026-09-06 (picked from a six-way
    /// sheet), but on a frosted dark fill instead of a family colour — the convention Photos
    /// uses for its LIVE / HDR marks — so a photo's own colours are not fought with and the
    /// shelf gains no new hue; jpg / png / heic are the formats people actually need to tell
    /// apart before sending. Stacks show a fan and get no badge; a file QuickLook cannot
    /// preview shows its system icon, which already carries the type, and gets none.
    ///
    /// Corners are spoken for: ✕ top-left of the card, stack count top-right of the zone,
    /// lock bottom-right of the zone, this badge bottom-left of the thumbnail. On a document
    /// thumbnail (portrait page, ~66pt wide, centred) the badge and the lock never meet.
    enum TypeBadge {
        /// Uppercase extension, or nil when the badge must not show: no extension, or an
        /// extension too long to fit on the pill. (Images returned nil until 2026-09-06.)
        static func label(for url: URL) -> String? {
            let ext = url.pathExtension
            guard !ext.isEmpty, ext.count <= 5 else { return nil }
            return ext.uppercased()
        }

        /// Images take the frosted fill (`frostedAlpha` of black) rather than a family colour.
        static func isImage(_ url: URL) -> Bool {
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .image)
        }

        /// Black at this alpha over the picture: dark enough for white text on any photo
        /// (the lightest possible ground, white, becomes 0.38 grey → 6.2:1), light enough
        /// that the picture still shows through the pill's edges.
        static let frostedAlpha: Double = 0.62

        /// Fill by file family, as sRGB components. Fixed values on purpose: the badge sits
        /// on white or near-white thumbnails in both appearances, so it does not follow the
        /// appearance. Every fill keeps white 9pt text at ≥ 4.5:1 (the first cut had the
        /// sheet green at 4.2 and the two oranges at 2.8–3.3; probe6 pins the floor).
        static func tintComponents(for ext: String) -> (red: Double, green: Double, blue: Double) {
            switch ext.lowercased() {
            case "pdf": return (0.80, 0.25, 0.22)
            case "xlsx", "xls", "csv", "numbers": return (0.10, 0.48, 0.27)
            case "docx", "doc", "pages", "md", "txt", "rtf": return (0.20, 0.42, 0.80)
            case "pptx", "ppt", "key": return (0.69, 0.33, 0.06)
            case "html", "htm", "webloc": return (0.70, 0.36, 0.03)
            case "zip", "dmg", "pkg", "tar", "gz": return (0.42, 0.42, 0.46)
            default: return (0.45, 0.35, 0.70)
            }
        }

        static func tint(for ext: String) -> Color {
            let c = tintComponents(for: ext)
            return Color(red: c.red, green: c.green, blue: c.blue)
        }

        /// The families the switch above distinguishes, one representative each — so a
        /// probe can walk every fill.
        static let familySamples = ["pdf", "xlsx", "md", "pptx", "html", "zip", "xyz"]

        /// WCAG contrast of white text on this fill.
        static func whiteContrast(for ext: String) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            let c = tintComponents(for: ext)
            let luminance = 0.2126 * lin(c.red) + 0.7152 * lin(c.green) + 0.0722 * lin(c.blue)
            return 1.05 / (luminance + 0.05)
        }
    }

    /// Explicit card width, needed only by the bottom-edge (horizontal) shelf —
    /// in the upright shelf the card simply fills the panel's width. Same number
    /// either way: 168 panel − 12 gutter × 2.
    ///
    /// Width is the one proportion the two edges still share. Height is not, and
    /// deliberately so — see CardMetrics: on the bottom edge the card's height IS
    /// the shelf's height, which is the thing that had to come down.
    static var cardWidth: CGFloat { ShelfScale.scaled(144) }

    let entry: ShelfEntry
    let hovered: Bool
    var selected: Bool = false
    var badge: CardBadge = .none
    /// Defaults to the upright shelf's proportions so every existing call site
    /// keeps exactly the card it had before the bottom edge existed.
    var metrics: CardMetrics = .upright

    var body: some View {
        VStack(spacing: ShelfScale.scaled(8)) {
            ZStack {
                if entry.isStack {
                    stackThumbnails
                } else {
                    CardHeroThumbnail(url: entry.urls[0], height: metrics.thumbnailHeight)
                }
                badgeView
            }
            .frame(maxWidth: .infinity)
            .frame(height: metrics.thumbnailHeight)

            if metrics.nameLines > 0 {
                Text(entry.title)
                    .font(.system(size: ShelfScale.scaledFont(12), weight: .medium))
                // Two lines since the panel narrowed to 168 (2026-08-05).
                // A 124pt slot holds ~9 full-width characters, and middle-truncation
                // ate the entire subject: a CJK title like "A long example document name 2026-08-05.md"
                // came out as "A long…-08-05.md". Documents are exactly the files
                // whose thumbnails cannot be told apart either, so the name was
                // the last channel left — and it was gone.
                    .lineLimit(metrics.nameLines)
                    .truncationMode(.middle)
                // The slot is a fixed number of lines tall, even for a short
                // name. Without it a one-line card is 16pt shorter, its content
                // re-centres, and thumbnails stop lining up down the column.
                    .frame(maxWidth: .infinity, minHeight: metrics.nameSlotHeight,
                           maxHeight: metrics.nameSlotHeight, alignment: .top)
            }
        }
        .padding(ShelfScale.scaled(10))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            // The ring is the ONE selection signal — a 0.01 fill delta reads as
            // nothing and would eat the hover lift on a selected card (found in a screenshot check).
            RoundedRectangle(cornerRadius: ShelfScale.scaled(12))
                .fill(Color.primary.opacity(hovered ? 0.05 : 0.035))
        )
        .overlay(
            // Selection ring: "space previews me". Accent, same radius as the
            // card chrome — the drop-target ring vocabulary at card scale.
            RoundedRectangle(cornerRadius: ShelfScale.scaled(12))
                .strokeBorder(Color.accentColor.opacity(selected ? 0.85 : 0), lineWidth: ShelfScale.scaled(2))
        )
        .help(entry.subtitle)
    }

    private var stackThumbnails: some View {
        ZStack {
            ForEach(Array(entry.urls.prefix(3).enumerated()), id: \.offset) { index, url in
                // Sized off the WIDTH, not the height. The zone is 124 wide by
                // 88 tall, so the spare room is horizontal — capping the fan at
                // `thumbnailHeight − 24` threw it away and left the fan
                // needlessly small (2026-08-05: +49% area for free).
                FileThumbnail(url: url, maxWidth: ShelfScale.scaled(88), maxHeight: metrics.thumbnailHeight - ShelfScale.scaled(10))
                    .rotationEffect(.degrees(Double(index) * 6 - 6))
                    .offset(x: ShelfScale.scaled(CGFloat(index) * 5 - 5), y: ShelfScale.scaled(CGFloat(index) * -2))
            }
        }
    }

    /// Count and collapse share one disc at one position; only the glyph changes.
    /// Card hover nudges it larger and deeper — the "I'm clickable" hint.
    @ViewBuilder private var badgeView: some View {
        switch badge {
        case .none:
            EmptyView()
        case .count(let count):
            badgeDisc {
                // Shrink rather than truncate: at 20pt the disc clips a 3-digit
                // count to "1…", which reads as ONE — a wrong number is worse
                // than a small one (2026-08-05, verified at 100/128/999).
                Text("\(count)")
                    .font(.system(size: ShelfScale.scaledFont(12), weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        case .collapse:
            badgeDisc { Image(systemName: "chevron.up").font(.system(size: ShelfScale.scaledFont(11), weight: .bold)) }
        }
    }

    private func badgeDisc<Glyph: View>(@ViewBuilder glyph: () -> Glyph) -> some View {
        glyph()
            .foregroundStyle(.white)
            .frame(width: CardBadge.diameter, height: CardBadge.diameter)
            .background(Circle().fill(.black.opacity(hovered ? 0.78 : 0.65)))
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .scaleEffect(hovered ? 1.1 : 1)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(CardBadge.inset)
    }
}

/// Placeholder card while the source app writes a promised drop. Same card
/// chrome as a real entry so the arrival swap is a content change, not a layout jump.
struct PendingDropCardView: View {
    let drop: PendingDrop
    var metrics: ItemCardView.CardMetrics = .upright

    var body: some View {
        // Same skeleton as ItemCardView (thumbnail zone + bottom text slot): when
        // the promised files land, the title only changes words, not position.
        VStack(spacing: ShelfScale.scaled(8)) {
            ZStack {
                ProgressView()
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .frame(height: metrics.thumbnailHeight)

            Text(drop.expectedFiles > 1 ? "Receiving \(drop.expectedFiles) files…" : "Receiving…")
                .font(.system(size: ShelfScale.scaledFont(12), weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(max(metrics.nameLines, 1))
                // Same slot as a real card on this edge, so the swap on arrival
                // is a change of words and not a jump. `max(…, 1)` because a
                // placeholder with no words at all would read as a dead tile —
                // the bar's cards drop the FILE name, not this status line.
                .frame(maxWidth: .infinity,
                       minHeight: max(metrics.nameSlotHeight, 16),
                       maxHeight: max(metrics.nameSlotHeight, 16), alignment: .top)
        }
        .padding(ShelfScale.scaled(10))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: ShelfScale.scaled(12))
                .fill(Color.primary.opacity(0.035))
        )
    }
}

/// Single-file cards: the QuickLook preview shows the WHOLE image, scaled to fit
/// the thumbnail zone (2026-07-11: a square image must be seen in full, not
/// width-filled and cropped). Icon fallbacks stay aspect-fit and unclipped.
struct CardHeroThumbnail: View {
    /// panel 168 − 12×2 gutter − 10×2 card padding, on the baseline screen; scales with it.
    /// Until 2026-09-05 this was a literal 124 while the card had grown to 233 on the 1.6×
    /// display, so every thumbnail sat capped at 124 inside a 201-wide zone.
    static var width: CGFloat { ShelfScale.scaled(124) }

    let url: URL
    /// The thumbnail zone's height, which now depends on the dock edge.
    var height: CGFloat = ItemCardView.CardMetrics.upright.thumbnailHeight
    @State private var thumbnail: NSImage?

    var body: some View {
        Group {
            if let thumbnail {
                // The frame is the FITTED size, computed here, not `maxWidth/maxHeight`: with a
                // max frame the view is the whole zone and an overlay aligned to its corner
                // lands beside the picture, not on it — a portrait page is 66 wide in a 124
                // zone, and the badge floated 25pt left of the paper (2026-09-05).
                let fitted = Self.fittedSize(of: thumbnail.size, in: CGSize(width: Self.width, height: height))
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: fitted.width, height: fitted.height)
                    .overlay(alignment: .bottomLeading) { typeBadge(fittedWidth: fitted.width) }
                    // The clip stays on the ZONE, as it always was: on a picture narrower than
                    // the zone (portrait photos, document pages) the arc never reaches the paper,
                    // so those keep square corners. Clipping the fitted frame instead rounds every
                    // thumbnail — a visible change across all cards, so it is
                    // left out here (2026-09-05).
                    .frame(maxWidth: Self.width, maxHeight: height)
                    // 4, not 8: since cards went picture-first, a photo fills the zone, so its
                    // corners sit 10pt inside the card's 12pt arc and 8 read as a second,
                    // non-concentric tile. Strictly concentric would be 2; 4 was picked from
                    // side-by-side renders.
                    .clipShape(RoundedRectangle(cornerRadius: ShelfScale.scaled(4)))
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    // Follows the thumbnail zone. Hard-coded 96 used to overflow
                    // an 88-tall area (2026-08-05) — folders, .dmg, .app
                    // and anything QuickLook cannot render all land here, and
                    // they were coming out LARGER than the photos beside them.
                    // No type badge on this branch: a system file icon already carries
                    // its identity (many print the extension on the icon), and a badge on
                    // top of it read as "PDF PDF" (2026-09-05).
                    .frame(width: height - ShelfScale.scaled(8), height: height - ShelfScale.scaled(8))
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
        .task(id: url) {
            thumbnail = await ThumbnailLoader.thumbnail(for: url, side: max(Self.width, height))
        }
    }

    /// Aspect-fit arithmetic, kept as a pure function so the probe can pin it.
    static func fittedSize(of image: CGSize, in zone: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return zone }
        let scale = min(zone.width / image.width, zone.height / image.height)
        return CGSize(width: (image.width * scale).rounded(), height: (image.height * scale).rounded())
    }

    /// Badge pinned to the fitted image's own corner (not the zone's), so it reads as
    /// part of the file. Only on a QuickLook preview — the white page that documents
    /// render as, which is exactly where the file type is invisible — and, frosted, on a
    /// picture. Nothing for extension-less files or the icon fallback (the branch above).
    /// Below this the picture is too narrow to carry a badge: a phone screenshot fits to 26pt
    /// in the bar card's 56pt zone while the pill needs 25 (43 for HEIC), so the badge covered
    /// the whole picture. The badge exists to say what the file is, and past roughly half the
    /// width it destroys the thumbnail, which answers that same question better.
    ///
    /// Why 42 and not a rounder number. Four real shapes, fitted widths measured through
    /// `fittedSize` on 2026-09-07 (bar zone 56 tall / upright zone 88 tall):
    ///
    ///   phone screenshot 9:19.5   26 / 41
    ///   3:4 photo                 42 / 66
    ///   A4 document page          43 / 68
    ///
    /// 42 is the only cut that drops every phone screenshot on BOTH edges while leaving photos
    /// and document pages alone. 50 also took the bar card's documents (43) — every document
    /// on the bottom-edge shelf lost its badge, which is where the badge earns its keep, since
    /// a document renders as a blank white page. 38 went the other way and let the badge back
    /// onto phone screenshots in the upright shelf (41pt wide), the exact case this rule was
    /// added for.
    static var minimumWidthForBadge: CGFloat { ShelfScale.scaled(42) }

    @ViewBuilder private func typeBadge(fittedWidth: CGFloat) -> some View {
        if fittedWidth >= Self.minimumWidthForBadge, let label = ItemCardView.TypeBadge.label(for: url) {
            TypeBadgeView(label: label, compact: height < ShelfScale.scaled(70),
                          frosted: ItemCardView.TypeBadge.isImage(url))
                .padding(ShelfScale.scaled(4))
        }
    }
}

/// The badge itself: the extension in small caps on a family-tinted pill — or, `frosted`,
/// on translucent black (images). `compact` is the bar card (56-tall zone), where the pill
/// drops one point of size to keep the picture visible.
struct TypeBadgeView: View {
    let label: String
    var compact: Bool = false
    var frosted: Bool = false

    private var fill: Color {
        frosted ? Color.black.opacity(ItemCardView.TypeBadge.frostedAlpha)
                : ItemCardView.TypeBadge.tint(for: label)
    }

    var body: some View {
        Text(label)
            .font(.system(size: ShelfScale.scaledFont(compact ? 8 : 9), weight: .semibold, design: .rounded))
            .tracking(0.3)
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, ShelfScale.scaled(compact ? 3 : 4))
            .padding(.vertical, ShelfScale.scaled(compact ? 1 : 1.5))
            // 4pt: the card's own corner family (card 12, thumbnail 4). 3 was the sharpest
            // corner on the card and read as foreign (2026-09-05).
            .background(RoundedRectangle(cornerRadius: ShelfScale.scaled(4)).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: ShelfScale.scaled(4)).strokeBorder(.white.opacity(0.25), lineWidth: 1))
    }
}

/// Fitted (never cropped) thumbnail for stack fans.
struct FileThumbnail: View {
    let url: URL
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    @State private var thumbnail: NSImage?

    var body: some View {
        Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            .task(id: url) {
                thumbnail = await ThumbnailLoader.thumbnail(for: url, side: max(maxWidth, maxHeight))
            }
    }
}

enum ThumbnailLoader {
    static func thumbnail(for url: URL, side: CGFloat) async -> NSImage? {
        // The shelf lives on the main display (the zero-origin screen). `NSScreen.main` is the
        // screen with the key window — another app's — so on a 1x + 2x pair it picked the
        // wrong density half the time: blurry, or four times the memory.
        let scale = await MainActor.run { (NSScreen.mainDisplay() ?? NSScreen.main)?.backingScaleFactor ?? 2 }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .thumbnail
        )
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else {
            return nil
        }
        return representation.nsImage
    }
}
