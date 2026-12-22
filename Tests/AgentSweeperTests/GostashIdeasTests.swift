import XCTest

/// Ideas taken from egoist/gostash: a one-hour grace window, the Go caches (read-only module
/// folders), and one automatic clean at a time across running copies.
final class GostashIdeasTests: ScannerTestCase {
    private func cacheItem(_ path: String, usedAgo: TimeInterval, category: Category = .caches) -> CleanItem {
        CleanItem(id: path, category: category, title: "x", path: path, repoPath: nil, safety: .safe, reason: "r",
                  bytes: 1, lastUsed: Date().addingTimeInterval(-usedAgo), action: .delete([path]))
    }

    func testGraceWindowKeepsWhatChangedThisHour() {
        let now = Date()
        let fresh = GraceWindow.apply(cacheItem("/a", usedAgo: 600), now: now)
        XCTAssertEqual(fresh.safety, .keep)
        XCTAssertNil(fresh.action, "a kept item can never be selected")
        XCTAssertEqual(fresh.reason, L("Changed less than an hour ago; may be in use"))
        XCTAssertEqual(GraceWindow.apply(cacheItem("/b", usedAgo: 7200), now: now).safety, .safe)
        XCTAssertEqual(GraceWindow.apply(cacheItem("/c", usedAgo: -600), now: now).safety, .keep, "future mtime")
        XCTAssertEqual(GraceWindow.apply(cacheItem("/d", usedAgo: 600, category: .worktrees), now: now).safety, .safe,
                       "worktrees have their own idle rule")
        XCTAssertEqual(GraceWindow.apply(cacheItem("/e", usedAgo: 600, category: .installers), now: now).safety, .safe)
    }

    /// Applied in the engine (every scan) and in the re-check right before acting.
    func testGraceWindowInScanAndRecheck() async throws {
        let npm = try env.mkdir(env.home + "/.npm/_cacache")
        try env.write(npm + "/index", "x")
        let engine = ScanEngine(scanners: [CacheScanner()])
        let items = await engine.scanAll(ctx())
        XCTAssertEqual(try item(items, "npm cache").safety, .keep, "written just now")

        try age(npm, days: 2)
        let old = try item(await engine.scanAll(ctx()), "npm cache")
        XCTAssertEqual(old.safety, .safe)
        let rechecker = DefaultRechecker(idleDays: 7)
        engine.installRechecks(on: rechecker) { self.ctx() }
        try env.write(npm + "/index", "changed")   // touched between scan and clean
        guard case .current(let now) = rechecker.recheck(old) else { return XCTFail("expected current") }
        XCTAssertEqual(now.safety, .keep)
    }

    func testGoCachesAreListed() async throws {
        let mod = try env.mkdir(env.home + "/go/pkg/mod/github.com/x/y@v1.0.0")
        try env.write(mod + "/go.mod", "module y")
        try env.mkdir(env.home + "/go/pkg/mod/cache/download")
        let build = try env.mkdir(env.home + "/Library/Caches/go-build/ab")
        try env.write(build + "/f", "x")
        try env.write(env.home + "/Library/Caches/go-build/trim.txt", "1")
        let c = ctx()
        let titles = CacheScanner.candidates(c, environment: [:]).map(\.title)
        XCTAssertTrue(titles.contains("Go module cache"))
        XCTAssertTrue(titles.contains("Go build cache"))
        let gomod = try env.mkdir(env.home + "/custom/mod")
        try env.mkdir(gomod + "/cache/download")
        let custom = CacheScanner.candidates(c, environment: ["GOMODCACHE": gomod]).first { $0.title == "Go module cache" }
        XCTAssertEqual(custom?.path, gomod)
        // GOPATH lists several folders: the first one counts, as for go itself.
        let gp = try env.mkdir(env.home + "/gp/pkg/mod/cache/download")
        let multi = CacheScanner.candidates(c, environment: ["GOPATH": env.home + "/gp:" + env.home + "/other"])
            .first { $0.title == "Go module cache" }
        XCTAssertEqual(multi?.path, env.home + "/gp/pkg/mod")
        XCTAssertTrue(FS.isDirectory(gp))
        XCTAssertTrue(PackageTool.go.matches("/usr/local/go/bin/go build ./..."))
        XCTAssertTrue(PackageTool.go.matches("/Users/me/go/bin/gopls"))
        XCTAssertFalse(PackageTool.go.matches("/usr/bin/git status"))
    }

