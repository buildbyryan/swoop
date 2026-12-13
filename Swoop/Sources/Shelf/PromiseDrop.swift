import Foundation

/// File-promise landing zone. Promised files (browser image drags, Photos,
/// Mail attachments) are written by the SOURCE app into a Swoop-owned folder in
/// the sandbox container; each drop gets its own subfolder because browsers love
/// promising the same name ("image.jpg") over and over — collisions would
/// silently overwrite an earlier catch.
@MainActor
enum PromiseDrops {
    /// Serial by contract, shared by every receiver in the app: concurrent promise
    /// receipt is a documented NSPasteboard crash source.
    static let receiveQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static let root: URL = {
        var base = SwoopPaths.applicationSupport
        #if DEBUG
        // E2E hermetic rule: `-SwoopEphemeralShelf 1` sessions must not touch the
        // real container — promised files land in a throwaway temp root instead
        // (the real Drops folder is neither written nor swept by test runs).
        if UserDefaults.standard.bool(forKey: "SwoopEphemeralShelf") {
            base = FileManager.default.temporaryDirectory
                .appendingPathComponent("SwoopEphemeralDrops", isDirectory: true)
        }
        #endif
        let dir = base.appendingPathComponent("Drops", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// One fresh subfolder per drop session.
    static func makeDropDirectory() -> URL? {
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            SwoopLog.write("promise: drop directory FAILED (\(error.localizedDescription))")
            return nil
        }
    }

    /// Launch sweep: a drop folder not referenced by the restored snapshot is a
    /// leftover — a dragged-out copy Finder already duplicated, or a receipt cut
    /// short by a crash/quit. Deleting only at launch sidesteps the drag-out race
    /// (Finder may still be copying a large file when the shelf entry disappears).
    /// Never runs in ephemeral (test) sessions.
    static func sweep(keeping keptURLs: [URL]) {
        let fm = FileManager.default
        let rootPath = root.resolvingSymlinksInPath().path
        let referenced = Set(keptURLs.compactMap { url -> String? in
            let canonical = url.resolvingSymlinksInPath()
            guard canonical.path.hasPrefix(rootPath + "/") else { return nil }
            // Drops/<uuid>/file → keep the <uuid> folder name.
            let relative = canonical.path.dropFirst(rootPath.count + 1)
            return relative.split(separator: "/").first.map(String.init)
        })
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        var swept = 0
        for child in children where !referenced.contains(child.lastPathComponent) {
            do {
                try fm.removeItem(at: child)
                swept += 1
            } catch {
                SwoopLog.write("promise: sweep FAILED for \(child.lastPathComponent) (\(error.localizedDescription))")
            }
        }
        if swept > 0 {
            SwoopLog.write("promise: swept \(swept) leftover drop folder(s), kept \(referenced.count)")
        }
    }
}
