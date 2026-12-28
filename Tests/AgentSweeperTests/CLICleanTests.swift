import XCTest

/// Rules of a command-line run, enforced by the Executor itself.
final class CLICleanTests: XCTestCase {
    private var env: TestEnv!

    override func setUpWithError() throws {
        env = try TestEnv()
        L10n.override = .en
    }

    override func tearDown() { L10n.override = nil; env.cleanup() }

    private struct FakeInUse: InUseChecking {
        var why: String?
        func reason(for paths: [String]) -> String? { why }
    }

    private struct FakeDetails: ProcessDetailsReading {
        var folders: [Int32: String]
        var programs: [Int32: String] = [:]
        func executablePath(_ pid: Int32) -> String? { programs[pid] }
        func startTime(_ pid: Int32) -> Date? { nil }
        func workingDirectory(_ pid: Int32) -> String? { folders[pid] }
    }

    private func executor(_ categories: Set<Category>, ops: FileOperating = RecordingFileOps(), runner: CommandRunning = ProcessRunner(),
                          inUse: InUseChecking? = FakeInUse()) -> Executor {
        Executor(policy: ExecutorPolicy(home: env.home, deleteMergedBranches: true, cliCategories: categories),
                 rechecker: DefaultRechecker(idleDays: 0, runner: runner), runningApps: FakeRunningApps(),
                 history: env.history, runner: runner, fileOps: ops, isRoot: { false }, inUse: inUse)
    }

    private func item(_ category: Category, _ action: CleanAction, safety: Safety = .safe) -> CleanItem {
        CleanItem(id: "i", category: category, title: "i", path: env.home + "/i", safety: safety, reason: "r",
                  bytes: 1, lastUsed: nil, action: action)
    }

    func testSelectorAllowsOnlyItsCategoriesAndActions() {
        let all = Set(Category.allCases), p = env.home + "/i"
        let udid = "11111111-2222-3333-4444-555555555555"
        for ok in [item(.caches, .delete([p])), item(.build, .delete([p])), item(.sessions, .trash([p])),
                   item(.worktrees, .gitWorktreeRemove(repo: "/r", path: p, branch: nil)),
                   item(.worktrees, .gitWorktreePrune(repo: "/r", path: p))] {
            XCTAssertNil(CLICleanSelector.refusal(ok, categories: all), "\(ok.category)")
        }
        for bad in [item(.caches, .trash([p])), item(.sessions, .delete([p])), item(.agentData, .trash([p])),
                    item(.installers, .trash([p])), item(.screenshots, .trash([p])),
                    item(.simulators, .simctlDelete(udid: udid)), item(.simulators, .simctlErase(udid: udid)),
                    item(.simulators, .simctlShutdown(udid: udid)), item(.caches, .delete([p]), safety: .review),
                    item(.caches, .delete([p]), safety: .keep)] {
            XCTAssertNotNil(CLICleanSelector.refusal(bad, categories: all), "\(bad.category) \(bad.safety)")
            let runner = RecordingRunner()
            let ops = RecordingFileOps()
            let out = executor(all, ops: ops, runner: runner).execute([bad], trigger: .cli)
            XCTAssertEqual(out.map(\.result), [.skipped])
            XCTAssertTrue(ops.touched.isEmpty && runner.calls.isEmpty)
        }
    }

    func testRunsOnlyTheCategoriesOfThisRunAndRecordsTheTrigger() throws {
        let p = try env.mkdir(env.home + "/.npm/_cacache")
        let ops = RecordingFileOps()
        XCTAssertEqual(executor([], ops: ops).execute([env.pathItem(p)], trigger: .cli).map(\.result), [.skipped], "no category by default")
        XCTAssertEqual(executor([.build], ops: ops).execute([env.pathItem(p)], trigger: .cli).map(\.result), [.skipped])
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertEqual(executor([.caches], ops: ops).execute([env.pathItem(p)], trigger: .cli).map(\.result), [.done])
        XCTAssertEqual(ops.removed, [p])
        XCTAssertEqual(env.history.load().map(\.trigger), [.cli, .cli, .cli])
    }

