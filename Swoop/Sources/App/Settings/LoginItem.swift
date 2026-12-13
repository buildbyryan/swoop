import AppKit
import ServiceManagement

/// "Launch at login", asked of the system every single time.
///
/// The settings window is built once and reused, so a switch that caches its state
/// would keep showing whatever it showed the first time: change the setting in System
/// Settings — or have macOS decline to honour it — and the checkbox would go on
/// claiming it was on. Reading the state from the system on every draw is what keeps
/// the switch honest.
///
/// The other half is that `enabled / not enabled` was never the full
/// truth. macOS has a third answer: **registered, but waiting for the user to
/// approve it** in System Settings → General → Login Items. Collapsing that into
/// a plain checkmark is exactly how a switch ends up ticked for something the
/// user never agreed to.
@MainActor
enum LoginItem {

    enum State: Equatable {
        /// The app really will start at login.
        case on
        /// Not registered at all.
        case off
        /// Registered, but macOS is holding it until the user says yes in
        /// System Settings. Unsigned and ad-hoc-signed builds land here often.
        case awaitingApproval
        /// Running from a location it cannot be registered from (straight out of a
        /// build folder, or a translocated copy).
        case unavailable

        var isOn: Bool { self == .on }
    }

    #if DEBUG
    /// Debug-only: state this row instead of asking the system. Two of the four
    /// answers carry an extra line of explanation, so this row's height depends on
    /// something no build can choose for itself — and a Debug build run out of a
    /// build folder always answers `unavailable`, i.e. the tallest form of the row.
    /// Measuring the window against that would size it for a state the shipped app
    /// never shows. nil asks the system, which is what every non-probe path does.
    nonisolated(unsafe) static var probeForcedState: State?
    #endif

    static var state: State {
        #if DEBUG
        if let forced = probeForcedState { return forced }
        #endif
        return state(for: SMAppService.mainApp.status, bundlePath: Bundle.main.bundlePath)
    }

    /// `.notFound` is also the answer for an app that was simply never registered — not only
    /// for one that cannot be (2026-09-25: the installed app answered it on all 17 launches in
    /// its log, so the switch stayed greyed out and its caption told the user to move an app
    /// that was already in Applications). So it means "unavailable" only when the app is
    /// running from somewhere it cannot be registered from; installed, it is plain "off".
    static func state(for status: SMAppService.Status, bundlePath: String) -> State {
        switch status {
        case .enabled: return .on
        case .notRegistered: return .off
        case .requiresApproval: return .awaitingApproval
        case .notFound: return isInstalledLocation(bundlePath) ? .off : .unavailable
        @unknown default: return .off
        }
    }

    /// /Applications or the user's own ~/Applications. The home folder is read from the user
    /// database, not NSHomeDirectory(): inside the sandbox that is the container.
    static func isInstalledLocation(_ bundlePath: String, home: String? = nil) -> Bool {
        let path = (bundlePath as NSString).standardizingPath
        let userHome = home ?? getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? ""
        return path.hasPrefix("/Applications/")
            || (!userHome.isEmpty && path.hasPrefix(userHome + "/Applications/"))
    }

    /// The system's own words when it last refused a change; nil after a change it accepted.
    /// Shown next to the switch, so a refusal is not mistaken for a switch that does nothing.
    private(set) static var lastRefusal: String?

    /// Human-readable, for the log. The log is the record we debug from, and
    /// "launchatlogin: true" was not enough to tell the three states apart.
    static var stateDescription: String {
        switch state {
        case .on: return "on"
        case .off: return "off"
        case .awaitingApproval: return "awaiting approval in System Settings"
        case .unavailable: return "unavailable (system has no record of this app)"
        }
    }

    /// Returns the state AFTER the attempt — never the value that was asked for.
    /// The caller shows what the system actually did, not what the click meant.
    @discardableResult
    static func set(_ enabled: Bool) -> State {
        do {
            if enabled {
                // Re-registering an already-enabled service throws; clear first.
                if SMAppService.mainApp.status == .enabled {
                    try? SMAppService.mainApp.unregister()
                }
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastRefusal = nil
            SwoopLog.write("launchatlogin: asked for \(enabled ? "on" : "off"), system says \(stateDescription)")
        } catch {
            lastRefusal = error.localizedDescription
            SwoopLog.write("launchatlogin: \(enabled ? "register" : "unregister") FAILED"
                + " (\(error.localizedDescription)); system says \(stateDescription)")
        }
        return state
    }

    /// System Settings → General → Login Items, where an approval is granted.
    static func openSystemSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        guard let url, NSWorkspace.shared.open(url) else {
            SwoopLog.write("launchatlogin: could not open the Login Items settings pane")
            return
        }
        SwoopLog.write("launchatlogin: opened the Login Items settings pane")
    }
}
