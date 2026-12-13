import Foundation
import AppKit

/// Pin / Recall / Show-in-Finder / old-snapshot decode. Compiled against real
/// store sources. Isolation via SWOOP_APP_SUPPORT (DEBUG seam).
@main @MainActor struct Probe7 {
    static var failures = 0
    static func check(_ cond: Bool, _ name: String) {
        print((cond ? "PASS" : "FAIL") + "  " + name)
        if !cond { failures += 1 }
    }

    static func main() {
        let fm = FileManager.default
        guard let injectedRoot = ProcessInfo.processInfo.environment["SWOOP_APP_SUPPORT"],
              SwoopPaths.applicationSupport.path == injectedRoot else {
            print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect — aborting before touching real files")
            exit(1)
        }
        let probeHome = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SWOOP_PROBE_HOME"] ?? NSTemporaryDirectory())
        let work = probeHome.appendingPathComponent("work7", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)

        func file(_ name: String) -> URL {
            let url = work.appendingPathComponent(name)
            try? fm.removeItem(at: url)
            try! "x".write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        // 1. Old snapshot without `locked` decodes unlocked
        let legacy = file("legacy.txt")
        let legacyEntry = ShelfEntry(files: [ShelfFile(url: legacy, bookmark: ShelfBookmark.make(for: legacy))])
        ShelfPersistence.save([legacyEntry])
        let loadedLegacy = ShelfPersistence.load().entries
        check(loadedLegacy.first?.files.first?.locked == false, "pre-pin snapshot decodes unlocked")

        // 2. Lock persists across restore
        let a = file("a.txt")
        let b = file("b.txt")
        let store = ShelfStore()
        store.removeAll()
        store.add(urls: [a, b])
        check(store.entries.count == 1, "two files land as one stack")
        store.setLocked(true, entryID: store.entries[0].id, fileIndex: 0)
        check(store.entries[0].lockState == .mixed, "one locked member is mixed")
        store.toggleLock(entryID: store.entries[0].id)
        check(store.entries[0].lockState == .locked, "toggle from mixed locks all")
        store.toggleLock(entryID: store.entries[0].id)
        check(store.entries[0].lockState == .unlocked, "toggle from locked unlocks all")
        store.setLocked(true, entryID: store.entries[0].id, fileIndex: 0)
        let afterLock = ShelfPersistence.load().entries
        check(afterLock.first?.files.first?.locked == true, "lock bit written to shelf.json")
        check(afterLock.first?.files.dropFirst().first?.locked == false, "unlocked sibling stays unlocked")

        // 3. settleDragOut keeps locked, recalls unlocked
        let id = store.entries[0].id
        store.settleDragOut(entryIDs: [id])
        check(store.entries.count == 1, "locked member stayed aboard")
        check(store.entries[0].files.count == 1, "only the locked member stayed")
        check(store.entries[0].files[0].locked, "staying member is still locked")
        check(store.canRecall, "unlocked member entered recall")
        check(store.lastRecall.flatMap(\.files).count == 1, "recall batch is the unlocked member")

        // 4. Recall restores and consumes
        let beforeRecall = store.entries.count
        check(store.recallLastRemoved(), "recall reports success")
        check(store.entries.count == beforeRecall + 1, "recalled file came back as its own card")
        check(!store.canRecall, "recall batch consumed")
        check(!store.recallLastRemoved(), "second recall is a no-op")

        // 5. ✕ records recall including locked; trash-style remove does not
        store.removeAll()
        let c = file("c.txt")
        let d = file("d.txt")
        store.add(urls: [c])
        store.add(urls: [d])
        store.setLocked(true, entryID: store.entries[0].id)
        store.remove(entryID: store.entries[0].id)
        check(store.canRecall, "✕ of a locked card still records recall")
        check(store.lastRecall.first?.files.first?.locked == true, "recalled ✕ card kept its lock")
        store.remove(entryIDs: [store.entries[0].id], recordRecall: false)
        check(store.lastRecall.first?.files.first?.url.lastPathComponent == "c.txt",
              "trash-style remove does not replace the recall batch")

        // 6. Clear All is final: it empties the shelf and does NOT become the recall
        // batch (decided 2026-08-17: Recall covers ✕ and drag-out only). v0.7.9 shipped
        // the opposite; keeping Clear All out of Recall is what lets its swoop-owned
        // files actually be swept, so "clear" reclaims disk again.
        store.removeAll()
        let d0 = file("d0.txt")
        store.add(urls: [d0])
        store.remove(entryID: store.entries[0].id)      // a ✕, which DOES record recall
        check(store.lastRecall.flatMap(\.files).map(\.url.lastPathComponent) == ["d0.txt"],
              "✕ is what fills the recall batch")
        let e = file("e.txt")
        store.add(urls: [e])
        store.removeAll()
        check(store.entries.isEmpty, "clear emptied the shelf")
        check(store.lastRecall.flatMap(\.files).map(\.url.lastPathComponent) == ["d0.txt"],
              "clear all does not become the recall batch, and does not disturb the one from ✕")

        // 7. Reveal: live file true, missing file false
        store.removeAll()
        let live = file("live.txt")
        store.add(urls: [live])
        check(store.resolvedURLForReveal(entryID: store.entries[0].id)?.lastPathComponent == "live.txt", "reveal live file")
        try! fm.removeItem(at: live)
        check(store.resolvedURLForReveal(entryID: store.entries[0].id) == nil, "reveal missing file fails closed")

        // 8. Recall owned files survive a launch sweep
        store.removeAll()
        let ownedDir = PromiseDrops.makeDropDirectory()!
        let owned = ownedDir.appendingPathComponent("owned.txt")
        try! "o".write(to: owned, atomically: true, encoding: .utf8)
        store.add(urls: [owned], swoopOwned: true)
        store.remove(entryID: store.entries[0].id)
        check(store.canRecall, "owned file in recall")
        PromiseDrops.sweep(keeping: store.lastRecall.flatMap(\.urls))
        check(fm.fileExists(atPath: owned.path), "recall-kept owned file survived sweep")
        PromiseDrops.sweep(keeping: [])
        check(!fm.fileExists(atPath: owned.path), "unreferenced owned file is swept")

        // 8b. Empty shelf + non-empty recall, through the REAL restore() — the path a
        // "✕ the last card, then quit" takes, and the one scenario 8 never touched
        // because it calls sweep() by hand. Before 2026-08-16 restore() returned early
        // on an empty shelf.json: recall.json was never loaded, and the sweep in that
        // branch ran with keeping:[] and physically deleted the batch's only copy.
        store.removeAll()
        let survivorDir = PromiseDrops.makeDropDirectory()!
        let survivor = survivorDir.appendingPathComponent("survivor.txt")
        try! "s".write(to: survivor, atomically: true, encoding: .utf8)
        store.add(urls: [survivor], swoopOwned: true)
        store.remove(entryID: store.entries[0].id)   // ✕ the only card: shelf empty, recall full
        check(store.entries.isEmpty, "✕ on the last card leaves the shelf empty")
        let relaunched = ShelfStore()           // real restore() against the same container
        check(relaunched.canRecall, "recall survives a relaunch onto an empty shelf")
        check(fm.fileExists(atPath: survivor.path),
              "relaunch sweep kept the recall batch's owned file")
        check(relaunched.recallLastRemoved(), "the relaunched shelf can actually recall it")
        check(relaunched.entries.contains { $0.urls.contains { $0.lastPathComponent == "survivor.txt" } },
              "recalled file is back on the shelf after the relaunch")

        // 8c. Recall re-opens the security scope before re-adding, so `add()` can mint a
        // fresh bookmark. Without a bookmark the card is session-only and restore()
        // drops it at the next launch.
        // LIMIT: this probe is NOT sandboxed (lesson from 2026-07-10: FileManager ignores $HOME, so isolation must come from a code seam), so bookmark creation
        // here succeeds either way and this assertion cannot reproduce the sandbox
        // failure. It guards the non-sandbox regression only; the sandboxed behaviour
        // needs a real-machine check — recall a file after a relaunch and confirm the
        // log has no `persist: bookmark FAILED`.
        store.removeAll()
        let scoped = file("scoped.txt")
        store.add(urls: [scoped])
        store.remove(entryID: store.entries[0].id)
        let scopesBefore = ScopedAccess.probeStartAttempts
        check(store.recallLastRemoved(), "recall put the file back")
        check(ScopedAccess.probeStartAttempts > scopesBefore,
              "recall opened the security scope for the bookmark it resolved")
        check(store.entries.first?.files.first?.bookmark != nil,
              "recalled file carries a bookmark, so it survives the next launch")

        // 8d. Locks follow the FILE, not its position. A two-member card with one
        // locked member, ✕'d, then one member put back by hand before recalling: the
        // surviving member must keep ITS lock, not the other one's.
        store.removeAll()
        let m1 = file("m1-unlocked.txt")
        let m2 = file("m2-locked.txt")
        store.add(urls: [m1, m2])
        store.setLocked(true, entryID: store.entries[0].id, fileIndex: 1)
        check(store.entries[0].lockState == .mixed, "one of two members locked")
        store.remove(entryID: store.entries[0].id)
        store.add(urls: [m1])                       // m1 comes back on its own first
        check(store.recallLastRemoved(), "recall ran with one member already aboard")
        let recalledM2 = store.entries.flatMap(\.files).first { $0.url.lastPathComponent == "m2-locked.txt" }
        let recalledM1 = store.entries.flatMap(\.files).first { $0.url.lastPathComponent == "m1-unlocked.txt" }
        check(recalledM2?.locked == true, "the locked member kept its lock after a shifted recall")
        check(recalledM1?.locked == false, "the unlocked member did not pick up someone else's lock")

        // 8d-2. Scopes balance. Recall opens a security scope for every member whose
        // bookmark resolves, before `add()` has decided which of them are duplicates —
        // so it must close the ones that did not land. An unbalanced open pins the
        // sandbox resource for the session and, for a member already aboard, pushes the
        // ref count to 2 so a later ✕ can never release it.
        store.removeAll()
        let bal1 = file("bal1.txt")
        let bal2 = file("bal2.txt")
        store.add(urls: [bal1, bal2])
        store.remove(entryID: store.entries[0].id)
        store.add(urls: [bal1])                      // one member comes back by itself
        let openBefore = ScopedAccess.probeOpenCount
        check(store.recallLastRemoved(), "recall ran with one member already aboard (balance case)")
        check(ScopedAccess.probeOpenCount <= openBefore + 1,
              "recall closed the scopes it opened for members that did not land")

        // 8e. A batch nothing in which is reachable is KEPT, not consumed — the
        // external-drive-unplugged case. Unreachable ≠ gone, same as restore().
        store.removeAll()
        let vanishing = file("vanishing.txt")
        store.add(urls: [vanishing])
        store.remove(entryID: store.entries[0].id)
        check(store.canRecall, "batch recorded before the file goes away")
        try! fm.removeItem(at: vanishing)
        check(!store.recallLastRemoved(), "recall of an unreachable batch reports failure")
        check(store.canRecall, "and the batch is still there for the next try")

        // 9. Lock all / unlock all (footer one-shot)
        store.removeAll()
        let p = file("p.txt")
        let q = file("q.txt")
        let r = file("r.txt")
        store.add(urls: [p])
        store.add(urls: [q])
        store.add(urls: [r])
        check(store.entries.count == 3, "three separate cards for lock-all")
        check(store.shelfLockState == .unlocked, "fresh cards report unlocked")
        store.setLocked(true, entryID: store.entries[0].id)
        check(store.shelfLockState == .mixed, "one of three locked is mixed")
        store.toggleLockAll()
        check(store.shelfLockState == .locked, "toggleLockAll from mixed locks every file")
        check(store.entries.allSatisfy { $0.lockState == .locked }, "every card is locked")
        check(store.entries.flatMap(\.files).allSatisfy(\.locked), "every member is locked")
        let afterAll = ShelfPersistence.load().entries
        check(afterAll.flatMap(\.files).allSatisfy(\.locked), "lock-all written to shelf.json")
        store.toggleLockAll()
        check(store.shelfLockState == .unlocked, "toggleLockAll from locked unlocks every file")
        check(store.entries.flatMap(\.files).allSatisfy { !$0.locked }, "every member is unlocked")
        store.removeAll()
        check(store.shelfLockState == .unlocked, "empty shelf reports unlocked")
        store.toggleLockAll()
        check(store.entries.isEmpty, "toggleLockAll on empty is a no-op")

        if failures > 0 { exit(1) }
        print("== probe7 PASS ==")
    }
}