    /// A variable that points at a folder of code (GOMODCACHE=~/go, GOCACHE=~/code) never offers it.
    func testGoVariablePointingAtCodeIsNotACache() throws {
        try env.mkdir(env.home + "/go/src/example.com/app")
        try env.mkdir(env.home + "/go/pkg/mod/cache/download")   // even with a real cache inside
        try env.mkdir(env.home + "/code/.git")
        try env.write(env.home + "/code/README", "my project")
        let got = CacheScanner.candidates(ctx(), environment: ["GOMODCACHE": env.home + "/go", "GOCACHE": env.home + "/code"])
        XCTAssertNil(got.first { $0.path == env.home + "/go" })
        XCTAssertNil(got.first { $0.path == env.home + "/code" })
        // And the Executor's allowlist refuses ~/go itself and anything in ~/go/src, ~/go/bin.
        let a = PathAllowlist(home: env.home)
        XCTAssertFalse(a.check(env.home + "/go").isAllowed)
        XCTAssertFalse(a.check(env.home + "/go/pkg").isAllowed)
        XCTAssertFalse(a.check(env.home + "/go/src/example.com/app").isAllowed)
        XCTAssertFalse(a.check(env.home + "/go/bin/tool").isAllowed)
        XCTAssertTrue(a.check(env.home + "/go/pkg/mod").isAllowed)
    }

    func testFutureDateHasItsOwnReason() {
        let i = GraceWindow.apply(cacheItem("/f", usedAgo: -86400 * 365), now: Date())
        XCTAssertEqual(i.safety, .keep)
        XCTAssertEqual(i.reason, L("Has a modification date in the future; check the clock or the files"))
    }

    /// The run that finds another copy cleaning still writes one history line per item.
    func testSkipAllStillWritesHistory() throws {
        let p = try env.mkdir(env.home + "/.npm/_cacache")
        let item = cacheItem(p, usedAgo: 86400 * 3)
        let ops = RecordingFileOps()
        let out = env.executor(fileOps: ops).execute([item], trigger: .auto, skipAll: L("Another copy of Agent Sweeper is cleaning"))
        XCTAssertEqual(out.map(\.result), [.skipped])
        XCTAssertTrue(ops.removed.isEmpty && ops.trashed.isEmpty)
        let h = env.history.load()
        XCTAssertEqual(h.count, 1)
        XCTAssertEqual(h.first?.reason, L("Another copy of Agent Sweeper is cleaning"))
        XCTAssertEqual(h.first?.trigger, .auto)
    }

    /// A worktree on an unborn branch (HEAD all zeros) or a missing commit does not fail the batch.
    func testBatchedCommitTimesSurviveABadHead() throws {
        let (repo, _) = try GitFixture(env: env).repoWithWorktree()
        let head = ProcessRunner().run("/usr/bin/git", ["-C", repo, "rev-parse", "HEAD"], environment: [:])
            .out.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(head.count, 40)
        let facts = WorktreeInspector(runner: ProcessRunner()).repoFacts(
            repo: repo, main: "main", heads: [head, String(repeating: "0", count: 40), String(repeating: "ab", count: 20)])
        XCTAssertNotNil(facts.commitTimes[head])
    }

