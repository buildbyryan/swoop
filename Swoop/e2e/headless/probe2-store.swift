import Foundation

// Store headless probe: compiled against REAL sources including ShelfStore.
// Verifies the earlier store fixes: unavailable files survive snapshot rewrites,
// /tmp canonicalization kills the false-rename, dedupe catches symlink twins.

@main @MainActor struct Probe2 {
    static var failures = 0
    static func check(_ cond: Bool, _ name: String) {
        print((cond ? "PASS" : "FAIL") + "  " + name)
        if !cond { failures += 1 }
    }

    static func main() {
        let fm = FileManager.default
        // Isolation self-check FIRST: ShelfStore() below persists and sweeps — if
        // the injected root is not in effect, that hits the real user directory.
        guard let injectedRoot = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"],
              SwoopPaths.applicationSupport.path == injectedRoot else {
            print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect — aborting before touching real files")
            exit(1)
        }
        let probeHome = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SWOOP_PROBE_HOME"] ?? NSTemporaryDirectory())
        let work = probeHome.appendingPathComponent("work2", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)

        // ---- Scenario 1: restore keeps reachable, hides unreachable, preserves snapshot
        let alive = work.appendingPathComponent("alive.txt")
        try! "a".write(to: alive, atomically: true, encoding: .utf8)
        let gone = work.appendingPathComponent("gone.txt")
        try! "g".write(to: gone, atomically: true, encoding: .utf8)
        let aliveBM = ShelfBookmark.make(for: alive)!
        let goneBM = ShelfBookmark.make(for: gone)!
        try! fm.removeItem(at: gone) // now unresolvable

        let entryAlive = ShelfEntry(files: [ShelfFile(url: alive, bookmark: aliveBM)])
        let entryGone = ShelfEntry(files: [ShelfFile(url: gone, bookmark: goneBM)])
        ShelfPersistence.save([entryAlive, entryGone])

        let store = ShelfStore()
        check(store.entries.count == 1, "restore shows only reachable entry")
        check(store.entries.first?.id == entryAlive.id, "reachable entry identity kept")
        let snapshotAfterRestore = ShelfPersistence.load().entries
        check(snapshotAfterRestore.count == 2, "unreachable entry preserved in snapshot (not pruned by rewrite)")
        check(snapshotAfterRestore.contains { $0.id == entryGone.id }, "preserved entry is the unreachable one")

        // Mutation must still not prune the unreachable entry
        let extra = work.appendingPathComponent("extra.txt")
        try! "e".write(to: extra, atomically: true, encoding: .utf8)
        store.add(urls: [extra])
        check(ShelfPersistence.load().entries.contains { $0.id == entryGone.id }, "unreachable entry survives later mutations")

        // Clear All is the escape hatch: everything goes, ghosts included
        store.removeAll()
        check(ShelfPersistence.load().entries.isEmpty, "removeAll clears ghosts from snapshot too")

        // ---- Scenario 2: /tmp canonicalization — no false rename on first drag-out
        let store2 = ShelfStore()
        let tmpFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("swoop-probe.txt")
        try? fm.removeItem(at: tmpFile)
        try! "t".write(to: tmpFile, atomically: true, encoding: .utf8)
        store2.add(urls: [tmpFile])
        guard let stored = store2.entries.last, stored.files.count == 1 else {
            check(false, "tmp file landed"); finish(); return
        }
        let storedURL = stored.files[0].url
        check(storedURL.path == storedURL.resolvingSymlinksInPath().path, "stored URL is canonical (symlinks resolved at add)")
        let refreshed = store2.refreshResolvedURLs(entryID: stored.id)
        check(refreshed == [storedURL], "first refresh is a no-op (no false rename)")

        // ---- Scenario 3: dedupe catches the symlink twin of an aboard file
        let before = store2.entries.count
        store2.add(urls: [tmpFile]) // /tmp (or /var) form again — must dedupe
        check(store2.entries.count == before, "symlink-twin re-add deduped")

        // ---- Scenario 4: rename while aboard → refresh tracks it
        let renamed = storedURL.deletingLastPathComponent().appendingPathComponent("swoop-probe-renamed.txt")
        try? fm.removeItem(at: renamed)
        try! fm.moveItem(at: storedURL, to: renamed)
        let fresh = store2.refreshResolvedURLs(entryID: stored.id)
        check(fresh.first?.lastPathComponent == "swoop-probe-renamed.txt", "refresh tracks on-disk rename")
        try? fm.removeItem(at: renamed)
        store2.removeAll()

        // ---- Scenario 5: stack expansion (the badge is the button) — split / extract / collapse / persist-merge
        let store3 = ShelfStore()
        let stackFiles = (0..<3).map { i -> URL in
            let url = work.appendingPathComponent("stack\(i).txt")
            try! "s\(i)".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        store3.add(urls: stackFiles)
        guard let stackEntry = store3.entries.last, stackEntry.isStack else {
            check(false, "stack landed"); finish(); return
        }
        let baseCount = store3.entries.count
        store3.expandStack(entryID: stackEntry.id)
        check(store3.entries.count == baseCount + 2, "expand splits stack into member cards")
        let members = store3.entries.filter { $0.stackGroup != nil }
        check(members.count == 3, "all members carry the group mark")
        check(members.allSatisfy { $0.files.count == 1 }, "every member is a single-file card")
        check(members.first?.id == stackEntry.id, "first member keeps the original entry id")
        check(members.map(\.urls).flatMap { $0 } == stackEntry.urls, "expansion preserves file order")

        // Expanded state must persist COLLAPSED (snapshot format unchanged)
        store3.add(urls: [alive]) // force a persist while expanded
        let persistedWhileExpanded = ShelfPersistence.load().entries
        check(persistedWhileExpanded.contains { $0.id == stackEntry.id && $0.files.count == 3 },
              "snapshot merges expanded group back into one stacked entry")

        // Extract one member (the drag-out path calls remove) — group survives
        let middle = members[1]
        store3.remove(entryID: middle.id)
        check(store3.entries.filter { $0.stackGroup != nil }.count == 2, "extraction leaves remaining members grouped")

        // Collapse merges the remainder, in order, at the first member's slot
        store3.collapseStack(groupID: members[0].stackGroup!)
        let mergedBack = store3.entries.first { $0.id == stackEntry.id }
        check(mergedBack?.files.count == 2, "collapse merges remaining members")
        check(mergedBack?.urls.map(\.lastPathComponent) == ["stack0.txt", "stack2.txt"], "collapse preserves order minus extracted file")
        check(store3.entries.allSatisfy { $0.stackGroup == nil }, "collapse clears every group mark")

        // A group whittled to ONE member dissolves into a plain card
        store3.expandStack(entryID: stackEntry.id)
        let regrown = store3.entries.filter { $0.stackGroup != nil }
        check(regrown.count == 2, "re-expand splits the merged stack")
        store3.remove(entryID: regrown[1].id)
        check(store3.entries.allSatisfy { $0.stackGroup == nil }, "singleton group dissolves into a plain card")

        // Batch removal (multi-select drag-out): one call, all gone
        let batchBefore = store3.entries.map(\.id)
        store3.remove(entryIDs: batchBefore)
        check(store3.entries.isEmpty, "batch remove clears every listed entry")
        store3.removeAll()

        // ---- Scenario 6: ghost reparenting — extracting an expanded
        // member must NOT bury the group's unplugged-disk references
        let ghostHost = (0..<2).map { i -> URL in
            let url = work.appendingPathComponent("ghost-live\(i).txt")
            try! "gl\(i)".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let ghostFile = work.appendingPathComponent("ghost-dead.txt")
        try! "gd".write(to: ghostFile, atomically: true, encoding: .utf8)
        let ghostBM = ShelfBookmark.make(for: ghostFile)!
        let hostFiles = ghostHost.map { ShelfFile(url: $0, bookmark: ShelfBookmark.make(for: $0)) }
            + [ShelfFile(url: ghostFile, bookmark: ghostBM)]
        try! fm.removeItem(at: ghostFile) // unresolvable → restores as ghost
        let ghostEntry = ShelfEntry(files: hostFiles)
        ShelfPersistence.save([ghostEntry])
        let store4 = ShelfStore()
        guard let restoredStack = store4.entries.first, restoredStack.files.count == 2 else {
            check(false, "ghost stack restored with 2 live files"); finish(); return
        }
        store4.expandStack(entryID: restoredStack.id)
        store4.remove(entryID: restoredStack.id) // extract FIRST member (the ghost-keyed id)
        let snapshotAfterExtract = ShelfPersistence.load().entries
        check(snapshotAfterExtract.flatMap(\.urls).contains { $0.lastPathComponent == "ghost-dead.txt" },
              "extracting first member keeps the group's ghost in the snapshot")
        // Removing the LAST member buries the entry — ghosts legitimately go with it
        store4.remove(entryIDs: store4.entries.map(\.id))
        check(!ShelfPersistence.load().entries.flatMap(\.urls).contains { $0.lastPathComponent == "ghost-dead.txt" },
              "removing every member finally releases the ghost")
        store4.removeAll()

        finish()
    }

    static func finish() {
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }
}
