import AppKit
import Foundation
import SwiftUI   // DockEdge.axis

/// User-adjustable behavior, read fresh on every access (a settings change must
/// take effect on the very next drag, never at the next launch).
///
/// Shape copied from `SwoopPaths` (ShelfPersistence.swift): a bare `enum`, NOT
/// `@MainActor`. `DragMonitor` and `PanelController` are both main-actor isolated
/// and may read non-isolated statics freely; isolating this type instead would
/// add friction to the headless probe's static assertions for no gain.
enum SwoopSettings {

    /// Edge-trigger sensitivity: ONE axis only — how far the drag must have travelled
    /// before the right-edge zone may summon the shelf.
    ///
    /// Deliberately does NOT include the zone's width. The two are orthogonal
    /// knobs answering different complaints: travel answers "it pops up when I
    /// didn't mean it", zone width answers "it shows up too late". Binding them
    /// to one control would move both when the user only asked for one. Zone
    /// width also carries a structural contract (`edgeZoneWidth >= panel width`,
    /// so anything dropped ON the panel must have crossed the zone), which stays
    /// out of user hands.
    enum Sensitivity: String, CaseIterable {

        case sensitive, standard, strict

        /// Travel gate in points. Grounded in real logged drags, not guessed —
        /// the measured safe window is only (77, 101]:
        ///
        /// - Below 77 the known misfires come back (in-window nudges clustered
        ///   at 36–77 in the cleaned 2026-07-30 sample).
        /// - Above 101 real uses start getting cut: the shortest of today's nine
        ///   summons had travelled exactly 101 when it crossed the zone.
        ///
        /// `standard` 100 sits on the upper rim of that window: 9/9 summoned
        /// with zero delay today, 0/27 real uses harmed in the cleaned history,
        /// 4 of 5 known misfires blocked.
        ///
        /// `strict` 160 delays three of today's nine (travel 101 / 122 / 157);
        /// those sessions' whole-session displacement was 216 / 222 / 375, so
        /// 56 / 62 / 215 points of headroom remained — enough to reach 160
        /// before release. 200 was rejected: headroom collapses to 16 / 22
        /// points ≈ 20 ms at the measured median drag speed (739 pt/s), which
        /// means betting the user releases slower than the panel arrives — the
        /// exact "file sails into the maximised chat window" risk that killed
        /// the first right-edge proposal on 2026-07-30.
        ///
        /// `sensitive` 50 exists for the short drag that starts near the right
        /// edge; the price is readmitting the 50–77 slice of known misfires.
        /// Never 0 — that would remove the gate entirely and bring back the
        /// whole "nudge a file inside a right-hand window" misfire class.
        var minTravel: Double {
            switch self {
            case .sensitive: return 50
            case .standard: return 100
            case .strict: return 160
            }
        }
    }

    /// Which screen edge the shelf docks to (added 2026-08-07). Was cut from the
    /// v0.5.0 settings screen as not worth the surface area; a two-display setup
    /// brought it back with a concrete failure behind it.
    ///
    /// The external 1920 display occupies x 0–1920 and the MacBook screen starts
    /// at exactly x = 1920, so the external display's right edge is not a wall —
    /// a drag aimed at it crosses straight onto the other screen. Measured on the
    /// log: 3 drags during the two-display session, **0 landed**, against 4 of
    /// 4 on a single screen. The bottom edge is a real wall on every display.
    enum DockEdge: String, CaseIterable {
        case right, bottom

        /// The shelf turns sideways at the bottom rather than merely moving there.
        /// Docked at the bottom, the upright 168-wide shelf would present under 9%
        /// of the screen width as a catch area, where the right edge presents ~18%
        /// of the height — it would trade "lands on the wrong screen" for "hard to
        /// aim at". Cards flowing sideways put the area back.
        var axis: Axis { self == .right ? .vertical : .horizontal }
    }

    enum Key {
        static let autoTrigger = "SwoopAutoTriggerEnabled"
        static let sensitivity = "SwoopTriggerSensitivity"
        static let claimKeyboard = "SwoopClaimKeyboardOnSummon"
        static let dockEdge = "SwoopDockEdge"
        static let tapOnCatch = "SwoopTapOnCatch"
    }

    static let defaultSensitivity: Sensitivity = .standard
    static let defaultAutoTrigger = true
    static let defaultClaimKeyboard = false
    /// Right stays the factory edge: it is what every existing install already
    /// does, and it is correct for a single screen.
    static let defaultDockEdge: DockEdge = .right
    /// One trackpad tap when a drag reaches the shelf (2026-09-05). On by default: it is the
    /// "you can let go now" signal, and it is silent on machines without a Force Touch trackpad.
    static let defaultTapOnCatch = true

    /// Factory travel gate. Probes assert against THIS, never the live value:
    /// otherwise the suite's verdict would depend on which tier the person running it
    /// happens to have selected in the settings window.
    static var defaultMinTravel: Double { defaultSensitivity.minTravel }

    // MARK: - Live values

    static var autoTriggerEnabled: Bool {
        get { bool(Key.autoTrigger, default: defaultAutoTrigger) }
        set {
            store(Key.autoTrigger, newValue)
            SwoopLog.write("settings: autoTrigger=\(newValue)")
        }
    }

