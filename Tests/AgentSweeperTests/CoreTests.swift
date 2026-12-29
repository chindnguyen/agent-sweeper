import XCTest

final class ShellTests: XCTestCase {
    func testGitEnvironmentAlwaysDisablesPromptsAndOptionalLocks() {
        let env = Shell.gitEnvironment(base: ["PATH": "/usr/bin", "GIT_TERMINAL_PROMPT": "1"])
        XCTAssertEqual(env["GIT_TERMINAL_PROMPT"], "0")
        XCTAssertEqual(env["GIT_OPTIONAL_LOCKS"], "0")
        XCTAssertEqual(env["PATH"], "/usr/bin")
    }

    func testGitEnvironmentDropsTheCallersGitVariables() {
        let env = Shell.gitEnvironment(base: ["GIT_DIR": "/other/.git", "GIT_WORK_TREE": "/other", "HOME": "/h"])
        XCTAssertNil(env["GIT_DIR"])
        XCTAssertNil(env["GIT_WORK_TREE"])
        XCTAssertEqual(env["HOME"], "/h")
    }

    func testGitCallsCarryTheEnvironment() {
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: "", err: "", code: 0) }
        Shell.git(["status"], in: "/nonexistent-dir", runner: runner)
        XCTAssertEqual(runner.calls.first?.args, Shell.safeGitConfig + ["-C", "/nonexistent-dir", "status"])
        XCTAssertEqual(runner.calls.first?.environment["GIT_TERMINAL_PROMPT"], "0")
        XCTAssertEqual(runner.calls.first?.environment["GIT_OPTIONAL_LOCKS"], "0")
    }

    func testForceFlagsAreRefusedBeforeRunning() {
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: "", err: "", code: 0) }
        for args in [["worktree", "remove", "--force", "/x/y/z"], ["worktree", "remove", "-f", "/x/y/z"],
                     ["branch", "-D", "feature"], ["branch", "--delete", "--force", "feature"], ["clean", "-fdx"],
                     ["reset", "--hard"]] {
            let r = Shell.git(args, in: "/x/y/z", runner: runner)
            XCTAssertEqual(r.code, Shell.refusedCode, "\(args)")
        }
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertNil(Shell.forbiddenGitReason(["worktree", "remove", "/x/y/z"]))
        XCTAssertNil(Shell.forbiddenGitReason(["branch", "-d", "feature"]))
    }
}

final class FSTests: XCTestCase {
    var env: TestEnv!
    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    func testNewestMtimeRespectsDepth() throws {
        let root = try env.mkdir(env.home + "/agent")
        let old = Date(timeIntervalSinceNow: -10 * 86400)
        let deep = try env.write(root + "/a/b/c/d.txt")
        for p in [deep, root + "/a/b/c", root + "/a/b", root + "/a", root] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: p)
        }
        let newDeep = Date(timeIntervalSinceNow: -60)
        try FileManager.default.setAttributes([.modificationDate: newDeep], ofItemAtPath: deep)   // depth 4
        let m3 = try XCTUnwrap(FS.newestMtime(root, maxDepth: 3))
        XCTAssertLessThan(m3, Date(timeIntervalSinceNow: -86400), "depth 4 not seen at depth 3")
        let m4 = try XCTUnwrap(FS.newestMtime(root, maxDepth: 4))
        XCTAssertEqual(m4.timeIntervalSince1970, newDeep.timeIntervalSince1970, accuracy: 1)
    }

    func testSizeAndKinds() throws {
        let f = try env.write(env.home + "/s/file.bin", String(repeating: "x", count: 10_000))
        try FileManager.default.createSymbolicLink(atPath: env.home + "/s/link", withDestinationPath: f)
        XCTAssertEqual(FS.kind(f), .file)
        XCTAssertEqual(FS.kind(env.home + "/s/link"), .symlink)
        XCTAssertEqual(FS.kind(env.home + "/s"), .directory)
        XCTAssertNil(FS.kind(env.home + "/nope"))
        XCTAssertGreaterThanOrEqual(FS.allocatedSize(env.home + "/s"), 10_000)
    }
}

