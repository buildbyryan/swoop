import Foundation
import os

/// Lightweight logging: unified log for live debugging, plus a plain-text file inside the
/// sandbox container so automated E2E runs (and manual test sessions) can be verified
/// by reading `~/Library/Containers/<bundle-id>/Data/Library/Logs/swoop.log`
/// (Debug build: `app.useswoop.swoop.dev`).
enum SwoopLog {
    // Subsystem for `log stream` filtering. See the identity note in project.yml.
    static let logger = Logger(subsystem: "app.useswoop.swoop", category: "main")

    private static let fileURL: URL = {
        var dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
        #if DEBUG
        // Same isolation seam as SwoopPaths: headless probes must not append to
        // the real user's log either (HOME redirection does not work).
        if let override = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"] {
            dir = URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent("Logs", isDirectory: true)
        }
        #endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("swoop.log")
    }()

    /// Cleaner-proof mirror. Some disk cleaners truncate files under ~/Library/Logs,
    /// so every line is mirrored into Application Support, which is user DATA that
    /// cleaners leave alone.
    private static let mirrorURL: URL = {
        // Self-contained on purpose (SwoopPaths is MainActor-isolated, logging
        // is not); same DEBUG isolation seam as fileURL above.
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"] {
            dir = URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("swoop.mirror.log")
    }()

    static func write(_ message: String) {
        logger.log("\(message, privacy: .public)")
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        append(line, to: fileURL)
        append(line, to: mirrorURL)
    }

    /// O_APPEND at the syscall level: the one code path that can only ever
    /// append. A rewrite fallback is forbidden here — the old
    /// `write(to:atomically:)` fallback silently REPLACED the whole file
    /// (new inode, history gone) whenever the append open failed; probe-proven
    /// destructive, even though the 2026-07-24 loss itself was the external
    /// cleaner. If open fails, drop the line; the unified log still has it.
    private static func append(_ line: String, to url: URL) {
        line.withCString { cstr in
            let fd = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            guard fd >= 0 else { return }
            _ = Darwin.write(fd, cstr, strlen(cstr))
            Darwin.close(fd)
        }
    }
}

/// The process's physical memory footprint — the number Activity Monitor shows as "Memory".
enum MemoryFootprint {
    static var bytes: UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }

    static var megabytesText: String {
        bytes.map { String(format: "%.1fMB", Double($0) / 1_048_576) } ?? "?"
    }
}
