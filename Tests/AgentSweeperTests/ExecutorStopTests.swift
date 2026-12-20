import XCTest

// SPEC §15.3 and §4 invariants 14–21: stopping what agents left running. Every test uses a recording
// signaler and made-up processes, except `testRealSignalStopsOnlyTheSleepThisTestStarted`, which
// signals one `sleep` the test itself started. No Docker command runs.

private let me = getuid()
private let now = Date()
private let h: TimeInterval = 3600
private let mb: Int64 = 1024 * 1024
private let repo = "/Users/me/code/demo-app"
private let secretMCP = "npx mcp-remote https://mcp.example.com/sse --header Authorization: Bearer abc123"

private func proc(_ pid: Int32, _ ppid: Int32, _ args: String, pgid: Int32? = nil, uid: UInt32 = me,
                  age: TimeInterval = 30 * h, rss: Int64 = 10 * mb, cwd: String? = nil) -> RunningProcess {
    RunningProcess(pid: pid, ppid: ppid, pgid: pgid ?? pid, uid: uid, start: now.addingTimeInterval(-age), stat: "S",
                   cpuTime: 1, rssBytes: rss, args: args, cwd: cwd)
}

/// Records signals; `running` says what `isRunning` answers after a signal.
private final class FakeSignaler: ProcessSignaling {
    var signals: [(Int32, Int32)] = []
    var groups: [(Int32, Int32)] = []
    var running = false
    var error: Int32 = 0
    /// What the last look right before the signal answers (pid reused in between: false).
    var confirmed = true
    var confirms: [(ProcessIdentity, Int32)] = []
    /// Group members left after the leader ended.
    var groupAlive = false
    func signal(_ pid: Int32, _ sig: Int32) -> Int32 { signals.append((pid, sig)); return error }
    func signalGroup(_ pgid: Int32, _ sig: Int32) -> Int32 { groups.append((pgid, sig)); return error }
    func isRunning(_ identity: ProcessIdentity) -> Bool { running }
    func confirm(_ identity: ProcessIdentity, pgid: Int32) -> Bool { confirms.append((identity, pgid)); return confirmed }
    func groupHasMembers(_ pgid: Int32) -> Bool { groupAlive }
    var touched: Bool { !signals.isEmpty || !groups.isEmpty }
}

private struct FakeProcesses: ProcessRechecking {
    var answer: (ProcessIdentity) -> ProcessRecheck
    func recheck(_ identity: ProcessIdentity) -> ProcessRecheck { answer(identity) }
}

private final class FakeDocker: DockerControlling {
    var running: Set<String>?
    var stopped: [([String], String)] = []
    init(running: Set<String>?) { self.running = running }
    func stillRunning(_ ids: [String], socket: String) -> Set<String>? { running }
    func stop(_ ids: [String], socket: String, runner: CommandRunning) -> ShellResult {
        stopped.append((ids, socket))
        return ShellResult(out: ids.joined(separator: "\n"), err: "", code: 0)
    }
}

final class ExecutorStopTests: XCTestCase {
    var env: TestEnv!

    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    // MARK: Fixture