final class RepoIndexTests: XCTestCase {
    var env: TestEnv!
    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    func testNormalizeRemote() {
        XCTAssertEqual(RepoIndex.normalizeRemote("git@github.com:o/r.git"), "github.com/o/r")
        XCTAssertEqual(RepoIndex.normalizeRemote("https://github.com/o/r.git"), "github.com/o/r")
        XCTAssertEqual(RepoIndex.normalizeRemote("https://user@github.com/o/r"), "github.com/o/r")
        XCTAssertEqual(RepoIndex.normalizeRemote("ssh://git@gitlab.com:2222/g/r.git"), "gitlab.com/g/r")
        XCTAssertEqual(RepoIndex.normalizeRemote("github.com/o/r/"), "github.com/o/r")
    }

    func testFindReposAndMapPaths() throws {
        let git = GitFixture(env: env)
        let (repo, wt) = try git.repoWithWorktree()
        let nested = try env.mkdir(env.home + "/projects/group/svc")
        try git.git(nested, "init", "-q", "-b", "main")
        try env.write(env.home + "/projects/app/App.xcodeproj/project.pbxproj",
                      "PRODUCT_BUNDLE_IDENTIFIER = com.example.demobudget;\nPRODUCT_BUNDLE_IDENTIFIER = \"$(BASE).tests\";\n")

        let projects = env.home + "/projects"
        // Same folder listed twice → each repo once.
        XCTAssertEqual(RepoIndex.findRepos(roots: [projects, projects]), [repo, nested])

        let index = RepoIndex.build(projectFolders: [projects])
        XCTAssertEqual(index.repos.map(\.path), [repo, nested])
        let app = try XCTUnwrap(index.repo(atRoot: repo))
        XCTAssertEqual(app.branch, "main")
        XCTAssertEqual(app.bundleIDs, ["com.example.demobudget"])
        XCTAssertNotNil(app.remote)

        XCTAssertEqual(RepoIndex.repoRoot(for: wt), repo, "linked worktree → main repo")
        XCTAssertEqual(RepoIndex.repoRoot(for: repo + "/src/deleted/file.swift"), repo, "missing path")
        XCTAssertEqual(RepoIndex.repoRoot(for: repo + "/.claude/worktrees/gone-xyz"), repo)
        XCTAssertEqual(index.repo(for: wt)?.path, repo)
        XCTAssertNil(RepoIndex.repoRoot(for: env.outside + "/nothing"))
    }
}

final class SettingsTests: XCTestCase {
    var defaults: UserDefaults!
    var suite: String!

    override func setUp() {
        suite = "AgentSweeperTests-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testDefaults() {
        let s = AppSettings(defaults: defaults)
        XCTAssertEqual(s.language, .system)
        XCTAssertEqual(s.appearance, .system)
        XCTAssertEqual(s.worktreeIdleDays, 7)
        XCTAssertEqual(s.staleDays, 30)
        XCTAssertEqual(s.enabledCategories, Set(Category.agentCategories), "the user's files start off (SPEC §13)")
        XCTAssertFalse(s.deleteMergedBranches)
        XCTAssertTrue(s.launchAtLogin)
        XCTAssertTrue(s.showMenuBarIcon)
        XCTAssertEqual(s.rescanIntervalHours, 6)
        XCTAssertFalse(s.autoCleanEnabled)
        XCTAssertEqual(s.autoCleanFreeBelowGB, 30)
        XCTAssertEqual(s.autoCleanReclaimAboveGB, 10)
        XCTAssertNil(s.autoCleanSchedule)
        XCTAssertEqual(s.autoCleanCategories, [.caches, .build])
        XCTAssertEqual(s.autoCleanGraceSeconds, 60)
        XCTAssertTrue(s.alertsEnabled)
        XCTAssertEqual(s.alertsWarnBelowGB, 30)
        XCTAssertEqual(s.alertsCriticalBelowGB, 10)
        XCTAssertFalse(s.onboardingCompleted)
        XCTAssertTrue(s.projectFolders.isEmpty)
    }

    func testGuardrails() {
        let s = AppSettings(defaults: defaults)
        s.autoCleanGraceSeconds = 0
        XCTAssertEqual(s.autoCleanGraceSeconds, 60)
        s.autoCleanCategories = [.caches, .sessions, .agentData]
        XCTAssertEqual(s.autoCleanCategories, [.caches])
        defaults.set(["caches", "sessions"], forKey: SettingsKey.autoCleanCategories)
        XCTAssertEqual(s.autoCleanCategories, [.caches])
        s.autoCleanFreeBelowGB = nil
        XCTAssertNil(s.autoCleanFreeBelowGB)
    }

