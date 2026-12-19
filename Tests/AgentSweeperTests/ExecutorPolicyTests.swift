import XCTest

/// SPEC §4.1 (re-check), §4.4 (root), §4.6 (history), §4.7 (auto clean).
final class ExecutorPolicyTests: XCTestCase {
    var env: TestEnv!

    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    // MARK: §4.1 re-check

    func testWorktreeThatBecameDirtyIsSkipped() throws {
        let git = GitFixture(env: env)
        let (repo, wt) = try git.repoWithWorktree()
        let item = try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: wt)).cleanItem(idleDays: 0)
        XCTAssertEqual(item.safety, .safe)
        try env.write(wt + "/wip.txt", "new work after the scan")

        let runner = RecordingRunner()
        let out = env.executor(runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertFalse(runner.gitArgs.contains { $0.starts(with: ["worktree", "remove"]) }, "never attempted")
        XCTAssertTrue(FS.exists(wt + "/wip.txt"))
    }

    func testPathModifiedAfterScanIsSkipped() throws {
        let dir = try env.mkdir(env.home + "/.cache/uv")
        let f = try env.write(dir + "/sub/file")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400)], ofItemAtPath: f)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400)], ofItemAtPath: dir + "/sub")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400)], ofItemAtPath: dir)
        let item = env.pathItem(dir)
        try env.write(dir + "/sub/new-file", "written after the scan")

        let ops = RecordingFileOps()
        let out = env.executor(fileOps: ops).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testOwnerAppRunningIsSkipped() throws {
        let dir = try env.mkdir(env.home + "/Library-like/Claude/Cache")
        let item = env.pathItem(dir, owners: [KnownApp.claude.bundleID])
        let ops = RecordingFileOps()
        let out = env.executor(runningApps: FakeRunningApps(running: [KnownApp.claude.bundleID]), fileOps: ops)
            .execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(out.first?.reason.contains("Claude") ?? false)
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testGoneItemIsSkipped() throws {
        let path = env.home + "/.npm/_npx/abc"
        var item = env.pathItem(env.home)
        item.path = path; item.action = .delete([path])
        let ops = RecordingFileOps()
        let out = env.executor(fileOps: ops).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testKeepItemIsNeverExecuted() throws {
        let dir = try env.mkdir(env.home + "/.cache/puppeteer")
        let item = env.pathItem(dir, safety: .keep)
        let ops = RecordingFileOps()
        let out = env.executor(fileOps: ops).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testSimulatorWithoutRecheckIsRefused() throws {
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: "", err: "", code: 0) }   // never run anything real
        let udid = UUID().uuidString
        let item = CleanItem(id: udid, category: .simulators, title: "iPhone", path: env.home + "/sim",
                             safety: .review, reason: "test", action: .simctlDelete(udid: udid))
        let out = env.executor(runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testSimulatorDeleteRunsSimctlWithTheUDID() throws {
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: "", err: "", code: 0) }   // never run anything real
        let udid = UUID().uuidString
        let item = CleanItem(id: udid, category: .simulators, title: "iPhone", path: env.home + "/sim",
                             safety: .review, reason: "test", action: .simctlDelete(udid: udid))
        let rechecker = DefaultRechecker(idleDays: 0, runner: runner)
        rechecker.custom[.simulators] = { .current($0) }
        let out = env.executor(rechecker: rechecker, runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done)
        XCTAssertEqual(runner.calls.map(\.executable), [Shell.xcrunPath])
        XCTAssertEqual(runner.calls.first?.args, ["simctl", "delete", udid])

        var bad = item
        bad.action = .simctlDelete(udid: "booted")
        XCTAssertEqual(env.executor(rechecker: rechecker, runner: runner).execute([bad], trigger: .manual).first?.result, .skipped)
        XCTAssertEqual(runner.calls.count, 1)
    }

    // MARK: §4.4 root

    func testRefusesToRunAsRoot() throws {
        let dir = try env.mkdir(env.home + "/.npm/_cacache")
        let ops = RecordingFileOps()
        let out = env.executor(isRoot: { true }, fileOps: ops).execute([env.pathItem(dir)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.exists(dir))
    }

    // MARK: §4.7 auto clean

    func testAutoCleanOnlyDeletesSafeItemsOfEnabledCategories() throws {
        let cache = try env.mkdir(env.home + "/.npm/_cacache")
        let reviewCache = try env.mkdir(env.home + "/.npm/_npx/123")
        let session = try env.mkdir(env.home + "/.claude/projects/-a-b")
        let sim = try env.mkdir(env.home + "/simdir")
        let derived = try env.mkdir(env.home + "/DerivedData/App-abc")

        let items = [
            env.pathItem(cache),                                         // caches, safe, delete → done
            env.pathItem(reviewCache, safety: .review),                  // review → skipped
            env.pathItem(session, category: .sessions, trash: true),     // trash → skipped
            env.pathItem(sim, category: .simulators),                    // category not enabled → skipped
            env.pathItem(derived, category: .build),                     // build, safe, delete → done
        ]
        var sessionDelete = env.pathItem(session, category: .sessions)  // sessions never, even if "enabled"
        sessionDelete.id = "session-delete"

        let ops = RecordingFileOps()
        let ex = env.executor(autoCleanCategories: [.caches, .build, .sessions], fileOps: ops)
        let out = ex.execute(items + [sessionDelete], trigger: .auto)
        XCTAssertEqual(out.map(\.result), [.done, .skipped, .skipped, .skipped, .done, .skipped])
        XCTAssertEqual(ops.removed, [cache, derived])
        XCTAssertTrue(ops.trashed.isEmpty)
        XCTAssertTrue(env.history.load().allSatisfy { $0.trigger == .auto })
    }

    func testAutoCleanRemovesWorktreesOnlyWhenEnabledAndNeverTheirBranch() throws {
        let git = GitFixture(env: env)
        let (repo, wt) = try git.repoWithWorktree()
        let item = try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: wt)).cleanItem(idleDays: 0)
        XCTAssertEqual(item.safety, .safe)
        // Not enabled (the default caches + build): refused, git never runs.
        let runner = RecordingRunner()
        let out = env.executor(runner: runner).execute([item], trigger: .auto)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertTrue(FS.exists(wt))
        // Enabled separately (screen 6 alert): git worktree remove, without --force and without
        // `git branch -d` even though merged-branch deletion is on (that stays a manual decision).
        let rec = RecordingRunner()
        let out2 = env.executor(runner: rec, autoCleanCategories: [.worktrees], deleteMergedBranches: true,
                                environment: AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:]))
            .execute([item], trigger: .auto)
        XCTAssertEqual(out2.first?.result, .done, out2.first?.reason ?? "")
        let calls = rec.calls.map { $0.args.joined(separator: " ") }
        XCTAssertTrue(calls.contains { $0.contains("worktree remove") })
        XCTAssertFalse(calls.contains { $0.contains("--force") || $0.contains("branch -d") || $0.contains("branch -D") })
    }

    func testAutoCleanInTheDevBuildDoesNothing() throws {
        let cache = try env.mkdir(env.home + "/.npm/_cacache")
        let ops = RecordingFileOps()
        let dev = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [:], environment: [:])
        let out = env.executor(fileOps: ops, environment: dev).execute([env.pathItem(cache)], trigger: .auto)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.exists(cache))
    }

    // MARK: §4.6 history

    func testEveryOutcomeIsRecorded() throws {
        let ok = try env.mkdir(env.home + "/.cache/uv")
        let outside = try env.mkdir(env.outside + "/cache")
        let item = env.pathItem(ok)
        _ = env.executor().execute([item, env.pathItem(outside)], trigger: .manual)
        let h = env.history.load()
        XCTAssertEqual(h.count, 2)
        XCTAssertEqual(h[0].result, .done)
        XCTAssertEqual(h[0].path, ok)
        XCTAssertEqual(h[0].action, .delete)
        XCTAssertEqual(h[0].category, .caches)
        XCTAssertEqual(h[0].bytes, 1)
        XCTAssertEqual(h[0].trigger, .manual)
        XCTAssertEqual(h[1].result, .skipped)
        XCTAssertFalse(h[1].reason.isEmpty)
    }
}
