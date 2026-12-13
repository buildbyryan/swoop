import AppKit

// File-promise headless probe: compiled against REAL sources (ShelfStore + PromiseDrops).
// Drives the pending-drop lifecycle through the probe seams (beginPendingDrop /
// promiseFileLanded) — the NSFilePromiseReceiver system plumbing itself was proven
// by an early prototype and is re-proven by real browser hand-tests; what THIS probe pins
// down is everything around it: placeholder bookkeeping, ownership, persistence,
// failure cleanup, timeout semantics, late arrivals, Clear-All abandonment, and
// the launch sweep (including its corrupt-snapshot guard).
// Isolation: SWOOP_APP_SUPPORT / SWOOP_PROBE_HOME env, compiled -D DEBUG.

@main @MainActor struct Probe4 {
    static var failures = 0
    static func check(_ cond: Bool, _ name: String) {
        print((cond ? "PASS" : "FAIL") + "  " + name)
        if !cond { failures += 1 }
    }

    static func main() {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        // Isolation self-check FIRST — this probe recursively deletes its Drops
        // root; if the injected path is not in effect, abort before touching disk.
        guard let injectedRoot = env["SWOOP_APP_SUPPORT"],
              SwoopPaths.applicationSupport.path == injectedRoot,
              PromiseDrops.root.path.hasPrefix(injectedRoot) else {
            print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect — aborting before touching real files")
            exit(1)
        }
        check(true, "isolation: Drops root is under the injected scratch dir")

        ShelfPersistence.save([])
        try? fm.contentsOfDirectory(at: PromiseDrops.root, includingPropertiesForKeys: nil)
            .forEach { try? fm.removeItem(at: $0) }

        // ---- Scenario 1: snapshot JSON from before file promises (no swoopOwned key) decodes as not-owned
        let probeHome = URL(fileURLWithPath: env["SWOOP_PROBE_HOME"] ?? NSTemporaryDirectory())
        let work = probeHome.appendingPathComponent("work4", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        let legacyFile = work.appendingPathComponent("legacy.txt")
        try! "l".write(to: legacyFile, atomically: true, encoding: .utf8)
        let legacyJSON = """
        {"version":1,"entries":[{"id":"\(UUID().uuidString)","files":[{"url":"\(legacyFile.absoluteString)"}]}]}
        """
        let shelfJSON = SwoopPaths.applicationSupport.appendingPathComponent("shelf.json")
        try! legacyJSON.data(using: .utf8)!.write(to: shelfJSON)
        let legacyOutcome = ShelfPersistence.load()
        check(legacyOutcome.entries.count == 1 && !legacyOutcome.corrupt, "legacy snapshot decodes")
        check(legacyOutcome.entries.first?.files.first?.swoopOwned == false, "missing swoopOwned decodes as false")
        ShelfPersistence.save([])

        // ---- Scenario 2: successful receipt — placeholder -> owned entry
        let store = ShelfStore()
        var changeSignals = 0
        store.onEntriesChanged = { changeSignals += 1 }

        guard let dropDir = PromiseDrops.makeDropDirectory() else {
            check(false, "drop directory created"); finish(); return
        }
        let dropID = store.beginPendingDrop(expectedFiles: 2, directory: dropDir)
        check(store.pendingDrops.count == 1, "placeholder appears on begin")
        check(!store.isVisiblyEmpty, "pending drop counts as visible content")
        check(store.displayFileCount == 2, "display count includes expected files")
        check(changeSignals == 1, "begin fires onEntriesChanged")

        let f1 = dropDir.appendingPathComponent("image.jpg")
        let f2 = dropDir.appendingPathComponent("photo.png")
        try! "1".write(to: f1, atomically: true, encoding: .utf8)
        try! "2".write(to: f2, atomically: true, encoding: .utf8)
        store.promiseFileLanded(dropID: dropID, url: f1, error: nil)
        check(store.pendingDrops.count == 1, "placeholder stays until all files land")
        store.promiseFileLanded(dropID: dropID, url: f2, error: nil)
        check(store.pendingDrops.isEmpty, "placeholder gone when receipt completes")
        check(store.entries.count == 1 && store.entries[0].files.count == 2, "landed files become one stacked entry")
        check(store.entries[0].files.allSatisfy(\.swoopOwned), "landed files are swoop-owned")
        check(store.entries[0].files.allSatisfy { $0.bookmark != nil }, "landed files get bookmarks")
        check(ShelfPersistence.load().entries.first?.files.allSatisfy(\.swoopOwned) == true, "swoopOwned round-trips through snapshot")

        // ---- Scenario 3: every reader failed — placeholder AND folder cleaned up, signal fired
        guard let failDir = PromiseDrops.makeDropDirectory() else {
            check(false, "fail-drop directory created"); finish(); return
        }
        let failID = store.beginPendingDrop(expectedFiles: 1, directory: failDir)
        let signalsBeforeFail = changeSignals
        store.promiseFileLanded(dropID: failID, url: failDir.appendingPathComponent("never.jpg"),
                                error: NSError(domain: "probe", code: 1))
        check(store.pendingDrops.isEmpty, "failed receipt clears placeholder")
        check(store.entries.count == 1, "failed receipt adds no entry")
        check(!fm.fileExists(atPath: failDir.path), "all-failed drop folder removed immediately")
        check(changeSignals > signalsBeforeFail, "all-failed finish fires onEntriesChanged (panel tuck-away)")

        // ---- Scenario 4: late arrival after receipt closed still reaches the shelf
        guard let lateDir = PromiseDrops.makeDropDirectory() else {
            check(false, "late-drop directory created"); finish(); return
        }
        let lateFile = lateDir.appendingPathComponent("late.gif")
        try! "L".write(to: lateFile, atomically: true, encoding: .utf8)
        store.promiseFileLanded(dropID: UUID(), url: lateFile, error: nil)
        check(store.entries.count == 2, "late arrival lands as standalone entry")
        check(store.entries.last?.files.first?.swoopOwned == true, "late arrival is swoop-owned")

        // ---- Scenario 4b: late "success" for a path that does not exist must NOT become a ghost card
        store.promiseFileLanded(dropID: UUID(), url: lateDir.appendingPathComponent("ghost.jpg"), error: nil)
        check(store.entries.count == 2, "late arrival of nonexistent path rejected (no ghost card)")

        // ---- Scenario 5: watchdog timeout with readers outstanding — folder preserved,
        //      then the slow source finishes and the file still reaches the shelf
        guard let slowDir = PromiseDrops.makeDropDirectory() else {
            check(false, "slow-drop directory created"); finish(); return
        }
        ShelfStore.receiptTimeout = 0.15
        let slowID = store.beginPendingDrop(expectedFiles: 1, directory: slowDir)
        let signalsBeforeTimeout = changeSignals
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        ShelfStore.receiptTimeout = 180
        check(store.pendingDrops.isEmpty, "timed-out receipt clears placeholder")
        check(fm.fileExists(atPath: slowDir.path), "timed-out drop folder PRESERVED (source may still be writing)")
        check(changeSignals > signalsBeforeTimeout, "timeout finish fires onEntriesChanged")
        let slowFile = slowDir.appendingPathComponent("slow.bin")
        try! "S".write(to: slowFile, atomically: true, encoding: .utf8)
        store.promiseFileLanded(dropID: slowID, url: slowFile, error: nil)
        check(store.entries.count == 3, "slow file landing after timeout still reaches the shelf")

        // ---- Scenario 6: Clear All mid-receipt abandons the drop; later landings are deleted
        guard let clearDir = PromiseDrops.makeDropDirectory() else {
            check(false, "clear-drop directory created"); finish(); return
        }
        let clearID = store.beginPendingDrop(expectedFiles: 1, directory: clearDir)
        check(!store.isVisiblyEmpty, "pending-only shelf is not visibly empty")
        store.removeAll()
        check(store.pendingDrops.isEmpty && store.entries.isEmpty, "Clear All clears placeholders too")
        check(store.isVisiblyEmpty, "shelf visibly empty after Clear All")
        let clearedFile = clearDir.appendingPathComponent("cleared.png")
        try! "C".write(to: clearedFile, atomically: true, encoding: .utf8)
        store.promiseFileLanded(dropID: clearID, url: clearedFile, error: nil)
        check(store.entries.isEmpty, "file landing after Clear All does not resurrect a card")
        check(!fm.fileExists(atPath: clearedFile.path), "file landing after Clear All is deleted from disk")

        // ---- Scenario 6b: timeout BEFORE Clear All — a straggler from the timed-out
        //      drop must not resurrect after the user emptied the shelf
        guard let staleDir = PromiseDrops.makeDropDirectory() else {
            check(false, "stale-drop directory created"); finish(); return
        }
        ShelfStore.receiptTimeout = 0.15
        let staleID = store.beginPendingDrop(expectedFiles: 1, directory: staleDir)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        ShelfStore.receiptTimeout = 180
        check(store.pendingDrops.isEmpty, "stale drop timed out")
        // Something must be aboard for Clear All to be offered at all (an empty
        // shelf greys it out) — mirror the "clear the whole shelf" setup.
        let bystander = work.appendingPathComponent("bystander.txt")
        try! "b".write(to: bystander, atomically: true, encoding: .utf8)
        store.add(urls: [bystander])
        check(!store.entries.isEmpty, "bystander entry aboard before Clear All")
        store.removeAll()
        let staleFile = staleDir.appendingPathComponent("stale.jpg")
        try! "X".write(to: staleFile, atomically: true, encoding: .utf8)
        store.promiseFileLanded(dropID: staleID, url: staleFile, error: nil)
        check(store.entries.isEmpty, "timed-out straggler after Clear All does not resurrect")
        check(!fm.fileExists(atPath: staleFile.path), "timed-out straggler after Clear All deleted from disk")

        // ---- Scenario 7: launch sweep — orphans go, referenced drop folders stay
        guard let keptDir = PromiseDrops.makeDropDirectory(),
              let orphanDir = PromiseDrops.makeDropDirectory() else {
            check(false, "sweep directories created"); finish(); return
        }
        let keptFile = keptDir.appendingPathComponent("kept.pdf")
        try! "K".write(to: keptFile, atomically: true, encoding: .utf8)
        try! "o".write(to: orphanDir.appendingPathComponent("orphan.tmp"), atomically: true, encoding: .utf8)
        let keptID = store.beginPendingDrop(expectedFiles: 1, directory: keptDir)
        store.promiseFileLanded(dropID: keptID, url: keptFile, error: nil)
        check(store.entries.count == 1, "kept file aboard before restart")
        let store2 = ShelfStore() // restore() runs the sweep
        check(store2.entries.count == 1, "restore brings back the owned entry")
        check(fm.fileExists(atPath: keptDir.path), "referenced drop folder survives sweep")
        check(!fm.fileExists(atPath: orphanDir.path), "orphan drop folder swept at launch")
        check(!fm.fileExists(atPath: clearDir.path), "abandoned drop folder swept at launch")

        // ---- Scenario 8: corrupt snapshot must SKIP the sweep (unknown ≠ empty)
        try! "not json {{{".write(to: shelfJSON, atomically: true, encoding: .utf8)
        let store3 = ShelfStore()
        check(store3.entries.isEmpty, "corrupt snapshot restores empty")
        check(fm.fileExists(atPath: keptDir.path), "corrupt snapshot does NOT sweep referenced drops")
        // Clean empty snapshot: next launch sweeps everything
        ShelfPersistence.save([])
        _ = ShelfStore()
        let children = (try? fm.contentsOfDirectory(atPath: PromiseDrops.root.path)) ?? []
        check(children.isEmpty, "clean empty snapshot sweeps all drop folders")

        finish()
    }

    static func finish() {
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }
}
