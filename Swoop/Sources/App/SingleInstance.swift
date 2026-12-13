import AppKit

/// Only one Swoop at a time (2026-09-25). Two copies would each watch every drag and both
/// shelves would pop; that can happen at login when two login items point at the same app
/// (an old registration under the pre-rename identity, plus a new one).
enum SingleInstance {
    struct Instance: Equatable {
        let pid: pid_t
        let launched: Date?
    }

    /// Whether `me` should step aside. The copy launched first stays; on a tie (or a missing
    /// launch date) the lower pid stays. Deterministic on purpose: two copies started in the
    /// same instant must not both decide to leave.
    static func shouldYield(me: Instance, others: [Instance]) -> Bool {
        others.contains { other in
            guard other.pid != me.pid else { return false }
            if let a = other.launched, let b = me.launched, a != b { return a < b }
            return other.pid < me.pid
        }
    }

    /// True when another copy of this app is already running and should be the one to stay.
    @MainActor
    static func anotherCopyShouldStay() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let current = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != current.processIdentifier && !$0.isTerminated }
        let yield = shouldYield(
            me: Instance(pid: current.processIdentifier, launched: current.launchDate),
            others: others.map { Instance(pid: $0.processIdentifier, launched: $0.launchDate) })
        if yield {
            SwoopLog.write("app: another copy is already running (pid \(others.map(\.processIdentifier))) — this one quits")
        }
        return yield
    }
}