    /// A fresh install gets the first-run setup and the defaults.
    func testFreshInstallKeepsOnboarding() {
        let s = AppSettings(defaults: defaults)
        XCTAssertFalse(s.onboardingCompleted)
        XCTAssertTrue(s.projectFolders.isEmpty)
        XCTAssertTrue(s.launchAtLogin)
    }
}

final class HistoryTests: XCTestCase {
    func testAppendAndLoadRoundTrip() throws {
        let env = try TestEnv()
        defer { env.cleanup() }
        let h = env.history
        let e = HistoryEntry(date: Date(timeIntervalSince1970: 1_800_000_000), category: .worktrees, path: "/a/b/c",
                             action: .gitWorktreeRemove, bytes: 42, result: .failed, reason: "dirty", trigger: .manual)
        XCTAssertTrue(h.append(e))
        XCTAssertTrue(h.append(e))
        XCTAssertEqual(h.load(), [e, e])
        let raw = try String(contentsOf: h.fileURL, encoding: .utf8)
        XCTAssertEqual(raw.split(separator: "\n").count, 2, "one JSON object per line")
    }

    /// The end of a long history is read without the rest, and gives what the whole file would.
    func testRecentEntriesOfALongHistory() throws {
        let env = try TestEnv()
        defer { env.cleanup() }
        let h = env.history
        XCTAssertEqual(h.loadRecent(5), [])
        for i in 0..<5 {
            h.append(HistoryEntry(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)), category: .caches, path: "/é/\(i)",
                                  action: .delete, bytes: 1, result: .done, reason: "ok", trigger: .manual))
        }
        XCTAssertEqual(h.loadRecent(200), h.load())
        XCTAssertEqual(h.loadRecent(2), Array(h.load().suffix(2)))
        // Past the first window, with a line that does not parse and one longer than the window.
        let lines = try String(contentsOf: h.fileURL, encoding: .utf8)
        let text = String(repeating: lines, count: 1000) + "not json\n" + lines + String(repeating: "x", count: 300_000) + "\n" + lines
        try text.write(to: h.fileURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(h.loadRecent(200), Array(h.load().suffix(200)))
        XCTAssertEqual(h.loadRecent(3000), Array(h.load().suffix(3000)))
    }
}

final class ModelTests: XCTestCase {
    func testMergedCleanWorktreesWaitLess() {
        func wt(idle: Int, changed: Int = 0, untracked: Int = 0, unpushed: Int = 0, merged: Bool = true,
                locked: Bool = false) -> WorktreeInfo {
            WorktreeInfo(repo: "/r/e/repo", path: "/r/e/wt", branch: "b", idle: idle, changed: changed,
                         untracked: untracked, unpushed: unpushed, merged: merged, locked: locked, isMissing: false)
        }
        // Done (merged, clean): the shorter wait applies.
        XCTAssertEqual(wt(idle: 3).cleanItem(idleDays: 7, mergedIdleDays: 3).safety, .safe)
        let recent = wt(idle: 2).cleanItem(idleDays: 7, mergedIdleDays: 3)
        XCTAssertEqual(recent.safety, .keep)
        XCTAssertEqual(recent.reason, L("Used 2 days ago; kept for 3 days after last use"))
        // Not done: the general wait, and past it still kept.
        XCTAssertEqual(wt(idle: 4, merged: false).cleanItem(idleDays: 7, mergedIdleDays: 3).reason,
                       L("Used 4 days ago; kept for 7 days after last use"))
        XCTAssertEqual(wt(idle: 30, merged: false).cleanItem(idleDays: 7, mergedIdleDays: 3).safety, .keep)
        XCTAssertEqual(wt(idle: 4, changed: 1).cleanItem(idleDays: 7, mergedIdleDays: 3).safety, .keep)
        XCTAssertEqual(wt(idle: 4, unpushed: 1).cleanItem(idleDays: 7, mergedIdleDays: 3).safety, .keep)
        XCTAssertEqual(wt(idle: 4, locked: true).cleanItem(idleDays: 7, mergedIdleDays: 3).safety, .keep)
        // Without the setting, one threshold as before.
        XCTAssertEqual(wt(idle: 4).cleanItem(idleDays: 7).safety, .keep)
    }