    static var sensitivity: Sensitivity {
        get {
            guard let raw = string(Key.sensitivity), let value = Sensitivity(rawValue: raw) else {
                return defaultSensitivity
            }
            return value
        }
        set {
            store(Key.sensitivity, newValue.rawValue)
            SwoopLog.write("settings: sensitivity=\(newValue.rawValue) (travel gate \(Int(newValue.minTravel)))")
        }
    }

    static var claimKeyboardOnSummon: Bool {
        get { bool(Key.claimKeyboard, default: defaultClaimKeyboard) }
        set {
            store(Key.claimKeyboard, newValue)
            SwoopLog.write("settings: claimKeyboardOnSummon=\(newValue)")
        }
    }

    static var tapOnCatch: Bool {
        get { bool(Key.tapOnCatch, default: defaultTapOnCatch) }
        set {
            store(Key.tapOnCatch, newValue)
            SwoopLog.write("settings: tapOnCatch=\(newValue)")
        }
    }

    static var dockEdge: DockEdge {
        get {
            guard let raw = string(Key.dockEdge), let value = DockEdge(rawValue: raw) else {
                return defaultDockEdge
            }
            return value
        }
        set {
            store(Key.dockEdge, newValue.rawValue)
            SwoopLog.write("settings: dockEdge=\(newValue.rawValue)")
        }
    }

    /// The gate DragMonitor compares against, in points.
    static var minTravel: Double { sensitivity.minTravel }

    // MARK: - Storage

    /// Registering defaults here rather than in AppDelegate means every process
    /// that compiles this file — the app AND the headless probes — sees the same
    /// factory values without depending on a launch sequence. It also removes
    /// the trap in `UserDefaults.bool(forKey:)` returning false for an unset key,
    /// which would silently ship `autoTrigger` disabled. (Inverting the key name
    /// to dodge that is banned: a `...Disabled` key reads as a double negative in
    /// the log, and the log is the record we debug from.)
    private static let bootstrap: Void = {
        guard !sealed else { return }
        UserDefaults.standard.register(defaults: [
            Key.autoTrigger: defaultAutoTrigger,
            Key.sensitivity: defaultSensitivity.rawValue,
            Key.claimKeyboard: defaultClaimKeyboard,
            Key.dockEdge: defaultDockEdge.rawValue,
            Key.tapOnCatch: defaultTapOnCatch,
        ])
    }()

    /// Headless probes must not read or write the real preference domain.
    /// `SWOOP_APP_SUPPORT` only redirects file persistence, and run-headless.sh's
    /// canary only watches shelf.json and Drops — a dirtied preference domain
    /// would go unnoticed. Reuses the existing `SWOOP_PROBE_HOME` seam rather
    /// than inventing a third isolation switch.
    /// `let`, not a computed property: `minTravel` is read 60 times a second
    /// during a drag, and `ProcessInfo.environment` builds a fresh dictionary on
    /// every access. The environment cannot change inside a running process, so
    /// one evaluation is both correct and free. (Release compiles this to a
    /// constant `false` anyway; the cost was Debug-only, which is exactly the
    /// build used for hand-testing.)
    private static let sealed: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["SWOOP_PROBE_HOME"] != nil
        #else
        return false
        #endif
    }()

    #if DEBUG
    /// Probe-only value injection. Never touches UserDefaults; only consulted in
    /// sealed sessions. Without this the tier and keyboard-rule assertions cannot be written
    /// at all — the probe would have to mutate the user's real preferences.
    nonisolated(unsafe) static var probeOverrides: [String: Any] = [:]

    /// Debug-only: state the multi-display line instead of asking the window
    /// server. `true` pretends a second display is attached, so the render
    /// snapshots can show that copy — it could otherwise only ever be seen by
    /// plugging a monitor in, and it is precisely the state a dual-screen
    /// Mac sits in every day (2026-07-31: it had never been
    /// rendered, and it is a few pixels away from overflowing the window).
    ///
    /// `false` is not redundant with leaving this alone: the developer's own
    /// machine may have two displays plugged in, in which case the single-display
    /// layout cannot be reached at all without an explicit override — and it is
    /// the one every new user sees. nil follows the real screen count.
    nonisolated(unsafe) static var forcedMultiDisplayNote: Bool?
    #endif

    /// Whether the settings screen explains the rightmost-screen rule.
    static var showsMultiDisplayNote: Bool {
        #if DEBUG
        if let forced = forcedMultiDisplayNote { return forced }
        #endif
        return NSScreen.screens.count > 1
    }

    private static func bool(_ key: String, default fallback: Bool) -> Bool {
        _ = bootstrap
        #if DEBUG
        if sealed { return probeOverrides[key] as? Bool ?? fallback }
        #endif
        return UserDefaults.standard.bool(forKey: key)
    }

    private static func string(_ key: String) -> String? {
        _ = bootstrap
        #if DEBUG
        if sealed { return probeOverrides[key] as? String }
        #endif
        return UserDefaults.standard.string(forKey: key)
    }

    private static func store(_ key: String, _ value: Any) {
        #if DEBUG
        if sealed {
            probeOverrides[key] = value
            return
        }
        #endif
        UserDefaults.standard.set(value, forKey: key)
    }
}
