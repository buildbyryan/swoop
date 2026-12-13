import Foundation

// Headless probe for persistence across restarts, compiled against the REAL app sources
// (ShelfEntry.swift + ShelfPersistence.swift + SwoopLog.swift). Isolation via
// SWOOP_APP_SUPPORT / SWOOP_PROBE_HOME env (compiled -D DEBUG); HOME redirection
// does NOT work — FileManager resolves the real user dir via getpwuid.
// Security-scope start/stop is exercised but its sandbox semantics can only be
// proven inside the sandboxed app (hand-tested in the real app).

@main @MainActor struct Probe {
    static func main() {
        var failures = 0
        func check(_ cond: Bool, _ name: String) {
            print((cond ? "PASS" : "FAIL") + "  " + name)
            if !cond { failures += 1 }
        }

        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        // Isolation self-check FIRST: if the injected root is not in effect, every
        // later write would hit the real user directory — bail out immediately.
        guard let injectedRoot = env["SWOOP_APP_SUPPORT"],
              SwoopPaths.applicationSupport.path == injectedRoot else {
            print("FAIL  isolation: SWOOP_APP_SUPPORT not in effect — aborting before touching real files")
            exit(1)
        }
        check(true, "isolation: persistence root is the injected scratch dir")
        let probeHome = URL(fileURLWithPath: env["SWOOP_PROBE_HOME"] ?? NSTemporaryDirectory())
        let work = probeHome.appendingPathComponent("work", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)

        // 1. Bookmark creation + resolution on a real file
        let fileA = work.appendingPathComponent("alpha.txt")
        try! "hello".write(to: fileA, atomically: true, encoding: .utf8)
        let bm = ShelfBookmark.make(for: fileA)
        check(bm != nil, "bookmark created for live file")

        if let bm {
            let res1 = ShelfBookmark.resolve(bm)
            check(res1?.url.standardizedFileURL.path == fileA.standardizedFileURL.path, "bookmark resolves to original path")

            // 2. Rename tracking: bookmark must follow the file to its new name
            let fileB = work.appendingPathComponent("beta.txt")
            try! fm.moveItem(at: fileA, to: fileB)
            let res2 = ShelfBookmark.resolve(bm)
            check(res2?.url.standardizedFileURL.path == fileB.standardizedFileURL.path, "bookmark tracks rename alpha->beta")

            // 3. Snapshot round-trip through the real save/load path
            let entry = ShelfEntry(files: [ShelfFile(url: fileB, bookmark: bm)])
            ShelfPersistence.save([entry])
            let outcome = ShelfPersistence.load()
            let loaded = outcome.entries
            check(!outcome.corrupt, "clean snapshot not flagged corrupt")
            check(loaded.count == 1, "snapshot round-trip entry count")
            check(loaded.first?.id == entry.id, "snapshot preserves entry id")
            check(loaded.first?.files.first?.bookmark == bm, "snapshot preserves bookmark bytes")
            check(loaded.first?.files.first?.url.lastPathComponent == "beta.txt", "snapshot preserves url")

            // 4. Deleted file: resolution must fail cleanly (restore would drop the entry)
            try! fm.removeItem(at: fileB)
            check(ShelfBookmark.resolve(bm) == nil, "bookmark of deleted file resolves to nil")
        }

        // 5. Corrupt snapshot: load must return empty + corrupt flag, not crash
        let appSupport = SwoopPaths.applicationSupport
        try! "not json {{{".write(to: appSupport.appendingPathComponent("shelf.json"), atomically: true, encoding: .utf8)
        let corruptOutcome = ShelfPersistence.load()
        check(corruptOutcome.entries.isEmpty, "corrupt shelf.json loads as empty without crash")
        check(corruptOutcome.corrupt, "corrupt shelf.json IS flagged corrupt (sweep guard)")

        // 6. Missing snapshot: clean empty, NOT corrupt
        try? fm.removeItem(at: appSupport.appendingPathComponent("shelf.json"))
        let missingOutcome = ShelfPersistence.load()
        check(missingOutcome.entries.isEmpty, "missing shelf.json loads as empty")
        check(!missingOutcome.corrupt, "missing shelf.json is NOT flagged corrupt")

        // 7. Model semantics parity (title/isStack/subtitle shape)
        let u1 = work.appendingPathComponent("x.png"), u2 = work.appendingPathComponent("y.png")
        let stack = ShelfEntry(files: [ShelfFile(url: u1, bookmark: nil), ShelfFile(url: u2, bookmark: nil)])
        check(stack.isStack && stack.title == "2 files", "stack title semantics")
        let single = ShelfEntry(files: [ShelfFile(url: u1, bookmark: nil)])
        check(!single.isStack && single.title == "x.png", "single title semantics")
        check(single.urls == [u1], "urls accessor")

        // 8. SwoopLog append safety: appends accumulate, a failed open must DROP
        //    the line — never rewrite the file (the old atomic-write fallback
        //    silently replaced the whole file: new inode, history gone) — and
        //    every line mirrors into Application Support, out of the Logs
        //    directories an external cleaner zeroed on 2026-07-24.
        let logURL = URL(fileURLWithPath: injectedRoot)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("swoop.log")
        let mirrorURL = URL(fileURLWithPath: injectedRoot)
            .appendingPathComponent("swoop.mirror.log")
        SwoopLog.write("probe: log line one")
        SwoopLog.write("probe: log line two")
        let logBefore = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        check(logBefore.contains("probe: log line one") && logBefore.contains("probe: log line two"),
              "log appends accumulate across writes")
        let mirrorText = (try? String(contentsOf: mirrorURL, encoding: .utf8)) ?? ""
        check(mirrorText.contains("probe: log line one") && mirrorText.contains("probe: log line two"),
              "mirror in Application Support carries the same lines (cleaner-proof)")
        try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: logURL.path)
        SwoopLog.write("probe: must be dropped")
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: logURL.path)
        let logAfter = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        check(logAfter == logBefore,
              "unwritable log: line dropped, existing history untouched (no rewrite)")

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
        exit(failures == 0 ? 0 : 1)
    }
}
