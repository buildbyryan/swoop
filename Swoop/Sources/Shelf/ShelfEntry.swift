import Foundation

/// One file aboard the shelf: the last-known URL plus a security-scoped bookmark,
/// created the moment the file lands — the only time the sandbox grant is guaranteed
/// live. The bookmark is what survives restarts and on-disk renames/moves;
/// `bookmark == nil` means creation failed and the file lives for this session only.
struct ShelfFile: Equatable, Codable {
    var url: URL
    var bookmark: Data?
    /// True for files Swoop itself materialized from a file promise into its
    /// container Drops folder. Ownership drives cleanup (the launch sweep deletes
    /// drop folders no longer referenced by the shelf) — never set for drag-in
    /// references, which Swoop must not touch.
    var swoopOwned: Bool
    /// Pin: a locked member stays on the shelf after a successful drag-out.
    /// Manual ✕ / Clear still remove it. Pre-pin snapshots decode as unlocked.
    var locked: Bool

    init(url: URL, bookmark: Data?, swoopOwned: Bool = false, locked: Bool = false) {
        self.url = url
        self.bookmark = bookmark
        self.swoopOwned = swoopOwned
        self.locked = locked
    }

    /// Snapshots from before file-promise support have no `swoopOwned` key — they decode as not-owned.
    /// Pre-pin snapshots have no `locked` key — they decode as unlocked.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(URL.self, forKey: .url)
        bookmark = try container.decodeIfPresent(Data.self, forKey: .bookmark)
        swoopOwned = try container.decodeIfPresent(Bool.self, forKey: .swoopOwned) ?? false
        locked = try container.decodeIfPresent(Bool.self, forKey: .locked) ?? false
    }
}

/// One row on the shelf. A multi-file drop becomes a single stacked entry;
/// URLs are stored by reference — Swoop never copies or moves the underlying files.
struct ShelfEntry: Identifiable, Equatable, Codable {
    let id: UUID
    var files: [ShelfFile]
    /// Expansion bookkeeping: non-nil while this entry is a single-file member of
    /// an expanded stack (all members share one group id). Never persisted — the
    /// snapshot merges members back into one stacked entry (CodingKeys below), so
    /// a restart always comes back collapsed and the on-disk format is unchanged.
    var stackGroup: UUID? = nil

    private enum CodingKeys: String, CodingKey { case id, files }

    init(id: UUID = UUID(), files: [ShelfFile], stackGroup: UUID? = nil) {
        self.id = id
        self.files = files
        self.stackGroup = stackGroup
    }

    var urls: [URL] { files.map(\.url) }

    var isStack: Bool { files.count > 1 }

    enum LockState: Equatable { case unlocked, locked, mixed }

    /// Member-level pin rolled up for the card: a collapsed stack can be mixed.
    var lockState: LockState {
        let lockedCount = files.reduce(0) { $0 + ($1.locked ? 1 : 0) }
        if lockedCount == 0 { return .unlocked }
        if lockedCount == files.count { return .locked }
        return .mixed
    }

    var title: String {
        isStack ? "\(files.count) files" : files[0].url.lastPathComponent
    }

    var subtitle: String {
        if isStack {
            let total = urls.compactMap(Self.fileSize).reduce(0, +)
            return total > 0 ? Self.format(bytes: total) : "Stack"
        }
        let url = files[0].url
        if Self.isDirectory(url) { return "Folder" }
        if let size = Self.fileSize(url) { return Self.format(bytes: size) }
        return ""
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? url.hasDirectoryPath
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return Int64(size)
    }

    private static func format(bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
