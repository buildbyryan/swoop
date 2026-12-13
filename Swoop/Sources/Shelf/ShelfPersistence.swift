import Foundation

/// Security-scoped bookmark plumbing (persistence across restarts + rename resilience). Sandbox rule:
/// the extension granted at drag-in dies with the process — an app-scoped
/// bookmark is the only durable grant, and it also tracks the file if it is
/// renamed or moved while aboard.
enum ShelfBookmark {
    static func make(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    struct Resolution {
        let url: URL
        let isStale: Bool
    }

    /// `.withoutUI` alone is NOT enough: it only suppresses dialogs — without
    /// `.withoutMounting` the system still synchronously tries to mount the volume
    /// a network/external bookmark points to, blocking the main thread for tens of
    /// seconds at launch or mid-drag. Unmounted volumes must fail fast here; the
    /// caller keeps the file in the snapshot and retries next launch.
    static func resolve(_ data: Data) -> Resolution? {
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else { return nil }
        return Resolution(url: url, isStale: stale)
    }
}

/// Pairs start/stop of security-scoped access. Only bookmark-resolved URLs need a
/// scope (drag-in URLs ride the drop's process-lifetime extension); stop is only
/// legal after a successful start. Reference-counted, not a set: if two entries ever
/// resolve to the same file, removing one must not kill the survivor's live grant.
@MainActor
enum ScopedAccess {
    private static var refCounts: [URL: Int] = [:]

    #if DEBUG
    /// Probe seam: how many times `start` has been asked to open a scope.
    ///
    /// The headless probes run unsandboxed (plain `swiftc`, no entitlements), so
    /// `startAccessingSecurityScopedResource()` returns false there and the real
    /// symptom of a missing scope — `add()` failing to mint a bookmark — cannot be
    /// reproduced. Counting the *attempts* is what is left: it still turns red when
    /// a code path forgets to open the scope at all, which is the mistake that
    /// actually happened (recall, 2026-08-16).
    static var probeStartAttempts = 0
    /// How many URLs currently hold an open scope. Recall opens scopes before it knows
    /// which members will actually land, so it has to close the extras; this is what
    /// lets a probe assert the books balance.
    static var probeOpenCount: Int { refCounts.count }
    #endif

    static func start(_ url: URL) {
        #if DEBUG
        probeStartAttempts += 1
        #endif
        if let count = refCounts[url] {
            refCounts[url] = count + 1
            return
        }
        if url.startAccessingSecurityScopedResource() {
            refCounts[url] = 1
        } else {
            SwoopLog.write("persist: startAccessing FAILED for \(url.lastPathComponent)")
        }
    }

    static func stopIfStarted(_ url: URL) {
        guard let count = refCounts[url] else { return }
        if count > 1 {
            refCounts[url] = count - 1
        } else {
            refCounts[url] = nil
            url.stopAccessingSecurityScopedResource()
        }
    }
}

/// Single source of truth for where Swoop's data lives.
@MainActor
enum SwoopPaths {
    /// Test seam (DEBUG only): headless probes redirect ALL persistence to a
    /// scratch root via SWOOP_APP_SUPPORT. Redirecting $HOME does NOT isolate —
    /// FileManager resolves the real user directory via getpwuid regardless of
    /// the environment (measured on this machine, Darwin 25; probes silently
    /// polluted the real ~/Library/Application Support until this seam existed).
    static var applicationSupport: URL {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
}

/// Shelf snapshot on disk: JSON inside the sandbox container's Application Support,
/// rewritten atomically on every shelf mutation.
@MainActor
enum ShelfPersistence {
    struct Snapshot: Codable {
        var version: Int
        var entries: [ShelfEntry]
    }

    /// Load result. `corrupt` means shelf.json exists but cannot be decoded: the
    /// shelf state is UNKNOWN, not empty — destructive follow-ups keyed on
    /// emptiness (the Drops sweep) must be skipped, or an unreadable manifest
    /// turns into real byte loss for promise-received files.
    struct LoadOutcome {
        var entries: [ShelfEntry]
        var corrupt: Bool
    }

    static let currentVersion = 1

    private static let fileURL: URL = {
        let dir = SwoopPaths.applicationSupport
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("shelf.json")
    }()

    /// True when a shelf.json exists at all — the app has run here before.
    /// Onboarding uses this to tell a genuinely new install from an upgrade (an
    /// already-working shelf must never be greeted with a welcome popup).
    static var snapshotExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    static func load() -> LoadOutcome {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return LoadOutcome(entries: [], corrupt: false)
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let entries = try JSONDecoder().decode(Snapshot.self, from: data).entries
            return LoadOutcome(entries: entries, corrupt: false)
        } catch {
            SwoopLog.write("persist: shelf.json unreadable, starting empty (\(error.localizedDescription))")
            return LoadOutcome(entries: [], corrupt: true)
        }
    }

    static func save(_ entries: [ShelfEntry]) {
        do {
            let data = try JSONEncoder().encode(Snapshot(version: currentVersion, entries: entries))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            SwoopLog.write("persist: save FAILED (\(error.localizedDescription))")
        }
    }
}

/// Last removed batch for File Recall. Separate file so older shelf.json
/// snapshots keep decoding, and a corrupt recall cannot take the shelf down.
@MainActor
enum RecallPersistence {
    private static let fileURL: URL = {
        let dir = SwoopPaths.applicationSupport
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("recall.json")
    }()

    static func load() -> [ShelfEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            return try JSONDecoder().decode([ShelfEntry].self, from: Data(contentsOf: fileURL))
        } catch {
            SwoopLog.write("recall: recall.json unreadable, starting empty (\(error.localizedDescription))")
            return []
        }
    }

    static func save(_ entries: [ShelfEntry]) {
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        do {
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            SwoopLog.write("recall: save FAILED (\(error.localizedDescription))")
        }
    }
}
