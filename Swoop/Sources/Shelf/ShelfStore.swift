import AppKit
import Combine

/// One in-flight promised drop — a placeholder card in the UI while the source
/// app writes the promised files. Never persisted: a receipt cut short by quit
/// leaves only stray bytes for the launch sweep, not a ghost card.
struct PendingDrop: Identifiable, Equatable {
    let id: UUID
    var expectedFiles: Int
}

@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var entries: [ShelfEntry] = []
    @Published private(set) var pendingDrops: [PendingDrop] = []

    /// Direct callback for the panel controller (avoids Combine actor-isolation gymnastics;
    /// every mutation already happens on the main actor).
    var onEntriesChanged: (() -> Void)?
    /// A drop brought nothing new: every file in it is already aboard. Gets the matched cards in
    /// shelf order. Drops only (`add(urls:announceDuplicates:)`) — Recall re-adding what is
    /// already there, or a launch restore, stay quiet.
    var onDuplicateDrop: (([UUID]) -> Void)?
    /// When each card arrived this session, for the duplicate log line ("aboard 3s"). Not
    /// persisted: a card restored at launch simply has no arrival time.
    private var arrivedAt: [UUID: Date] = [:]

    /// Files whose bookmarks failed to resolve at launch — typically an unplugged
    /// external drive or unreachable share, NOT proof the file is gone. Invisible in
    /// the UI but preserved in every snapshot rewrite and retried next launch: an
    /// unplugged disk must never mean silent data loss. Keyed by owning entry id;
    /// wholly-unavailable entries keep their own row in `unavailableEntries`.
    private var unavailableFiles: [UUID: [ShelfFile]] = [:]
    private var unavailableEntries: [ShelfEntry] = []

    /// E2E/screenshot sessions launch with `-SwoopEphemeralShelf 1`: never read or
    /// write the persisted shelf, so automated runs stay hermetic and the real
    /// shelf contents survive test sweeps untouched. Public so launch-time flows
    /// (onboarding) can keep hermetic sessions deterministic too.
    let ephemeral: Bool

    /// Per-drop receipt bookkeeping for file promises. Keyed by PendingDrop id.
    private struct ReceiptState {
        var outstanding: Int
        var landed: [URL] = []
        let directory: URL
        var watchdog: DispatchWorkItem?
    }
    private var receipts: [UUID: ReceiptState] = [:]
    /// Drops the user explicitly cleared while still receiving: files landing
    /// afterwards are deleted on arrival instead of resurrecting as cards
    /// (NSFilePromiseReceiver has no cancel API — this is the next best thing).
    private var abandonedDrops: Set<UUID> = []
    /// Every receipt that already finished (timeout or completion). Clear All
    /// folds these into `abandonedDrops` so a file trickling in from BEFORE the
    /// clear cannot resurrect as a card minutes after the user emptied the shelf.
    private var closedDrops: Set<UUID> = []
    /// A source that stops delivering mid-receipt (browser quit, network stall)
    /// must not leave a spinner card forever; files landing after the timeout are
    /// still caught by the late-arrival path in `promiseFileLanded`.
    /// var, not let: headless probes inject a short timeout to drive this path.
    static var receiptTimeout: TimeInterval = 180

    var totalFileCount: Int { entries.reduce(0) { $0 + $1.files.count } }

    /// What the footer shows: landed files plus files still being received.
    var displayFileCount: Int {
        totalFileCount + pendingDrops.reduce(0) { $0 + $1.expectedFiles }
    }

    /// Empty as far as the panel is concerned: no cards at all, placeholders included.
    var isVisiblyEmpty: Bool { entries.isEmpty && pendingDrops.isEmpty }

    /// Last removed batch (drag-out of unlocked members, ✕, or Clear). One step only.
    private(set) var lastRecall: [ShelfEntry] = []
    var canRecall: Bool { !lastRecall.isEmpty }

    init() {
        #if DEBUG
        ephemeral = UserDefaults.standard.bool(forKey: "SwoopEphemeralShelf")
        #else
        ephemeral = false
        #endif
        if ephemeral {
            SwoopLog.write("persist: ephemeral mode, restore skipped")
        } else {
            restore()
        }
    }

    /// Shelf-wide pin rolled up for the footer: mixed if any file disagrees.
    var shelfLockState: ShelfEntry.LockState {
        let files = entries.flatMap(\.files)
        let lockedCount = files.reduce(0) { $0 + ($1.locked ? 1 : 0) }
        if files.isEmpty || lockedCount == 0 { return .unlocked }
        if lockedCount == files.count { return .locked }
        return .mixed
    }

    /// Lock or unlock every file on the shelf. Mixed / unlocked → lock all;
    /// fully locked → unlock all. Empty shelf is a no-op.
    func toggleLockAll() {
        guard !entries.isEmpty else { return }
        let lock = shelfLockState != .locked
        for i in entries.indices {
            for j in entries[i].files.indices {
                entries[i].files[j].locked = lock
            }
        }
        SwoopLog.write("shelf: \(lock ? "locked" : "unlocked") all \(totalFileCount) file(s)")
        persist()
        onEntriesChanged?()
    }

    /// Lock or unlock every member of a card. Mixed / unlocked → lock all;
    /// fully locked → unlock all. Member-level pin is the source of truth.
    func toggleLock(entryID: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return }
        let lock = entries[index].lockState != .locked
        for i in entries[index].files.indices {
            entries[index].files[i].locked = lock
        }
        SwoopLog.write("shelf: \(lock ? "locked" : "unlocked") \"\(entries[index].title)\"")
        persist()
        onEntriesChanged?()
    }

    func setLocked(_ locked: Bool, entryID: UUID, fileIndex: Int? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return }
        if let fileIndex {
            guard entries[index].files.indices.contains(fileIndex) else { return }
            entries[index].files[fileIndex].locked = locked
        } else {
            for i in entries[index].files.indices {
                entries[index].files[i].locked = locked
            }
        }
        persist()
        onEntriesChanged?()
    }

    func add(urls: [URL], swoopOwned: Bool = false, announceDuplicates: Bool = false) {
        // Bookmark-refresh the whole shelf first so dedupe compares live paths —
        // a file renamed on disk while aboard must not slip in as a second entry.
        refreshAllResolvedURLs()
        // Symlink-insensitive identity: bookmark resolution returns /private/tmp
        // where the drop delivered /tmp. resolvingSymlinksInPath() maps BOTH forms
        // to the same string (it strips /private), so every comparison site — here,
        // refreshEntry, restore dedupe — normalizes both sides with it; otherwise
        // the first drag-out of a /tmp|/var file is misjudged as a rename.
        var owner: [String: UUID] = [:]
        for entry in entries {
            for url in entry.urls { owner[url.resolvingSymlinksInPath().path] = entry.id }
        }
        let incoming = urls.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        let fresh = incoming.filter { owner[$0.path] == nil }
        guard !fresh.isEmpty else {
            // Which card it hit, how long that card has been aboard, and how old the file is
            // (2026-09-25). Ten days of logs could not tell "dragged the same picture again"
            // from "the source app handed over a file other than the one under the pointer"; the file's
            // age separates a fresh download from a cached one, and the session's
            // `drag: metrics` line already carries where the drag started.
            let hitIDs = entries.map(\.id).filter { id in incoming.contains { owner[$0.path] == id } }
            let detail = hitIDs.map { id -> String in
                let index = entries.firstIndex { $0.id == id } ?? 0
                let aboard = arrivedAt[id].map { " aboard " + Self.ageText(Date().timeIntervalSince($0)) } ?? ""
                return "#\(index + 1) of \(entries.count) \"\(entries[index].title)\"\(aboard)"
            }
            let ages = incoming.map { Self.fileAge(of: $0).map(Self.ageText) ?? "?" }
            SwoopLog.write("shelf: add skipped, all \(urls.count) url(s) already on shelf — matched "
                           + detail.joined(separator: ", ") + " file age [\(ages.joined(separator: ", "))]")
            if announceDuplicates { onDuplicateDrop?(hitIDs) }
            return
        }
        let files = fresh.map { url -> ShelfFile in
            let bookmark = ShelfBookmark.make(for: url)
            if bookmark == nil {
                SwoopLog.write("persist: bookmark FAILED for \(url.lastPathComponent) — session-only entry")
            }
            return ShelfFile(url: url, bookmark: bookmark, swoopOwned: swoopOwned)
        }
        let arrival = ShelfEntry(files: files)
        entries.append(arrival)
        arrivedAt = arrivedAt.filter { id, _ in entries.contains { $0.id == id } }
        arrivedAt[arrival.id] = Date()
        SwoopLog.write("shelf: added \(fresh.count) file(s) [\(fresh.map(\.lastPathComponent).joined(separator: ", "))] entries=\(entries.count)")
        // Its own line: the usage scripts anchor `entries=N` at the end of the one above.
        SwoopLog.write("shelf: file age [\(fresh.map { Self.fileAge(of: $0).map(Self.ageText) ?? "?" }.joined(separator: ", "))]")
        persist()
        onEntriesChanged?()
    }

    /// Seconds since the file was last modified, from a bare `stat(2)` (learned 2026-09-14:
    /// never `resourceValues`, which caches per URL).
    static func fileAge(of url: URL, now: Date = Date()) -> TimeInterval? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        let modified = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        return max(0, now.timeIntervalSince1970 - modified)
    }

    /// Short human age for log lines: 12s, 4.5m, 3.2h, 2.1d.
    static func ageText(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: return "\(Int(seconds))s"
        case ..<3600: return String(format: "%.1fm", seconds / 60)
        case ..<86400: return String(format: "%.1fh", seconds / 3600)
        default: return String(format: "%.1fd", seconds / 86400)
        }
    }

    // MARK: - Snippet drops (text / web URL / raw image data)

    /// Materialize a non-file drag into Swoop-owned files and shelve them —
    /// a multi-item drag (several bookmarks, several images) lands as one
    /// entry, same as a multi-select file drop. Returns false when
    /// nothing could be written (drop snaps back).
    @discardableResult
    func addSnippet(_ payload: SnippetPayload) -> Bool {
        let urls: [URL]
        switch payload {
        case .text(let strings):
            urls = strings.compactMap { SnippetDrops.materialize(text: $0) }
        case .webURL(let links):
            urls = links.compactMap { SnippetDrops.materialize(webURL: $0.url, title: $0.title) }
        case .image(let images):
            urls = images.compactMap { SnippetDrops.materialize(imageData: $0.data, uti: $0.uti) }
        }
        guard !urls.isEmpty else { return false }
        add(urls: urls, swoopOwned: true)
        return true
    }

    // MARK: - File-promise receipt

    /// Kick off receipt of a promised drop (browser image, Photos item, Mail
    /// attachment). The source app writes the files; until every reader callback
    /// fires, the drop is a placeholder card. Returns false when the landing
    /// zone cannot be created (disk full) — the panel then rejects the drop so
    /// the system plays the snap-back animation instead of a silent fake accept.
    @discardableResult
    func receivePromises(_ receivers: [NSFilePromiseReceiver]) -> Bool {
        guard !receivers.isEmpty, let directory = PromiseDrops.makeDropDirectory() else { return false }
        // fileNames is usually populated at drop time; an empty list still delivers
        // at least one reader callback.
        let expected = receivers.reduce(0) { $0 + max($1.fileNames.count, 1) }
        let dropID = beginPendingDrop(expectedFiles: expected, directory: directory)
        for receiver in receivers {
            receiver.receivePromisedFiles(
                atDestination: directory,
                options: [:],
                operationQueue: PromiseDrops.receiveQueue
            ) { [weak self] url, error in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.promiseFileLanded(dropID: dropID, url: url, error: error)
                    }
                }
            }
        }
        return true
    }

    /// Internal seam (probe-drivable): registers the placeholder and starts the watchdog.
    func beginPendingDrop(expectedFiles: Int, directory: URL) -> UUID {
        let pending = PendingDrop(id: UUID(), expectedFiles: expectedFiles)
        receipts[pending.id] = ReceiptState(outstanding: expectedFiles, directory: directory)
        pendingDrops.append(pending)
        SwoopLog.write("promise: receiving \(expectedFiles) file(s) into \(directory.lastPathComponent)")
        armWatchdog(dropID: pending.id)
        onEntriesChanged?()
        return pending.id
    }

    /// Internal seam (probe-drivable): one promised file finished writing (or failed).
    func promiseFileLanded(dropID: UUID, url: URL, error: Error?) {
        guard var state = receipts[dropID] else {
            if abandonedDrops.contains(dropID) {
                // User cleared the shelf mid-receipt: honor the intent, drop the bytes.
                if error == nil {
                    try? FileManager.default.removeItem(at: url)
                    SwoopLog.write("promise: landed after Clear All, deleted \(url.lastPathComponent)")
                }
                return
            }
            // Receipt already closed (timeout, or a source delivering more files than
            // it promised) — bytes the user dragged must still make the shelf. The
            // fileExists check keeps a timed-out source that wrote into an already
            // unlinked file from becoming a ghost card.
            if error == nil, FileManager.default.fileExists(atPath: url.path) {
                SwoopLog.write("promise: late arrival \(url.lastPathComponent), adding standalone")
                add(urls: [url], swoopOwned: true)
            }
            return
        }
        if let error {
            SwoopLog.write("promise: receive FAILED for \(url.lastPathComponent) (\(error.localizedDescription))")
        } else {
            state.landed.append(url)
            SwoopLog.write("promise: landed \(url.lastPathComponent)")
        }
        state.outstanding -= 1
        receipts[dropID] = state
        if state.outstanding <= 0 {
            finishPendingDrop(dropID)
        } else {
            armWatchdog(dropID: dropID)
        }
    }

    private func armWatchdog(dropID: UUID) {
        guard var state = receipts[dropID] else { return }
        state.watchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.receipts[dropID] != nil else { return }
                SwoopLog.write("promise: receipt timed out, finishing with what landed")
                self.finishPendingDrop(dropID)
            }
        }
        state.watchdog = item
        receipts[dropID] = state
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.receiptTimeout, execute: item)
    }

    private func finishPendingDrop(_ dropID: UUID) {
        guard let state = receipts.removeValue(forKey: dropID) else { return }
        state.watchdog?.cancel()
        closedDrops.insert(dropID)
        pendingDrops.removeAll { $0.id == dropID }
        guard !state.landed.isEmpty else {
            if state.outstanding > 0 {
                // Timed out with readers still pending: the source may be writing
                // into this folder RIGHT NOW — deleting it here loses the user's
                // bytes. Leave it; a file that still lands is caught
                // by the late-arrival path, true leftovers go to the launch sweep.
                SwoopLog.write("promise: drop timed out empty, folder left for sweep")
            } else {
                // Every reader reported (all failures): nobody is writing, safe to delete.
                try? FileManager.default.removeItem(at: state.directory)
                SwoopLog.write("promise: drop ended empty, folder removed")
            }
            onEntriesChanged?()
            return
        }
        add(urls: state.landed, swoopOwned: true)
    }

    // MARK: - Stack expansion (badge-as-button, 2026-07-21)

    /// Split a stacked entry into adjacent single-file entries sharing a group id.
    /// Purely structural: every member IS a normal entry, so drag-out, ✕, preview
    /// and multi-select work on it with zero special cases. The first member keeps
    /// the original entry id so per-entry bookkeeping (selection, ghost files)
    /// stays attached across the split.
    func expandStack(entryID: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }),
              entries[index].isStack, entries[index].stackGroup == nil else { return }
        let entry = entries[index]
        let group = UUID()
        let members = entry.files.enumerated().map { offset, file in
            ShelfEntry(id: offset == 0 ? entry.id : UUID(), files: [file], stackGroup: group)
        }
        entries.replaceSubrange(index...index, with: members)
        SwoopLog.write("stack: expanded \"\(entry.title)\" into \(members.count) cards")
        onEntriesChanged?()
    }

    /// Merge the remaining members of an expanded group back into one stacked
    /// entry, at the first member's position. Ghost files parked on any member
    /// follow into the merged entry.
    func collapseStack(groupID: UUID) {
        let members = entries.filter { $0.stackGroup == groupID }
        guard let first = members.first,
              let index = entries.firstIndex(where: { $0.id == first.id }) else { return }
        let merged = ShelfEntry(id: first.id, files: members.flatMap(\.files))
        let strayGhosts = members.dropFirst()
            .compactMap { unavailableFiles.removeValue(forKey: $0.id) }
            .flatMap { $0 }
        if !strayGhosts.isEmpty { unavailableFiles[merged.id, default: []] += strayGhosts }
        entries.removeAll { $0.stackGroup == groupID }
        entries.insert(merged, at: min(index, entries.count))
        SwoopLog.write("stack: collapsed \(members.count) cards into \"\(merged.title)\"")
        onEntriesChanged?()
    }

    /// Badge tap router: a stack expands, a group member collapses its group.
    func toggleStack(entryID: UUID) {
        guard let entry = entries.first(where: { $0.id == entryID }) else { return }
        if let group = entry.stackGroup {
            collapseStack(groupID: group)
        } else if entry.isStack {
            expandStack(entryID: entryID)
        }
    }

    /// A group whittled down to one member is no longer a stack — clear the mark
    /// so its collapse badge disappears and it reads as the plain card it now is.
    private func dissolveSingletonGroups() {
        var counts: [UUID: Int] = [:]
        for entry in entries {
            if let group = entry.stackGroup { counts[group, default: 0] += 1 }
        }
        for index in entries.indices {
            if let group = entries[index].stackGroup, counts[group] == 1 {
                entries[index].stackGroup = nil
            }
        }
    }

    /// Removing a card normally buries its unavailable ghosts with it. But an
    /// expanded-stack member is one FILE, not the whole entry — ghosts riding the
    /// removed member's id must move to a surviving member, or one drag-out would
    /// silently drop the unplugged-disk references the whole store promises to
    /// keep (2026-07-21). Only when no member survives do ghosts go.
    private func reparentGhosts(of removed: ShelfEntry) {
        guard let ghosts = unavailableFiles.removeValue(forKey: removed.id) else { return }
        if let group = removed.stackGroup,
           let heir = entries.first(where: { $0.stackGroup == group }) {
            unavailableFiles[heir.id, default: []] += ghosts
        }
    }

    func remove(entryID: UUID) {
        remove(entryIDs: [entryID], recordRecall: true)
    }

    /// Multi-select drag-out of a whole card, or explicit ✕. Use
    /// `settleDragOut` when lock should keep members aboard.
    func remove(entryIDs: [UUID]) {
        remove(entryIDs: entryIDs, recordRecall: true)
    }

    func remove(entryIDs: [UUID], recordRecall: Bool) {
        let victims = Set(entryIDs)
        let removed = entries.filter { victims.contains($0.id) }
        guard !removed.isEmpty else { return }
        entries.removeAll { victims.contains($0.id) }
        removed.flatMap(\.urls).forEach(ScopedAccess.stopIfStarted)
        removed.forEach(reparentGhosts)
        dissolveSingletonGroups()
        if recordRecall { replaceRecall(with: removed) }
        SwoopLog.write("shelf: removed \(removed.count) entr(y/ies) recall=\(recordRecall) entries=\(entries.count)")
        persist()
        onEntriesChanged?()
    }

    /// Successful drag-out: locked members stay, unlocked members leave and
    /// become the new Recall batch. Dragging to Trash must not use this.
    func settleDragOut(entryIDs: [UUID]) {
        let victims = Set(entryIDs)
        var recalled: [ShelfEntry] = []
        var kept: [ShelfEntry] = []
        var removedWhole: [ShelfEntry] = []
        for entry in entries {
            guard victims.contains(entry.id) else {
                kept.append(entry)
                continue
            }
            let staying = entry.files.filter(\.locked)
            let leaving = entry.files.filter { !$0.locked }
            if !leaving.isEmpty {
                recalled.append(ShelfEntry(files: leaving))
                leaving.map(\.url).forEach(ScopedAccess.stopIfStarted)
            }
            if staying.isEmpty {
                removedWhole.append(entry)
            } else {
                var next = entry
                next.files = staying
                kept.append(next)
            }
        }
        guard !recalled.isEmpty || !removedWhole.isEmpty else { return }
        entries = kept
        removedWhole.forEach(reparentGhosts)
        dissolveSingletonGroups()
        if !recalled.isEmpty { replaceRecall(with: recalled) }
        SwoopLog.write("shelf: settle drag-out left=\(recalled.flatMap(\.files).count) stayed=\(entries.count)")
        persist()
        onEntriesChanged?()
    }

    /// Live URL for Show in Finder, or nil when the file is gone.
    func resolvedURLForReveal(entryID: UUID, fileIndex: Int = 0) -> URL? {
        let urls = refreshResolvedURLs(entryID: entryID)
        guard fileIndex < urls.count else { return nil }
        let url = urls[fileIndex]
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Reveal a live file in Finder. Returns false when the path is gone.
    @discardableResult
    func revealInFinder(entryID: UUID, fileIndex: Int = 0) -> Bool {
        guard let url = resolvedURLForReveal(entryID: entryID, fileIndex: fileIndex) else {
            SwoopLog.write("reveal: unreachable")
            return false
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        SwoopLog.write("reveal: \(url.lastPathComponent)")
        return true
    }

    /// Restore the last removed batch. Consumes it once anything in it turned out to
    /// be reachable; a batch that is entirely unreachable right now (external drive
    /// unplugged) is kept for the next try, matching how `restore()` treats
    /// unreachable files everywhere else — Unreachable ≠ gone.
    @discardableResult
    func recallLastRemoved() -> Bool {
        let batch = lastRecall
        guard !batch.isEmpty else { return false }
        var reachedAnything = false
        var landedFiles = 0

        for entry in batch {
            // Carry each member's lock on its live PATH, not its position. Index
            // pairing does not survive this loop: members that no longer resolve drop
            // out here, and `add()` drops ones already aboard further on, so positions
            // shift and a lock would be re-applied to somebody else's file.
            var lockByPath: [String: Bool] = [:]
            // Every scope opened below, so the ones whose file does not end up aboard
            // can be closed again. `ScopedAccess` is ref-counted: an open with no
            // matching close pins the sandbox resource for the rest of the session, and
            // for a member that was already on the shelf it also double-counts against
            // the open `restore()` made — after which no single ✕ can ever release it.
            var opened: [URL] = []
            let urls = entry.files.compactMap { file -> URL? in
                let live: URL?
                if let bookmark = file.bookmark, let resolved = ShelfBookmark.resolve(bookmark) {
                    // Re-open the security scope, exactly as restore() does. Without it
                    // the sandbox refuses to mint the fresh bookmark `add()` needs: the
                    // card lands session-only and the next launch drops it for having no
                    // bookmark, so a file the user just "got back" vanishes at reboot.
                    ScopedAccess.start(resolved.url)
                    opened.append(resolved.url)
                    live = resolved.url
                } else {
                    live = FileManager.default.fileExists(atPath: file.url.path) ? file.url : nil
                }
                guard let live else { return nil }
                lockByPath[live.resolvingSymlinksInPath().path] = file.locked
                return live
            }
            guard !urls.isEmpty else {
                opened.forEach(ScopedAccess.stopIfStarted)
                continue
            }
            reachedAnything = true

            let before = entries.count
            add(urls: urls, swoopOwned: entry.files.contains(where: \.swoopOwned))
            guard entries.count > before else {           // every member already aboard
                opened.forEach(ScopedAccess.stopIfStarted)
                continue
            }
            let index = entries.count - 1
            for i in entries[index].files.indices {
                let path = entries[index].files[i].url.resolvingSymlinksInPath().path
                if let locked = lockByPath[path] { entries[index].files[i].locked = locked }
            }
            // `add()` drops members that were already on the shelf, and those keep the
            // scope `restore()` opened for them. Close the extras this call opened.
            let aboard = Set(entries[index].urls.map(\.path))
            opened.filter { !aboard.contains($0.path) }.forEach(ScopedAccess.stopIfStarted)
            landedFiles += entries[index].files.count
        }

        guard reachedAnything else {
            SwoopLog.write("recall: nothing in the batch is reachable, kept for the next try")
            return false
        }
        lastRecall = []
        if !ephemeral { RecallPersistence.save([]) }
        persist()
        SwoopLog.write("recall: restored \(landedFiles) file(s)")
        onEntriesChanged?()
        return landedFiles > 0
    }

    func removeAll() {
        guard !entries.isEmpty || !unavailableEntries.isEmpty || !unavailableFiles.isEmpty
            || !pendingDrops.isEmpty else { return }
        // Abandon in-flight receipts: the placeholder goes now, and anything the
        // source still delivers is deleted on arrival instead of resurrecting.
        // The drop folders stay on disk (the source may be mid-write) — launch
        // sweep collects them.
        for (id, state) in receipts {
            state.watchdog?.cancel()
            abandonedDrops.insert(id)
        }
        receipts.removeAll()
        pendingDrops.removeAll()
        // Receipts that closed earlier (timeouts, over-delivering sources) are
        // "before the clear" too — their stragglers must not resurrect either.
        abandonedDrops.formUnion(closedDrops)
        closedDrops.removeAll()
        entries.flatMap(\.urls).forEach(ScopedAccess.stopIfStarted)
        entries.removeAll()
        // Clear All is the user's explicit escape hatch — ghosts go too.
        unavailableFiles.removeAll()
        unavailableEntries.removeAll()
        // Clear All deliberately does NOT feed Recall (decided 2026-08-17: Recall covers
        // only ✕ and drag-out). v0.7.9 shipped it the other way, which made Clear All undoable
        // but also meant its swoop-owned files had to be kept alive across launches —
        // so "clear" stopped reclaiming any disk. Clear stays final; whatever Recall
        // was already holding from a ✕ or a drag-out is left alone.
        SwoopLog.write("shelf: cleared")
        persist()
        onEntriesChanged?()
    }

    private func replaceRecall(with entries: [ShelfEntry]) {
        lastRecall = entries
        if !ephemeral { RecallPersistence.save(entries) }
    }

    /// Re-resolve an entry's bookmarks right before drag-out: a file renamed or moved
    /// while aboard is tracked by its bookmark, so the drag delivers the live URL
    /// instead of a dead path. Returns the fresh URLs for the dragging session.
    /// Deliberately does NOT fire onEntriesChanged: this runs synchronously inside
    /// mouseDragged, and a panel show/reposition there would tear the drag anchor
    /// off-screen (the @Published assignment already refreshes SwiftUI).
    func refreshResolvedURLs(entryID: UUID) -> [URL] {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return [] }
        if refreshEntry(at: index) { persist() }
        return entries[index].urls
    }

    private func refreshAllResolvedURLs() {
        var changed = false
        for index in entries.indices {
            changed = refreshEntry(at: index) || changed
        }
        if changed { persist() }
    }

    /// Returns true if any URL or bookmark in the entry was updated. A URL only
    /// counts as moved when the canonical paths differ — bookmark resolution returns
    /// symlink-resolved paths, and a cosmetic /tmp vs /private/tmp difference must
    /// not be treated as a rename.
    private func refreshEntry(at index: Int) -> Bool {
        var entry = entries[index]
        var changed = false
        for i in entry.files.indices {
            guard let bookmark = entry.files[i].bookmark,
                  let resolution = ShelfBookmark.resolve(bookmark) else { continue }
            let old = entry.files[i].url
            if resolution.url.resolvingSymlinksInPath().path != old.resolvingSymlinksInPath().path {
                ScopedAccess.start(resolution.url)
                ScopedAccess.stopIfStarted(old)
                entry.files[i].url = resolution.url
                changed = true
                SwoopLog.write("persist: url refreshed \(old.lastPathComponent) -> \(resolution.url.lastPathComponent)")
            }
            if resolution.isStale, let freshBookmark = ShelfBookmark.make(for: resolution.url) {
                entry.files[i].bookmark = freshBookmark
                changed = true
            }
        }
        if changed { entries[index] = entry }
        return changed
    }

    /// Silent restore at launch — the panel must NOT pop up (login-time popups
    /// violate zero-distraction); restored items appear when the shelf next shows.
    /// This runs before `onEntriesChanged` is wired, which guarantees exactly that.
    private func restore() {
        let outcome = ShelfPersistence.load()
        let persisted = outcome.entries
        // Load Recall BEFORE the empty-shelf early exit. An empty shelf is exactly
        // when Recall matters most — the user hit Clear All and wants it back — and
        // its batch holds the only copy of any swoop-owned files it references
        // (dragged-in web links, text snippets, browser images all live in Drops).
        // This used to sit after the guard, so a Clear All followed by a restart
        // both lost the batch and let the sweep below physically delete its files.
        lastRecall = RecallPersistence.load()
        guard !persisted.isEmpty else {
            if outcome.corrupt {
                // Unreadable manifest ≠ empty shelf: sweeping now would physically
                // delete promise files the (corrupt) snapshot still references —
                // the one copy that exists. Skip; sweep resumes next clean launch.
                SwoopLog.write("persist: snapshot corrupt — sweep skipped, drops preserved")
            } else {
                // Shelf really is empty, but a Recall batch still owns its files.
                PromiseDrops.sweep(keeping: lastRecall.flatMap(\.urls))
                SwoopLog.write("persist: empty shelf, recall \(lastRecall.flatMap(\.files).count) file(s) kept")
            }
            return
        }
        var restored: [ShelfEntry] = []
        var seenPaths = Set<String>()
        var unavailableCount = 0
        var droppedForever = 0
        for entry in persisted {
            var live: [ShelfFile] = []
            var dead: [ShelfFile] = []
            for var file in entry.files {
                // No bookmark = was session-only by definition; nothing to retry.
                guard let bookmark = file.bookmark else {
                    droppedForever += 1
                    SwoopLog.write("persist: restore dropped \(file.url.lastPathComponent) (no bookmark)")
                    continue
                }
                guard let resolution = ShelfBookmark.resolve(bookmark) else {
                    // Unreachable ≠ gone (volume may just be unmounted): keep the
                    // file out of the UI but inside the snapshot; retry next launch.
                    dead.append(file)
                    unavailableCount += 1
                    continue
                }
                // Same physical file persisted twice (pre-fix snapshots): keep one.
                guard seenPaths.insert(resolution.url.resolvingSymlinksInPath().path).inserted else {
                    droppedForever += 1
                    continue
                }
                ScopedAccess.start(resolution.url)
                file.url = resolution.url
                if resolution.isStale, let freshBookmark = ShelfBookmark.make(for: resolution.url) {
                    file.bookmark = freshBookmark
                }
                live.append(file)
            }
            if !live.isEmpty {
                restored.append(ShelfEntry(id: entry.id, files: live))
                if !dead.isEmpty { unavailableFiles[entry.id] = dead }
            } else if !dead.isEmpty {
                unavailableEntries.append(ShelfEntry(id: entry.id, files: dead))
            }
        }
        entries = restored
        // Rewrite the snapshot: refreshed URLs/bookmarks and dedupe land on disk,
        // but unavailable files are merged back in — never pruned by a rewrite.
        persist()
        // Drop folders referenced by nothing in the snapshot (unavailable files
        // included) are leftovers from dragged-out copies or interrupted receipts.
        // Recall batches keep their owned files until consumed or replaced.
        PromiseDrops.sweep(keeping: snapshotEntries().flatMap(\.urls) + lastRecall.flatMap(\.urls))
        SwoopLog.write("persist: restored \(restored.count) entr(y/ies) \(totalFileCount) file(s), unavailable \(unavailableCount) (kept for next launch), dropped \(droppedForever), recall \(lastRecall.flatMap(\.files).count)")
    }

    /// Snapshot = visible entries with their unavailable files merged back +
    /// wholly-unavailable entries. Unreachable files survive every rewrite.
    /// Expanded groups persist as ONE stacked entry (restart = collapsed), which
    /// keeps the on-disk format identical to pre-expansion builds.
    private func snapshotEntries() -> [ShelfEntry] {
        var flattened: [ShelfEntry] = []
        var seenGroups: Set<UUID> = []
        for entry in entries {
            guard let group = entry.stackGroup else {
                flattened.append(entry)
                continue
            }
            guard seenGroups.insert(group).inserted else { continue }
            let members = entries.filter { $0.stackGroup == group }
            flattened.append(ShelfEntry(id: members[0].id, files: members.flatMap(\.files)))
        }
        var out = flattened.map { entry -> ShelfEntry in
            guard let dead = unavailableFiles[entry.id] else { return entry }
            return ShelfEntry(id: entry.id, files: entry.files + dead)
        }
        out.append(contentsOf: unavailableEntries)
        return out
    }

    private func persist() {
        guard !ephemeral else { return }
        ShelfPersistence.save(snapshotEntries())
    }
}