    /// ~/.hermes untouched since October, but Orca updated its plugin there, rewrote config.yaml with a
    /// backup, and something opened state.db (state.db-shm): none of that is using Hermes.
    func testAgentFolderIgnoresWhatOtherToolsTouch() throws {
        let h = try env.mkdir(env.home + "/.hermes")
        try env.write(h + "/state.db", "db")
        try env.write(h + "/sessions/s1.json", "{}")
        try age(h, days: 60)
        try env.write(h + "/state.db-shm", "x")
        try env.write(h + "/config.yaml", "x")
        try env.write(h + "/config.yaml.bak", "x")
        try env.write(h + "/plugins/orca-status/plugin.yaml", "x")
        try env.write(h + "/backups/config/config.yaml.good", "x")
        try env.write(h + "/auth.lock", "")
        let item = try XCTUnwrap(AgentDataScanner.item(h, ctx(staleDays: 15)))
        XCTAssertEqual(item.safety, .review, "not used for 60 days")
        XCTAssertLessThan(item.lastUsed ?? Date(), Date().addingTimeInterval(-50 * 86400))
        try env.write(h + "/sessions/s2.json", "{}")   // a real session
        XCTAssertEqual(try XCTUnwrap(AgentDataScanner.item(h, ctx(staleDays: 15))).safety, .keep)
    }

    /// Simulators: the newest app install is the last use, not the data folder an Xcode update touched.
    func testSimulatorLastUsedIsTheNewestInstall() throws {
        let dir = try env.mkdir(env.base + "/dev1")
        try env.mkdir(dir + "/data")
        let installed = Date().addingTimeInterval(-40 * 86400)
        let apps = [SimulatorScanner.InstalledApp(bundleID: "a", name: "A", installedAt: installed),
                    SimulatorScanner.InstalledApp(bundleID: "b", name: "B", installedAt: installed.addingTimeInterval(-86400))]
        XCTAssertEqual(SimulatorScanner.lastUsed(deviceDir: dir, apps: apps), installed)
        XCTAssertEqual(SimulatorScanner.lastUsed(deviceDir: dir, apps: []), FS.mtime(dir + "/data"), "no app: the data folder")
    }

    /// Go makes module folders read-only (0555): deleting needs write permission on them first.
    func testReadOnlyTreeIsRemoved() throws {
        let root = try env.mkdir(env.base + "/ro")
        let inner = try env.mkdir(root + "/m@v1/sub")
        try env.write(inner + "/f.go", "package x")
        let outside = try env.mkdir(env.base + "/elsewhere")
        try env.write(outside + "/keep.txt", "k")
        symlink(outside, root + "/m@v1/link")
        for d in [inner, root + "/m@v1", root] { chmod(d, 0o555) }
        XCTAssertThrowsError(try FileManager.default.removeItem(atPath: root + "/m@v1/sub/f.go"))
        try SystemFileOps().remove(root)
        XCTAssertFalse(FS.exists(root))
        XCTAssertTrue(FS.exists(outside + "/keep.txt"), "a symlink inside is never followed")
    }

    func testOneAutomaticCleanAtATime() throws {
        let url = URL(fileURLWithPath: env.base + "/locks/test.lock")
        let outer: Int?? = ProcessLock.tryRun(at: url) {
            ProcessLock.tryRun(at: url) { 1 }   // a second holder (another open file) is refused
        }
        XCTAssertEqual(outer, .some(nil))
        XCTAssertEqual(ProcessLock.tryRun(at: url) { 2 }, 2, "free again once released")

        let refused: Error?? = ProcessLock.tryRun(at: url) { () -> Error? in
            do {
                try ProcessLock.runExclusively(at: url) { XCTFail("ran without the lock") }
                return nil
            } catch { return error }
        }
        XCTAssertEqual((refused ?? nil) as? ProcessLock.Failure, .busy)
        XCTAssertEqual(try ProcessLock.runExclusively(at: url) { 3 }, 3)
        // No lock file possible: refused, never run anyway.
        let blocked = URL(fileURLWithPath: "/dev/null/x.lock")
        XCTAssertThrowsError(try ProcessLock.runExclusively(at: blocked) { XCTFail("ran without the lock") }) {
            XCTAssertEqual($0 as? ProcessLock.Failure, .unavailable)
        }
    }
}