    func rows() -> [RunningProcess] {
        [
            proc(1, 0, "/sbin/launchd", uid: 0),
            // An orphan MCP server (safe): process scope only.
            proc(2002, 1, secretMCP, rss: 30 * mb),
            // A Claude Code session in a terminal, in its own process group (review): group scope.
            proc(3000, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            proc(3001, 3000, "-zsh"),
            proc(3002, 3001, "/Users/me/.local/bin/claude", pgid: 3002, age: 26 * h, rss: 200 * mb, cwd: repo),
        ]
    }

    func snapshot(_ rows: [RunningProcess]) -> ProcessSnapshot {
        ProcessSnapshot(takenAt: now, uid: me, processes: rows)
    }

    var context: RunningContext { RunningContext(selfPID: 9999, agentFolders: ["/Users/me/code"]) }

    func scanner(_ rows: [RunningProcess]) -> RunningScanner {
        let snap = snapshot(rows)
        return RunningScanner(snapshot: { snap }, docker: nil, context: context, repoRoot: { _ in nil })
    }

    /// The scanned item of `pid` (with its stop action).
    func item(_ pid: Int32) throws -> CleanItem {
        try XCTUnwrap(scanner(rows()).scan(now: now).items.first { $0.process?.identity.pid == pid })
    }

    /// The real re-check over a snapshot of `rows` (default: unchanged since the scan).
    func rechecker(_ rows: [RunningProcess]? = nil) -> ProcessRechecking {
        SnapshotProcessRechecker(scanner: scanner(rows ?? self.rows()), ledger: { ActivityLedger() })
    }

    var production: AppEnvironment {
        AppEnvironment(bundleID: "app.chind.AgentSweeper", info: [AppEnvironment.infoKey: "production"], environment: [:],
                       realHome: env.base + "/real-home")
    }

    func executor(processes: ProcessRechecking?, signaler: ProcessSignaling, docker: DockerControlling? = nil,
                  environment: AppEnvironment? = nil, runner: CommandRunning = RecordingRunner(),
                  stopWait: TimeInterval = 0.3) -> Executor {
        Executor(policy: ExecutorPolicy(home: env.home), rechecker: PassThroughRechecker(), runningApps: FakeRunningApps(),
                 history: env.history, runner: runner, fileOps: RecordingFileOps(), isRoot: { false },
                 environment: environment ?? production, signaler: signaler, processes: processes, docker: docker,
                 stopWait: stopWait)
    }

    // MARK: What the scan offers

    func testScanOffersTheRightStop() throws {
        let mcp = try item(2002)
        XCTAssertEqual(mcp.safety, .safe)
        XCTAssertEqual(mcp.action, .processTerminate(pid: 2002, start: mcp.process!.identity.start, scope: .process))
        let session = try item(3002)
        XCTAssertEqual(session.safety, .review)
        XCTAssertEqual(session.action, .processTerminate(pid: 3002, start: session.process!.identity.start, scope: .group))
        XCTAssertTrue(session.isSelectable)
    }

    // MARK: The stop

    func testOrphanStopsOnlyTheProcess() throws {
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(), signaler: sig).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertEqual(out.first?.reason, "Stopped")
        XCTAssertEqual(sig.signals.map(\.0), [2002])
        XCTAssertEqual(sig.signals.map(\.1), [SIGTERM])
        XCTAssertTrue(sig.groups.isEmpty, "never its group")
    }

    func testSessionStopsItsOwnGroup() throws {
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(), signaler: sig).execute([try item(3002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertEqual(sig.groups.map(\.0), [3002])
        XCTAssertTrue(sig.signals.isEmpty)
    }

    /// Invariant 17: never the shell's group.
    func testGroupScopeRefusedWhenTheGroupIsTheShells() throws {
        var item = try item(3002)
        item.process?.pgid = 3001
        var changed = rows()
        changed[4].pgid = 3001   // the session now shares the shell's group
        let sig = FakeSignaler()
        let out = executor(processes: FakeProcesses { _ in
            var row = item.process!
            row.pgid = 3001
            return .current(process: changed[4], row: row, snapshot: self.snapshot(changed))
        }, signaler: sig).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, "Only a session's own process group can be stopped")
        XCTAssertFalse(sig.touched)

        // A process-scope row cannot ask for a group either.
        var mcp = try self.item(2002)
        mcp.action = .processTerminate(pid: 2002, start: mcp.process!.identity.start, scope: .group)
        let out2 = executor(processes: rechecker(), signaler: sig).execute([mcp], trigger: .manual)
        XCTAssertEqual(out2.first?.result, .skipped)
        XCTAssertFalse(sig.touched)
    }

    func testStillRunningIsReportedNotForced() throws {
        let sig = FakeSignaler()
        sig.running = true
        let out = executor(processes: rechecker(), signaler: sig, stopWait: 0.2).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .failed)
        XCTAssertEqual(out.first?.reason, "Still running")
        XCTAssertEqual(sig.signals.map(\.1), [SIGTERM], "no SIGKILL without asking")
    }

