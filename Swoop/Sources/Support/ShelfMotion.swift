import AppKit
import Foundation
import SwiftUI

/// Motion constants and the small pieces of arithmetic behind the shelf's landing and
/// leaving animations (added 2026-09-05). One place, so the probes pin the numbers and the
/// views read them.
///
/// The shelf is on screen for about four seconds per use (three weeks of logs, median), so
/// the two moments that carry its feel are a card landing and a card leaving. Landing: the
/// card slides in through the shelf's open side at 70% size and springs up through a ~6%
/// overshoot to rest — about 0.45 s. Leaving: the card shrinks and fades while the others
/// close the gap, and when the last one goes the empty shelf stays for a beat so "it's empty
/// now" is seen before it slides away.
enum ShelfMotion {

    /// How a card that has just appeared should arrive.
    enum Arrival {
        /// Restored at launch, or a cell SwiftUI rebuilt: no motion at all.
        case settled
        /// A drop that never crossed the shelf (menu-bar icon, Finder service): no direction
        /// to honour, so it springs in place.
        case inPlace
        /// A drop that came through the shelf's open side: slide in from that side.
        case throughOpening
    }

    #if DEBUG
    /// Debug-only: turn motion back on inside a probe. Off by default for the reason below;
    /// the one probe that flips it mounts the real shelf and samples the card's frame while
    /// the spring runs, which is the only way to prove the offset is applied and not merely
    /// computed.
    nonisolated(unsafe) static var probeForceMotion = false
    /// Read once. `ProcessInfo.environment` builds a fresh dictionary on every access, and
    /// `enabled` is read from the shelf's `body` (`leaveAnimation`) on every evaluation.
    private static let probeHomeAbsent = ProcessInfo.processInfo.environment["SWOOP_PROBE_HOME"] == nil
    #endif

    /// Off in headless probes: geometry is measured right after layout, and an animation
    /// in flight would turn every frame assertion into a coin toss.
    static var enabled: Bool {
        #if DEBUG
        return probeForceMotion || probeHomeAbsent
        #else
        return true
        #endif
    }

    /// Landing spring. response 0.38 / damping 0.62 settles in ~0.45 s with one overshoot.
    static let landResponse: Double = 0.38
    static let landDamping: Double = 0.62
    static let landStartScale: CGFloat = 0.7

    /// A card leaving (drag-out, ✕, clear) shrinks and fades while the gap closes.
    static let leaveDuration: Double = 0.2
    static let leaveScale: CGFloat = 0.9
    /// After the last card has left, the empty shelf stays this long before sliding out.
    static let emptyLinger: Double = 0.2
    /// Delay from "last card removed" to the slide-out: let the leave play, then linger.
    static var emptyHideDelay: Double { leaveDuration + emptyLinger }

    /// Bringing a card or the end of the list into view (2026-09-25): short, so it finishes
    /// before the landing spring does.
    static let revealDuration: Double = 0.2

    /// A drop of a file already aboard: that card springs up to 106% and back, about 0.4 s —
    /// the same vocabulary as the landing overshoot, smaller, and with no ring (a ring means
    /// "selected", and during a drag only the shelf's own highlight may light up).
    static let nudgeScale: CGFloat = 1.06
    static let nudgeRise: Double = 0.12
    static let nudgeResponse: Double = 0.3
    static let nudgeDamping: Double = 0.55

    /// A drop's landing point is honoured by cards appearing within this window — promised
    /// drops (browser images) arrive a moment after the pointer let go.
    static let landingWindow: TimeInterval = 3

    /// How far outside its own slot a landing card starts, along the axis the shelf is docked
    /// on. The window is exactly the panel, so the first frames are clipped at its edge — that
    /// is the point: the card reads as coming in THROUGH the opening. Far enough to be
    /// unmistakably directional, short enough that most of the card is inside the whole way.
    ///
    /// Two values because the bar's card is shorter than the upright card is wide (116 against
    /// 144) while its panel is narrower too: at a shared 56 the window would clip a third of
    /// the bar's card against a fifth of the upright's. 47 clips about the same fifth on both.
    static func entryDistance(axis: Axis) -> CGFloat {
        ShelfScale.scaled(axis == .vertical ? 56 : 47)
    }

    /// Where a landing card starts relative to where it rests: outside the shelf's OPEN side —
    /// the side away from the screen edge it is docked to, which is the side the drag came
    /// through. Docked right, cards slide in from the left; docked bottom, they drop in from
    /// above. Level with its own slot on the other axis.
    ///
    /// "Level with its slot" is relative to the shelf, not to the screen. The shelf is centred
    /// on its edge and grows to fit the new card, so during the same 0.2s every card on it —
    /// the arriving one included — also travels 79pt up the screen (128pt at 1.617). That
    /// drift belongs to the shelf getting longer, not to the card's entry, and it moves the
    /// whole stack together; whether the eye reads it that way is a question only a real
    /// screen can answer (noted 2026-09-06; judge it with two or three
    /// cards already aboard, an empty shelf only grows 28pt and hides the effect).
    ///
    /// Picked from five candidates on 2026-09-06, replacing "fly in from the drop point".
    /// Two things were wrong with that one, and the first day of real use hit both. The point
    /// was captured before the shelf grew to fit the new card, and the shelf is centred on its
    /// edge, so its top rose by half a card slot (79pt on the baseline screen, 128pt on a
    /// 1.617 display) between the capture and the flight — every card started that much above
    /// where the pointer actually let go. And even with the point correct, an arrival takes
    /// the LAST slot, so letting go anywhere up the shelf sent it flying downwards. Both read
    /// as "sucked in from the top corner". A constant offset along one axis has no coordinate
    /// that can go stale, which is why this one cannot come back.
    static func entryOffset(axis: Axis) -> CGSize {
        axis == .vertical
            ? CGSize(width: -entryDistance(axis: axis), height: 0)
            : CGSize(width: 0, height: -entryDistance(axis: axis))
    }

    /// One light tap on a Force Touch trackpad the moment a drag reaches the shelf — the
    /// finger is still down, so it can be felt; at the drop itself it has already lifted.
    /// `.alignment` is the system's "snapped to a guide" pattern, which is what this is.
    static func tapTrackpad() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