    func testAnythingInUseOrUnknownIsSkipped() throws {
        let p = try env.mkdir(env.home + "/.npm/_npx/abc")
        let ops = RecordingFileOps()
        let busy = executor([.caches], ops: ops, inUse: FakeInUse(why: "In use by node")).execute([env.pathItem(p)], trigger: .cli)
        XCTAssertEqual(busy.first?.reason, "In use by node")
        XCTAssertEqual(executor([.caches], ops: ops, inUse: nil).execute([env.pathItem(p)], trigger: .cli).map(\.result), [.skipped])
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertEqual(executor([.caches], ops: ops, inUse: nil).execute([env.pathItem(p)], trigger: .manual).map(\.result), [.skipped],
                       "the app checks caches too")
        for trigger in [Trigger.manual, .auto] {
            let out = env.executor(fileOps: ops, inUse: FakeInUse(why: "In use by claude")).execute([env.pathItem(p)], trigger: trigger)
            XCTAssertEqual(out.first?.reason, "In use by claude", "\(trigger)")
        }
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testProcessCheckReadsCommandLinesAndWorkingFolders() {
        func check(_ rows: [String], _ folders: [Int32: String]) -> ProcessInUseChecker {
            let runner = RecordingRunner()
            runner.fake = { _ in ShellResult(out: rows.joined(separator: "\n"), err: "", code: 0) }
            return ProcessInUseChecker(runner: runner, details: FakeDetails(folders: folders), selfPID: 10)
        }
        let own = "10 1 agent-sweeper --cli clean"
        let path = "/h/.npm/_npx/abc"
        XCTAssertNil(check([own], [10: "/"]).reason(for: [path]))
        XCTAssertEqual(check([own, "20 1 node \(path)/node_modules/.bin/server"], [10: "/"]).reason(for: [path]), "In use by node")
        XCTAssertNil(check([own, "20 1 node \(path)-2/x"], [10: "/"]).reason(for: [path]), "only a longer name")
        XCTAssertNotNil(check([own, "20 1 zsh"], [10: "/", 20: "/w/tree/src"]).reason(for: ["/w/tree"]))
        XCTAssertNil(check([own, "20 1 zsh"], [10: "/", 20: "/w/tree2"]).reason(for: ["/w/tree"]))
        XCTAssertNotNil(check([own, "20 1 zsh"], [10: "/", 20: "/W/Tree/src"]).reason(for: ["/w/tree"]), "the disk ignores case")
        XCTAssertNotNil(check([own, "20 1 node /W/Tree/x.js"], [10: "/"]).reason(for: ["/w/tree"]))
        // What we started ourselves (a scan's own git), and what that started.
        XCTAssertNil(check([own, "20 10 git -C /w/tree status", "21 20 git"], [10: "/", 20: "/w/tree", 21: "/w/tree"]).reason(for: ["/w/tree"]))
        XCTAssertNotNil(check([own, "20 10 git", "30 1 zsh"], [10: "/", 20: "/w/tree", 30: "/w/tree"]).reason(for: ["/w/tree"]))
        XCTAssertNotNil(check([own], [10: "/w/tree"]).reason(for: ["/w/tree"]), "the command itself runs in it")
        // Started by name from PATH: only the program file tells where it runs from.
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: own + "\n20 1 server --port 1", err: "", code: 0) }
        XCTAssertEqual(ProcessInUseChecker(runner: runner, details: FakeDetails(folders: [10: "/"], programs: [20: path + "/bin/server"]), selfPID: 10)
            .reason(for: [path]), "In use by server")
        // Named after the agent, not the helper that wraps it.
        let desktop = ["30 1 /Applications/Claude.app/Contents/MacOS/Claude",
                       "31 30 /Applications/Claude.app/Contents/Helpers/disclaimer --pgroup -- /h/claude-code/claude.app/Contents/MacOS/claude"]
        XCTAssertEqual(check([own] + desktop, [10: "/", 31: "/w/tree"]).reason(for: ["/w/tree"]), "In use by Claude")
        XCTAssertEqual(check([own, "40 1 -zsh", "41 40 claude", "42 41 /opt/bin/uv run server"], [10: "/", 42: "/w/tree"]).reason(for: ["/w/tree"]),
                       "In use by uv (Claude Code)")
        XCTAssertEqual(check([own, "40 1 -zsh", "41 40 claude"], [10: "/", 41: "/w/tree"]).reason(for: ["/w/tree"]), "In use by Claude Code")
        XCTAssertEqual(check([own, "40 1 login", "41 40 vim /src/claude"], [10: "/", 41: "/w/tree"]).reason(for: ["/w/tree"]), "In use by vim")
        XCTAssertEqual(check([own, "40 1 tmux new -s claude", "41 40 -zsh"], [10: "/", 41: "/w/tree"]).reason(for: ["/w/tree"]), "In use by zsh",
                       "only a word on the command line")
        XCTAssertEqual(check([own, "40 1 -zsh"], [10: "/", 40: "/w/tree"]).reason(for: ["/w/tree"]), "In use by zsh")
        // A read that does not even show ourselves is worth nothing.
        XCTAssertEqual(check([], [10: "/"]).reason(for: [path]), "Could not check what is running")
        XCTAssertEqual(check([own], [:]).reason(for: [path]), "Could not check what is running")
    }

    func testProcessCheckOnThisMac() throws {
        let dir = try env.mkdir(env.home + "/tree")
        XCTAssertNil(ProcessInUseChecker().reason(for: [dir]))
        let pid = try env.sleeper(in: dir)
        defer { kill(pid, SIGKILL) }
        XCTAssertEqual(ProcessInUseChecker().reason(for: [dir]), "In use by sleep")
    }

    func testWorktreeIsRemovedButItsBranchStays() throws {
        let git = GitFixture(env: env)
        let (repo, worktree) = try git.repoWithWorktree()
        let raw = try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: worktree))
        let runner = RecordingRunner()
        let out = executor([.worktrees], ops: SystemFileOps(), runner: runner)
            .execute([raw.cleanItem(idleDays: 0)], trigger: .cli)
        XCTAssertEqual(out.map(\.result), [.done], out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(worktree))
        XCTAssertFalse(runner.gitArgs.contains { $0.first == "branch" && $0.contains("-d") })
    }

    /// `git worktree prune` takes every missing worktree of the repo: not one the user did not see.
    func testPruneNeedsEveryMissingWorktreeInTheRun() throws {
        let git = GitFixture(env: env)
        let (repo, worktree) = try git.repoWithWorktree()
        let second = (worktree as NSString).deletingLastPathComponent + "/second"
        try git.git(repo, "worktree", "add", "-q", "-b", "second", second)
        for w in [worktree, second] { try FileManager.default.removeItem(atPath: w) }
        let items = try [worktree, second].map {
            try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: $0)).cleanItem(idleDays: 0)
        }
        XCTAssertEqual(items.map(\.action?.kind), [.gitWorktreePrune, .gitWorktreePrune])
        let one = executor([.worktrees]).execute([items[0]], trigger: .cli)
        XCTAssertEqual(one.first?.result, .skipped)
        XCTAssertEqual(one.first?.reason, "Pruning would also remove second, which is not in this run")
        XCTAssertEqual(WorktreeInspector().listWorktrees(repo: repo).count, 2)
        XCTAssertEqual(executor([.worktrees]).execute(items, trigger: .cli).map(\.result), [.done, .done])
        XCTAssertEqual(WorktreeInspector().listWorktrees(repo: repo).count, 0)
    }

    /// `git worktree list` does not show an entry with an empty `gitdir`, but prune removes it.
    func testPruneIsRefusedForAnEntryGitDoesNotList() throws {
        let git = GitFixture(env: env)
        let (repo, worktree) = try git.repoWithWorktree()
        let second = (worktree as NSString).deletingLastPathComponent + "/second"
        try git.git(repo, "worktree", "add", "-q", "--detach", second)
        try "".write(toFile: repo + "/.git/worktrees/second/gitdir", atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(atPath: worktree)
        let item = try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: worktree)).cleanItem(idleDays: 0)
        let out = executor([.worktrees]).execute([item], trigger: .cli)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(FS.exists(repo + "/.git/worktrees/second"))
    }

    func testPruneFollowsRelativeLinks() throws {
        let git = GitFixture(env: env)
        let (repo, worktree) = try git.repoWithWorktree()
        let entry = repo + "/.git/worktrees/" + (try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: repo + "/.git/worktrees").first))
        // Up to the root and down again: relative whatever the fixture's folders are.
        let up = String(repeating: "../", count: FS.resolvedOrSelf(entry).split(separator: "/").count)
        try (up + FS.resolvedOrSelf(worktree).dropFirst() + "/.git").write(toFile: entry + "/gitdir", atomically: true, encoding: .utf8)
        let listed: Set<String> = [FS.resolvedOrSelf(worktree)]
        try FileManager.default.removeItem(atPath: worktree)
        XCTAssertNil(Executor.unlistedPrune(repo: repo, listed: listed, runner: ProcessRunner()))
        XCTAssertNotNil(Executor.unlistedPrune(repo: repo, listed: [], runner: ProcessRunner()))
    }

    func testDryRunOfAPruneSaysItWouldPrune() throws {
        let (repo, worktree) = try GitFixture(env: env).repoWithWorktree()
        try FileManager.default.removeItem(atPath: worktree)
        let item = try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: worktree)).cleanItem(idleDays: 0)
        let dev = AppEnvironment(bundleID: "app.chind.AgentSweeper.dev", info: [:], environment: [:])
        let ex = Executor(policy: ExecutorPolicy(home: env.home, cliCategories: [.worktrees]), rechecker: DefaultRechecker(idleDays: 0),
                          runningApps: FakeRunningApps(), history: env.history, isRoot: { false }, environment: dev, inUse: FakeInUse())
        let out = ex.execute([item], trigger: .cli)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertTrue(FS.exists(repo + "/.git/worktrees"))
    }

    func testLastCheckCanStillRefuse() throws {
        let p = try env.mkdir(env.home + "/.npm/_cacache")
        let ops = RecordingFileOps()
        let ex = Executor(policy: ExecutorPolicy(home: env.home, cliCategories: [.caches]), rechecker: DefaultRechecker(idleDays: 0),
                          runningApps: FakeRunningApps(), history: env.history, fileOps: ops, isRoot: { false },
                          inUse: FakeInUse(), lastCheck: { _ in "Changed" })
        XCTAssertEqual(ex.execute([env.pathItem(p)], trigger: .cli).first?.reason, "Changed")
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testHistoryLinesFromTwoWritersAreAllKept() {
        let a = env.history, b = env.history
        for n in 0..<50 {
            for s in [a, b] {
                s.append(HistoryEntry(date: Date(), category: .caches, path: "/\(n)", action: .delete, bytes: 1,
                                      result: .done, reason: "r", trigger: .cli))
            }
        }
        XCTAssertEqual(env.history.load().count, 100)
        XCTAssertEqual(CleanupRun(minute: 0, date: Date(), entries: Array(env.history.load().prefix(1))).triggerLabel, "Command line")
    }
}