    /// The re-check takes seconds: the pid is looked at once more right before the signal.
    func testPidReusedAfterTheRecheckIsNeverSignaled() throws {
        let sig = FakeSignaler()
        sig.confirmed = false
        let out = executor(processes: rechecker(), signaler: sig).execute([try item(3002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, "Process changed since the scan")
        XCTAssertFalse(sig.touched)
        XCTAssertEqual(sig.confirms.first?.1, 3002, "checked against the group seen by the re-check")
    }

    /// A stopped process (state T) only gets SIGTERM once continued.
    func testStoppedProcessIsContinuedAfterSIGTERM() throws {
        let mcp = try item(2002)
        var p = rows()[1]
        p.stat = "T"
        let sig = FakeSignaler()
        let out = executor(processes: FakeProcesses { _ in .current(process: p, row: mcp.process!, snapshot: self.snapshot(self.rows())) },
                           signaler: sig).execute([mcp], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertEqual(sig.signals.map(\.0), [2002, 2002])
        XCTAssertEqual(sig.signals.map(\.1), [SIGTERM, SIGCONT])

        let running = FakeSignaler()
        _ = executor(processes: rechecker(), signaler: running).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(running.signals.map(\.1), [SIGTERM], "a running process gets SIGTERM only")
    }

    /// A group stop is done only when every member has ended, not just the leader.
    func testGroupStopWaitsForEveryMember() throws {
        let sig = FakeSignaler()
        sig.groupAlive = true
        let out = executor(processes: rechecker(), signaler: sig, stopWait: 0.2).execute([try item(3002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .failed)
        XCTAssertEqual(out.first?.reason, "Still running")
    }

    /// Invariant 16: the same kind of reason as when it was listed.
    func testReasonKindChangedIsRefused() throws {
        let mcp = try item(2002)
        var row = mcp.process!
        XCTAssertNotEqual(row.reason.kind, RunningReason.followsSession.kind)
        row.reason = .followsSession
        let sig = FakeSignaler()
        let out = executor(processes: FakeProcesses { _ in .current(process: self.rows()[1], row: row, snapshot: self.snapshot(self.rows())) },
                           signaler: sig).execute([mcp], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertFalse(sig.touched)
        XCTAssertEqual(RunningReason.noProgress(duration: 1).kind, RunningReason.noProgress(duration: 99).kind)
        XCTAssertEqual(RunningReason.sessionEnded.kind, "sessionEnded")
    }

    func testForceStopSendsSIGKILL() throws {
        var mcp = try item(2002)
        mcp.action = .processKill(pid: 2002, start: mcp.process!.identity.start, scope: .process)
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(), signaler: sig).execute([mcp], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done)
        XCTAssertEqual(sig.signals.map(\.1), [SIGKILL])
    }

    func testAProcessThatAlreadyEndedIsSkipped() throws {
        let sig = FakeSignaler()
        sig.error = ESRCH
        let out = executor(processes: rechecker(), signaler: sig).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, "No longer running")
    }

    // MARK: Invariant 14: identity re-check

    func testChangedCommandLineIsSkipped() throws {
        var changed = rows()
        changed[1].args = "npx mcp-remote https://other.example.com/sse"
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(changed), signaler: sig).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, "Process changed since the scan")
        XCTAssertFalse(sig.touched)
    }

    func testReusedPidIsSkipped() throws {
        var changed = rows()
        changed[1].start = now.addingTimeInterval(-60)   // same pid, another process
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(changed), signaler: sig).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, "No longer running")
        XCTAssertFalse(sig.touched)
    }