    func testMergedIdleDaysStaysWithinTheGeneralThreshold() throws {
        let name = "merged-idle-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        let s = AppSettings(defaults: suite)
        XCTAssertEqual(s.worktreeMergedIdleDays, 3)
        s.worktreeMergedIdleDays = 0
        XCTAssertEqual(s.worktreeMergedIdleDays, 1)
        s.worktreeIdleDays = 2; s.worktreeMergedIdleDays = 5
        XCTAssertEqual(s.worktreeMergedIdleDays, 2)
    }

    func testWorktreeStatusMappingMatches1_0() {
        func wt(idle: Int = 30, changed: Int = 0, untracked: Int = 0, unpushed: Int = 0, merged: Bool = true,
                locked: Bool = false, missing: Bool = false) -> WorktreeInfo {
            WorktreeInfo(repo: "/r/e/repo", path: "/r/e/wt", branch: "b", idle: idle, changed: changed,
                         untracked: untracked, unpushed: unpushed, merged: merged, locked: locked, isMissing: missing)
        }
        XCTAssertEqual(wt().cleanItem(idleDays: 7).safety, .safe)
        XCTAssertEqual(wt(missing: true).cleanItem(idleDays: 7).action?.kind, .gitWorktreePrune)
        XCTAssertEqual(wt(idle: 3).cleanItem(idleDays: 7).safety, .keep)
        XCTAssertEqual(wt(locked: true).cleanItem(idleDays: 7).safety, .keep)
        XCTAssertEqual(wt(changed: 1).cleanItem(idleDays: 7).safety, .keep)
        XCTAssertEqual(wt(untracked: 1).cleanItem(idleDays: 7).safety, .keep)
        XCTAssertEqual(wt(unpushed: 1).cleanItem(idleDays: 7).safety, .keep)
        XCTAssertEqual(wt(merged: false).cleanItem(idleDays: 7).safety, .keep)
        XCTAssertEqual(wt(idle: 3, locked: true).status(idleDays: 7), .active, "1.0 order: active before locked")
        // Security review fixes.
        XCTAssertEqual(wt(locked: true, missing: true).cleanItem(idleDays: 7).safety, .keep, "git never prunes a locked worktree")
        var off = wt(missing: false); off.isOffline = true
        XCTAssertEqual(off.cleanItem(idleDays: 7).safety, .keep, "drive not connected")
        XCTAssertNil(off.cleanItem(idleDays: 7).action)
        let detached = WorktreeInfo(repo: "/r/e/repo", path: "/r/e/wt", branch: "(detached)", idle: 0, changed: 0,
                                    untracked: 0, unpushed: 0, merged: true, locked: false, isMissing: true)
        XCTAssertEqual(detached.cleanItem(idleDays: 7).safety, .review, "detached HEAD may hold the only copy of commits")
    }

    func testParseStatus() {
        let out = "M a.swift\0MM b.swift\0R  new.txt\0old.txt\0?? notes/x.md\0A  added.c\0!! ignored\0"
        let r = WorktreeInspector.parseStatus(out)
        XCTAssertEqual(r.changed, ["a.swift", "b.swift", "new.txt", "added.c"])
        XCTAssertEqual(r.untracked, ["notes/x.md"])
        XCTAssertEqual(WorktreeInspector.parseStatus(" M a\0").changed, ["a"])
    }

    func testGroupingByRepo() {
        let a = CleanItem(id: "1", category: .sessions, title: "a", path: "/x/y/a", repoPath: "/r/e/app",
                          safety: .safe, reason: "", bytes: 10)
        let b = CleanItem(id: "2", category: .sessions, title: "b", path: "/x/y/b", repoPath: nil,
                          safety: .review, reason: "", bytes: 5)
        let c = CleanItem(id: "3", category: .sessions, title: "c", path: "/x/y/c", repoPath: "/r/e/app",
                          safety: .keep, reason: "", bytes: 1)
        let groups = ItemGroup.byRepo([a, b, c])
        XCTAssertEqual(groups.map(\.title), ["app", L("No repo")])
        XCTAssertEqual(groups[0].totalBytes, 11)
        XCTAssertEqual(groups[0].items.count, 2)
    }
}
