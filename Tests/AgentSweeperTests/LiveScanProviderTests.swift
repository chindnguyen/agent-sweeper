import XCTest

/// The adapter from the real scanners to the UI, on a fake HOME (TestEnv), a fake `simctl` and a
/// throwaway UserDefaults suite. File operations go to `RecordingFileOps`: nothing is ever deleted.
final class LiveScanProviderTests: XCTestCase {
    var env: TestEnv!
    var suite: UserDefaults!
    var suiteName = ""
    var runner: RecordingRunner!
    var ops: RecordingFileOps!

    override func setUpWithError() throws {
        env = try TestEnv()
        suiteName = "AgentSweeperTests.live." + UUID().uuidString
        suite = UserDefaults(suiteName: suiteName)
        runner = RecordingRunner()
        // A well-formed, empty device list: every simulator reads as gone (`{}` alone is an unreadable list).
        runner.fake = { $0.first == "simctl" ? ShellResult(out: #"{"devices":{},"runtimes":[],"devicetypes":[]}"#, err: "", code: 0) : nil }
        ops = RecordingFileOps()
    }

    override func tearDown() {
        suite.removePersistentDomain(forName: suiteName)
        env.cleanup()
    }

    private func provider(enabled: Set<Category> = Set(Category.allCases)) -> LiveScanProvider {
        let settings = AppSettings(defaults: suite)
        settings.projectFolders = [ProjectFolder(path: env.home + "/projects", source: .manual, bookmark: nil),
                                   ProjectFolder(path: "/Volumes/NotPluggedIn-\(UUID().uuidString)/src", source: .manual, bookmark: nil)]
        settings.enabledCategories = enabled
        settings.worktreeIdleDays = 1
        return LiveScanProvider(env: LiveScanEnvironment(home: env.home, settings: settings, runner: runner,
                                                         runningApps: FakeRunningApps(), history: env.history,
                                                         fileOps: ops, disk: { nil }))
    }

    /// npm cache (size measured later), a transcript of a deleted worktree, a repo with a worktree.
    private func makeFixture() throws -> (cache: String, session: String, worktree: String) {
        let cache = try env.mkdir(env.home + "/.npm/_cacache")
        try env.write(cache + "/index-v5/aa/bb", String(repeating: "x", count: 50_000))
        let (repo, wt) = try GitFixture(env: env).repoWithWorktree()
        let dir = env.home + "/.claude/projects/-p-app--claude-worktrees-old"
        let cwd = repo + "/.claude/worktrees/old-one"
        try env.write(dir + "/s1.jsonl", #"{"type":"user","cwd":"\#(cwd)"}"# + "\n")
        // Older than the one-hour grace window (GraceWindow), as real leftovers are.
        let old = Date().addingTimeInterval(-2 * 86400)
        for p in [cache, cache + "/index-v5", cache + "/index-v5/aa", cache + "/index-v5/aa/bb", dir, dir + "/s1.jsonl"] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: p)
        }
        return (cache, dir, wt)
    }

    private func collect(_ p: LiveScanProvider, _ cats: [Category]) async -> [UIScanEvent] {
        var events: [UIScanEvent] = []
        for await e in p.scan(categories: cats) { events.append(e) }
        return events
    }

    func testEventsBecomeUIScansAndSizesArriveLater() async throws {
        let f = try makeFixture()
        let p = provider()
        let events = await collect(p, [.caches, .sessions, .worktrees])

        guard case .completed = events.last else { return XCTFail("last event must be .completed") }
        let started = events.compactMap { e -> Category? in if case .started(let c) = e { return c }; return nil }
        XCTAssertEqual(Set(started), [.caches, .sessions, .worktrees])

        let cacheScans = events.compactMap { e -> CategoryScan? in
            if case .finished(let s) = e, s.category == .caches { return s }; return nil
        }
        // First the list without the size ("—" in the UI), then the measured size.
        let first = try XCTUnwrap(cacheScans.first?.items.first { $0.path == f.cache })
        XCTAssertNil(first.bytes)
        XCTAssertEqual(Fmt.bytes(first.bytes), "—")
        let last = try XCTUnwrap(cacheScans.last?.items.first { $0.path == f.cache })
        XCTAssertGreaterThanOrEqual(last.bytes ?? 0, 50_000)

        let sessions = try XCTUnwrap(events.lastScan(.sessions))
        XCTAssertEqual(sessions.items.first { $0.path == f.session }?.safety, .safe)
        let repoPath = try XCTUnwrap(sessions.items.first { $0.path == f.session }?.repoPath)
        XCTAssertEqual(sessions.repos[repoPath]?.name, "app")

        // Worktree rows show the branch under their name.
        let wts = try XCTUnwrap(events.lastScan(.worktrees))
        let wt = try XCTUnwrap(wts.items.first { FS.resolvedOrSelf($0.path) == FS.resolvedOrSelf(f.worktree) })
        XCTAssertEqual(wts.details[wt.id], "feature")
        XCTAssertEqual(wts.repos[try XCTUnwrap(wt.repoPath)]?.branch, "main")
    }

    func testOnlyEnabledCategoriesAreScanned() async throws {
        _ = try makeFixture()
        let events = await collect(provider(enabled: [.caches]), Category.allCases)
        let cats = Set(events.compactMap { e -> Category? in
            switch e {
            case .started(let c): return c
            case .finished(let s): return s.category
            case .completed: return nil
            }
        })
        XCTAssertEqual(cats, [.caches])
    }

    func testStoreShowsLiveScan() async throws {
        let f = try makeFixture()
        let p = provider()
        let store = await MainActor.run { SweeperStore(provider: p) }
        for await e in p.scan(categories: [.caches]) { await MainActor.run { store.apply(e) } }
        let item = await MainActor.run { store.scan(.caches).items.first { $0.path == f.cache } }
        XCTAssertNotNil(item?.bytes)
        let last = await MainActor.run { store.lastScan }
        XCTAssertNotNil(last)
    }

    /// `makeExecutor()` installs every scanner's own re-check: simulators are re-checked through
    /// simctl (here: gone) instead of being refused as unverifiable, and sessions go to the Trash.
    func testExecutorUsesPerCategoryRechecks() async throws {
        let f = try makeFixture()
        let p = provider()
        let sessions = await collect(p, [.sessions]).lastScan(.sessions)
        let session = try XCTUnwrap(sessions?.items.first { $0.path == f.session })

        let sim = CleanItem(id: "0A0B0C0D-1111-4222-8333-444455556666", category: .simulators, title: "iPhone 17 Test",
                            path: env.home + "/Library/Developer/CoreSimulator/Devices/0A0B0C0D-1111-4222-8333-444455556666", repoPath: nil,
                            safety: .review, reason: "test", bytes: 1, lastUsed: nil, action: .simctlDelete(udid: "0A0B0C0D-1111-4222-8333-444455556666"))
        let out = p.makeExecutor().execute([session, sim], trigger: .manual)
        XCTAssertEqual(out[0].result, .done, out[0].reason)
        XCTAssertEqual(ops.trashed, [f.session])
        XCTAssertEqual(out[1].result, .skipped)
        XCTAssertEqual(out[1].reason, L("No longer exists"), "simctl re-check ran (device not listed)")
        XCTAssertFalse(runner.calls.contains { $0.args.contains("delete") }, "never deletes a simulator here")
        XCTAssertTrue(ops.removed.isEmpty)
        // History goes to the test's own store.
        XCTAssertEqual(env.history.load().count, 2)
    }

    func testUnreachableProjectFolderIsSkipped() throws {
        try env.mkdir(env.home + "/projects")
        let p = provider()
        XCTAssertEqual(p.accessibleProjectFolders, [env.home + "/projects"])
        XCTAssertEqual(AppSettings(defaults: suite).projectFolders.count, 2, "kept in settings")
    }

    func testBranchIsReadFromGitFiles() throws {
        let (_, wt) = try GitFixture(env: env).repoWithWorktree()
        let item = CleanItem(id: wt, category: .worktrees, title: "feature", path: wt, repoPath: nil, safety: .keep,
                             reason: "In use", bytes: nil)
        XCTAssertEqual(ScanAssembler.branch(of: item), "feature")
        var removable = item
        removable.action = .gitWorktreeRemove(repo: "/r", path: wt, branch: "claude/x")
        XCTAssertEqual(ScanAssembler.branch(of: removable), "claude/x")
    }
}

private extension Array where Element == UIScanEvent {
    func lastScan(_ c: Category) -> CategoryScan? {
        compactMap { e -> CategoryScan? in if case .finished(let s) = e, s.category == c { return s }; return nil }.last
    }
}