    func testGoneProcessIsSkipped() throws {
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(rows().filter { $0.pid != 2002 }), signaler: sig)
            .execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.reason, "No longer running")
        XCTAssertFalse(sig.touched)
    }

    func testNoRecheckMeansNoStop() throws {
        let sig = FakeSignaler()
        let out = executor(processes: nil, signaler: sig).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertFalse(sig.touched)
    }

    // MARK: Invariant 15: whose processes

    func testOtherUsersProcessIsRefused() throws {
        let item = try item(2002)
        let sig = FakeSignaler()
        let out = executor(processes: FakeProcesses { _ in
            var p = self.rows()[1]
            p.uid = 0
            return .current(process: p, row: item.process, snapshot: self.snapshot(self.rows()))
        }, signaler: sig).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, "Not one of your processes")
        XCTAssertFalse(sig.touched)
    }

    func testLaunchdAndItselfAreRefused() throws {
        for pid in [Int32(1), getpid()] {
            var item = try self.item(2002)
            item.process?.identity.pid = pid
            item.id = "process:" + item.process!.id
            item.action = .processTerminate(pid: pid, start: item.process!.identity.start, scope: .process)
            let sig = FakeSignaler()
            let out = executor(processes: rechecker(), signaler: sig).execute([item], trigger: .manual)
            XCTAssertEqual(out.first?.result, .skipped, "\(pid)")
            XCTAssertFalse(sig.touched, "\(pid)")
        }
    }

    func testShellsAndAgentAppsAreRefused() throws {
        for args in ["-zsh", "/bin/bash", "/Applications/Claude.app/Contents/MacOS/Claude"] {
            var row = try self.item(2002).process!
            row.command = SecretMasker.mask(args)
            var item = try self.item(2002)
            item.process = row
            var p = rows()[1]
            p.args = args
            let sig = FakeSignaler()
            let out = executor(processes: FakeProcesses { _ in .current(process: p, row: row, snapshot: self.snapshot(self.rows())) },
                               signaler: sig).execute([item], trigger: .manual)
            XCTAssertEqual(out.first?.result, .skipped, args)
            XCTAssertFalse(sig.touched, args)
        }
    }

    // MARK: Invariant 16: still listed, still offering a stop

    func testNoLongerListedIsSkipped() throws {
        let item = try item(2002)
        let sig = FakeSignaler()
        let out = executor(processes: FakeProcesses { _ in
            .current(process: self.rows()[1], row: nil, snapshot: self.snapshot(self.rows()))
        }, signaler: sig).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.reason, "Process changed since the scan")
        XCTAssertFalse(sig.touched)
    }

    func testRowThatNoLongerOffersAStopIsSkipped() throws {
        let item = try item(2002)
        var row = item.process!
        row.safety = .keep
        let sig = FakeSignaler()
        let out = executor(processes: FakeProcesses { _ in
            .current(process: self.rows()[1], row: row, snapshot: self.snapshot(self.rows()))
        }, signaler: sig).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(out.first?.reason.hasPrefix("Process changed since the scan") ?? false)
        XCTAssertFalse(sig.touched)
    }

    func testKeptAndHeldRowsAreRefused() throws {
        var kept = try item(2002)
        kept.safety = .keep
        var held = try item(3002)
        held.process?.canStop = false
        held.process?.hint = "Quit and reopen Claude to end its sessions"
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(), signaler: sig).execute([kept, held], trigger: .manual)
        XCTAssertEqual(out.map(\.result), [.skipped, .skipped])
        XCTAssertEqual(out[1].reason, "Quit and reopen Claude to end its sessions")
        XCTAssertFalse(sig.touched)
    }

    // MARK: Invariant 18: never automatic

    func testAutoIsAlwaysRefused() throws {
        let sig = FakeSignaler()
        let docker = FakeDocker(running: [])
        let ex = executor(processes: rechecker(), signaler: sig, docker: docker)
        let out = ex.execute([try item(2002), try item(3002), dockerItem()], trigger: .auto)
        XCTAssertEqual(out.map(\.result), [.skipped, .skipped, .skipped])
        XCTAssertFalse(sig.touched)
        XCTAssertTrue(docker.stopped.isEmpty)
        XCTAssertNotNil(AutoCleanSelector.refusal(try item(2002), categories: Set(Category.allCases)))
    }

    // MARK: Invariant 19: no signal commands

    func testShellRefusesSignalCommands() {
        // Pure check first; then the runner itself, with arguments that would be harmless anyway.
        for exe in ["/bin/kill", "/usr/bin/pkill", "/usr/bin/killall", "kill"] {
            XCTAssertNotNil(Shell.forbiddenSignalCommandReason(exe), exe)
        }
        XCTAssertNil(Shell.forbiddenSignalCommandReason("/usr/bin/git"))
        // Any case, and never through a launcher or a shell.
        XCTAssertNotNil(Shell.forbiddenSignalCommandReason("/bin/KILL"))
        XCTAssertNotNil(Shell.forbiddenSignalCommandReason("/usr/bin/env", ["kill", "-9", "123"]))
        XCTAssertNotNil(Shell.forbiddenSignalCommandReason("/bin/sh", ["-c", "kill -9 -1"]))
        XCTAssertNotNil(Shell.forbiddenSignalCommandReason("/bin/zsh", ["-c", "true;/usr/bin/pkill -f x"]))
        XCTAssertNil(Shell.forbiddenSignalCommandReason("/usr/bin/env", ["git", "status"]))
        XCTAssertNil(Shell.forbiddenSignalCommandReason("/usr/bin/git", ["log", "--grep", "kill"]), "only launchers are read")
        let pattern = "agent-sweeper-no-such-process-" + UUID().uuidString
        for (exe, args) in [("/bin/kill", ["-0", "999999"]), ("/usr/bin/pkill", ["-0", "-f", pattern]),
                            ("/usr/bin/killall", ["-0", pattern])] {
            let r = ProcessRunner().run(exe, args, environment: [:])
            XCTAssertEqual(r.code, Shell.refusedCode, exe)
        }
    }

    // MARK: Invariant 20: history

    /// Memory is not disk: a stopped process never adds to what a clean or a history run freed.
    func testStoppedProcessIsNeverCountedAsFreedDisk() throws {
        let mcp = try item(2002)
        var cache = mcp
        cache.category = .caches
        let outcomes = [ExecutionOutcome(item: mcp, result: .done, reason: "Stopped", dryRun: false),
                        ExecutionOutcome(item: cache, result: .done, reason: "", dryRun: false)]
        XCTAssertEqual(CleanReport(outcomes: outcomes).bytes, cache.bytes)
        XCTAssertEqual(CleanReport(outcomes: outcomes).done, 2)
        let entries = [
            HistoryEntry(date: now, category: .processes, path: "pid 2002 · npx", action: .processTerminate, bytes: 30 * mb,
                         result: .done, reason: "", trigger: .manual),
            HistoryEntry(date: now, category: .caches, path: "/c", action: .delete, bytes: 5 * mb,
                         result: .done, reason: "", trigger: .manual),
        ]
        let run = CleanupRun(minute: 0, date: now, entries: entries)
        XCTAssertEqual(run.bytes, 5 * mb)
        XCTAssertEqual(run.doneCount, 2)
    }

    func testHistoryHasPidMaskedCommandAndRSS() throws {
        let sig = FakeSignaler()
        _ = executor(processes: rechecker(), signaler: sig).execute([try item(2002)], trigger: .manual)
        let line = try XCTUnwrap(env.history.load().last)
        XCTAssertEqual(line.category, .processes)
        XCTAssertEqual(line.action, .processTerminate)
        XCTAssertTrue(line.path.hasPrefix("pid 2002 · "), line.path)
        XCTAssertFalse(line.path.contains("abc123"), "the command is masked")
        XCTAssertEqual(line.bytes, 30 * mb)
        XCTAssertEqual(line.result, .done)
        XCTAssertEqual(ShareSummary.lifetime([line]).bytes, 0, "never counted as disk space")
    }

    // MARK: Invariant 21: dev build

    func testDevBuildOnlyRecords() throws {
        let dev = AppEnvironment(bundleID: "app.chind.AgentSweeper.dev", info: [AppEnvironment.infoKey: "dev"],
                                 environment: [:], realHome: env.base + "/real-home")
        XCTAssertTrue(dev.actionGate.isDryRun)
        let sig = FakeSignaler()
        let out = executor(processes: rechecker(), signaler: sig, environment: dev).execute([try item(2002)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done)
        XCTAssertTrue(out.first?.dryRun ?? false)
        XCTAssertFalse(sig.touched, "the dry run replaces the signaler")
    }

    func testDevBuildWithRealActionsRefuses() throws {
        try FileManager.default.createDirectory(atPath: env.base + "/real-home", withIntermediateDirectories: true)
        let dev = AppEnvironment(bundleID: "app.chind.AgentSweeper.dev", info: [AppEnvironment.infoKey: "dev"],
                                 environment: [AppEnvironment.allowRealActionsKey: "1", AppEnvironment.homeKey: env.home],
                                 realHome: env.base + "/real-home")
        XCTAssertTrue(dev.actionGate.isConfined)
        let sig = FakeSignaler()
        let docker = FakeDocker(running: [Self.idA])
        let out = executor(processes: rechecker(), signaler: sig, docker: docker, environment: dev)
            .execute([try item(2002), dockerItem()], trigger: .manual)
        XCTAssertEqual(out.map(\.result), [.skipped, .skipped])
        XCTAssertEqual(out.first?.reason, "The dev build never stops processes")
        XCTAssertFalse(sig.touched)
        XCTAssertTrue(docker.stopped.isEmpty)
    }

    // MARK: Docker

    static let idA = String(repeating: "a", count: 64)
    static let idB = String(repeating: "b", count: 64)
    static let socket = "/Users/me/.docker/run/docker.sock"

    func dockerItem() -> CleanItem {
        let started = now.addingTimeInterval(-2 * h)
        let containers = [Self.idA, Self.idB].enumerated().map { i, id in
            DockerContainer(id: id, name: "demo-\(i)", image: "postgres:16", running: true, startedAt: started,
                            labels: ["com.docker.compose.project": "demo"])
        }
        let stack = DockerStack(project: .compose("demo"), containers: containers, workingDir: repo, repoPath: repo,
                                startedAt: started, safety: .review, reason: .running(since: started, tiedTo: "demo-app", now: now),
                                socket: Self.socket)
        return RunningScanner.item(stack)
    }

    func testDockerStopsOnlyListedContainersStillRunning() {
        let docker = FakeDocker(running: [Self.idB])
        let item = dockerItem()
        XCTAssertEqual(item.action, .dockerStop(ids: [Self.idA, Self.idB], socket: Self.socket))
        let out = executor(processes: nil, signaler: FakeSignaler(), docker: docker).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done)
        XCTAssertEqual(out.first?.reason, "Stopped 1 container")
        XCTAssertEqual(docker.stopped.map(\.0), [[Self.idB]])
        XCTAssertEqual(docker.stopped.map(\.1), [Self.socket], "the socket that listed it")
    }

    func testDockerRecheckFailures() {
        for (running, reason) in [(nil, "Docker did not answer"), (Set<String>(), "Already stopped")] as [(Set<String>?, String)] {
            let docker = FakeDocker(running: running)
            let out = executor(processes: nil, signaler: FakeSignaler(), docker: docker).execute([dockerItem()], trigger: .manual)
            XCTAssertEqual(out.first?.result, .skipped)
            XCTAssertEqual(out.first?.reason, reason)
            XCTAssertTrue(docker.stopped.isEmpty)
        }
        // Other containers, or another socket, than the ones listed.
        var other = dockerItem()
        other.action = .dockerStop(ids: [Self.idA], socket: Self.socket)
        var elsewhere = dockerItem()
        elsewhere.action = .dockerStop(ids: [Self.idA, Self.idB], socket: "/var/run/docker.sock")
        let docker = FakeDocker(running: [Self.idA, Self.idB])
        let out = executor(processes: nil, signaler: FakeSignaler(), docker: docker).execute([other, elsewhere], trigger: .manual)
        XCTAssertEqual(out.map(\.reason), ["Invalid Docker stack", "Invalid Docker stack"])
        XCTAssertTrue(docker.stopped.isEmpty)
    }

    func testDockerStopIsAnAllowedShellCommandWithIDsOnly() {
        XCTAssertNil(Shell.forbiddenDockerReason(["stop", Self.idA]))
        XCTAssertNotNil(Shell.forbiddenDockerReason(["stop", "-t", "0", Self.idA]))
        XCTAssertNotNil(Shell.forbiddenDockerReason(["stop", "demo-db"]))
    }

    // MARK: One real signal

    /// The only test that sends a real signal: SIGTERM to a `sleep` this test started, through the
    /// Executor's whole path with the system signaler.
    func testRealSignalStopsOnlyTheSleepThisTestStarted() throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate() } }
        let pid = sleeper.processIdentifier
        let start = try XCTUnwrap(DarwinProcessDetails().startTime(pid))
        // Its real group: Foundation starts a child in a group of its own, and the last look before
        // the signal checks the group too.
        let pgid = getpgid(pid)
        XCTAssertGreaterThan(pgid, 1)
        let p = RunningProcess(pid: pid, ppid: getpid(), pgid: pgid, uid: me, start: start, stat: "S", cpuTime: 0,
                               rssBytes: mb, args: "/bin/sleep 60", cwd: nil)
        let row = RunningItem(id: RunningItem.id(p.identity), group: .task, safety: .review, reason: .noProgress(duration: h),
                              identity: p.identity, pgid: p.pgid, title: "sleep", command: "/bin/sleep 60", cwd: nil, ports: [],
                              rssBytes: mb, cpuTime: 0, processCount: 1, agent: "Claude Code", heldBy: nil, sessionID: nil,
                              groupKey: nil, copies: 1, canStop: true, hint: nil)
        let item = RunningScanner.item(row, repoRoot: { _ in nil })
        XCTAssertEqual(item.action, .processTerminate(pid: pid, start: start, scope: .process))
        let snap = ProcessSnapshot(takenAt: Date(), uid: me, processes: [p])
        let out = executor(processes: FakeProcesses { _ in .current(process: p, row: row, snapshot: snap) },
                           signaler: SystemSignaler(), stopWait: 5).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        sleeper.waitUntilExit()
        XCTAssertEqual(sleeper.terminationReason, .uncaughtSignal)
        XCTAssertEqual(sleeper.terminationStatus, SIGTERM)
        XCTAssertFalse(SystemSignaler().isRunning(p.identity))
    }
}
