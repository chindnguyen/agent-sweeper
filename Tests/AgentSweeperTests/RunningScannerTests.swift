import XCTest

// SPEC §15: running processes as `.processes` items, `--scan-json --categories processes`, and the
// category staying out of everything that cleans disks (settings, onboarding, automatic cleaning).
// Made-up processes only; nothing here reads the machine or signals a process.

private let uid: UInt32 = 501
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let h: TimeInterval = 3600
private let mb: Int64 = 1024 * 1024
private let repo = "/Users/me/code/demo-app"

private func proc(_ pid: Int32, _ ppid: Int32, _ args: String, age: TimeInterval = 30 * h, cpu: TimeInterval = 1,
                  rss: Int64 = 10 * mb, cwd: String? = nil, uid procUID: UInt32 = uid) -> RunningProcess {
    RunningProcess(pid: pid, ppid: ppid, pgid: pid, uid: procUID, start: now.addingTimeInterval(-age), stat: "S",
                   cpuTime: cpu, rssBytes: rss, args: args, cwd: cwd)
}

final class RunningScannerTests: XCTestCase {
    let gone = repo + "/.claude/worktrees/old-branch"

    func snapshot() -> ProcessSnapshot {
        let rows = [
            proc(1, 0, "/sbin/launchd", uid: 0),
            // An orphan MCP server whose command line holds a secret.
            proc(2002, 1, "npx mcp-remote https://mcp.example.com/sse --header Authorization: Bearer abc123"),
            // A Claude Code session in a terminal.
            proc(3000, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            proc(3001, 3000, "-zsh"),
            proc(3002, 3001, "/Users/me/.local/bin/claude", age: 26 * h, rss: 200 * mb, cwd: repo),
            // An orphan dev server in a removed worktree.
            proc(4000, 1, "node server.js", age: 40 * h, cwd: gone),
            proc(5100, 1, "/Applications/Safari.app/Contents/MacOS/Safari"),
        ]
        return ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: [4000: [3000]],
                               sleepAssertions: [])
    }

    var context: RunningContext {
        let gone = self.gone
        return RunningContext(selfPID: 9999, agentFolders: ["/Users/me/code"], folderExists: { $0 != gone })
    }

    func stack() -> DockerStack {
        let started = now.addingTimeInterval(-2 * h)
        let c = DockerContainer(id: String(repeating: "a", count: 64), name: "demo-db-1", image: "postgres:16",
                                running: true, startedAt: started, labels: ["com.docker.compose.project": "demo"])
        return DockerStack(project: .compose("demo"), containers: [c], workingDir: repo, repoPath: repo, startedAt: started,
                           safety: .review, reason: .running(since: started, tiedTo: "demo-app", now: now),
                           socket: "/Users/me/.docker/run/docker.sock")
    }

    func scanner(docker: DockerState?) -> RunningScanner {
        let snap = snapshot()
        return RunningScanner(snapshot: { snap }, docker: docker.map { state in { state } },
                              context: context, repoRoot: { $0.hasPrefix(repo) ? repo : nil })
    }

    // MARK: Items

    func testEveryClassifiedRowBecomesAProcessesItem() throws {
        let rows = RunningClassifier.classify(snapshot(), ledger: ActivityLedger().recording(snapshot()), context: context, now: now)
        XCTAssertFalse(rows.isEmpty, "the fixture lists something")
        let r = scanner(docker: nil).scan(now: now)
        XCTAssertEqual(r.items.count, rows.count)
        XCTAssertNil(r.problem)
        XCTAssertNil(r.docker, "Docker not read")
        for (item, row) in zip(r.items, rows) {
            XCTAssertEqual(item.category, .processes)
            XCTAssertEqual(item.id, "process:" + row.id)
            XCTAssertEqual(item.process, row)
            XCTAssertEqual(item.safety, row.safety)
            XCTAssertEqual(item.reason, row.reason.text)
            XCTAssertEqual(item.bytes, row.group == .sleepBlocker ? nil : row.rssBytes, "RSS stands in for the size")
            if row.canStop && row.group != .sleepBlocker {
                let scope: ProcessScope = row.groupScope ? .group : .process
                XCTAssertEqual(item.action, .processTerminate(pid: row.identity.pid, start: row.identity.start, scope: scope))
                XCTAssertEqual(item.isSelectable, row.safety.isSelectable)
            } else {
                XCTAssertNil(item.action, "no stop offered")
                XCTAssertFalse(item.isSelectable)
            }
        }
        let session = try XCTUnwrap(r.items.first { $0.process?.identity.pid == 3002 })
        XCTAssertEqual(session.repoPath, repo)
        XCTAssertEqual(session.path, repo)
        XCTAssertNil(r.items.first { $0.process?.identity.pid == 5100 }, "not from agents: not listed")
    }

    func testTheSnapshotIsRecordedInTheReturnedLedger() {
        let r = scanner(docker: nil).scan(now: now)
        XCTAssertNotNil(r.ledger.entry(ProcessIdentity(pid: 3002, start: now.addingTimeInterval(-26 * h))))
    }

    func testCommandsAreMaskedInItemsAndJSON() throws {
        let r = scanner(docker: nil).scan(now: now)
        let mcp = try XCTUnwrap(r.items.first { $0.process?.identity.pid == 2002 })
        XCTAssertEqual(mcp.safety, .safe)
        XCTAssertFalse(try XCTUnwrap(mcp.process).command.contains("abc123"))
        let data = try JSONEncoder().encode(r.items.map(ScanJSON.item))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("abc123"), "no secret in the output")
    }

    func testDockerStacksAndDockerState() throws {
        let running = scanner(docker: .running([stack()])).scan(now: now)
        let item = try XCTUnwrap(running.items.first { $0.docker != nil })
        XCTAssertEqual(item.id, "docker:compose:demo")
        XCTAssertEqual(item.category, .processes)
        XCTAssertEqual(item.title, "demo")
        XCTAssertEqual(item.repoPath, repo)
        XCTAssertEqual(item.safety, .review)
        XCTAssertEqual(item.action, .dockerStop(ids: [String(repeating: "a", count: 64)], socket: "/Users/me/.docker/run/docker.sock"))
        let info = try XCTUnwrap(item.docker)
        XCTAssertEqual(info.kind, .compose)
        XCTAssertEqual(info.containerIDs, [String(repeating: "a", count: 64)])
        XCTAssertEqual(info.containerNames, ["demo-db-1"])
        XCTAssertEqual(info.socket, "/Users/me/.docker/run/docker.sock")
        XCTAssertNil(running.problem)

        let quiet = scanner(docker: .notRunning).scan(now: now)
        XCTAssertNil(quiet.problem, "Docker not running is good news, not a problem")
        XCTAssertFalse(quiet.items.contains { $0.docker != nil })

        let silent = scanner(docker: .noAnswer).scan(now: now)
        XCTAssertEqual(silent.problem, "Docker did not answer")
        XCTAssertEqual(silent.docker, .noAnswer)
    }

    // MARK: --scan-json

    func testScanJSONNamesProcessesOnlyWhenAsked() {
        XCTAssertFalse(ScanJSON.parse([]).categories.contains(.processes))
        let o = ScanJSON.parse(["--scan-json", "--categories", "caches,processes", "--no-docker"])
        XCTAssertEqual(o.categories, [.caches, .processes])
        XCTAssertFalse(o.docker)
        XCTAssertTrue(ScanJSON.parse(["--categories", "processes"]).docker)
        XCTAssertTrue(ScanEngine(categories: [.processes]).scanners.isEmpty, "the disk scan never reads processes")
    }

    func testScanJSONMergesProcesses() throws {
        let ctx = ScanContext(home: "/Users/me", projectFolders: [], runner: RecordingRunner(), runningApps: FakeRunningApps(),
                              repoIndex: RepoIndex(repos: []))
        let base = ScanJSON.output([], ctx, foldersSource: "test", suggestions: nil)
        XCTAssertNil(base.summary["processes"], "no line unless processes were read")
        XCTAssertNil(base.problems)

        let r = scanner(docker: .noAnswer).scan(now: now)
        let out = ScanJSON.merge(base, running: r)
        XCTAssertEqual(out.items.count, r.items.count)
        XCTAssertEqual(out.summary["processes"]?.count, r.items.count)
        XCTAssertEqual(out.summary["processes"]?.safe, r.items.filter { $0.safety == .safe }.count)
        XCTAssertEqual(out.problems?["processes"], "Docker did not answer")
        let row = try XCTUnwrap(out.items.first { $0.process?.pid == 3002 })
        XCTAssertEqual(row.process?.group, .session)
        XCTAssertEqual(row.action, .processTerminate)

        // A row inside a listed session is already part of the session's memory: counted once.
        var nested = r
        let session = try XCTUnwrap(nested.items.first { $0.process?.group == .session }?.process)
        let mcp = try XCTUnwrap(nested.items.firstIndex { $0.process?.identity.pid == 2002 })
        nested.items[mcp].process?.sessionID = session.id
        let all = r.items.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        XCTAssertEqual(ScanJSON.merge(base, running: r).summary["processes"]?.bytes, all)
        XCTAssertEqual(ScanJSON.merge(base, running: nested).summary["processes"]?.bytes,
                       all - (nested.items[mcp].bytes ?? 0))
        XCTAssertEqual(ScanJSON.merge(base, running: nested).summary["processes"]?.count, r.items.count)

        let off = ScanJSON.merge(base, running: nil)
        XCTAssertTrue(off.items.isEmpty)
        XCTAssertEqual(off.problems?["processes"], "Not read: processes.enabled is off")
    }

    func testRunningOptionsAreClampedAndReadOnly() throws {
        let suite = "AgentSweeperTests.running." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        var o = ScanJSON.runningOptions(d, domain: suite)
        XCTAssertTrue(o.enabled)
        XCTAssertEqual(o.settings, RunningSettings())
        // Registered defaults are visible from every suite: check what was stored.
        XCTAssertNil(d.persistentDomain(forName: suite)?[SettingsKey.processesEnabled], "reading never writes")
        d.set(false, forKey: SettingsKey.processesEnabled)
        d.set(500, forKey: SettingsKey.processesIdleHours)
        d.set(1, forKey: SettingsKey.processesStuckMinutes)
        o = ScanJSON.runningOptions(d, domain: suite)
        XCTAssertFalse(o.enabled)
        XCTAssertEqual(o.settings.idleHours, 72)
        XCTAssertEqual(o.settings.stuckMinutes, 5)
    }

    // MARK: Never a disk category

    func testProcessesStayOutOfDiskSettingsAndAutomaticCleaning() throws {
        XCTAssertFalse(Category.agentCategories.contains(.processes))
        XCTAssertFalse(Category.fileCategories.contains(.processes))
        XCTAssertFalse(Category.diskCategories.contains(.processes))
        XCTAssertTrue(AppSettings.neverAutoClean.contains(.processes))
        XCTAssertFalse(CategoryCopy.settingsOrder.contains(.processes))

        let suite = "AgentSweeperTests.running.settings." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: d)
        s.enabledCategories = Set(Category.allCases)
        XCTAssertFalse(s.enabledCategories.contains(.processes), "processes have their own switch")
        d.set(Category.allCases.map(\.rawValue), forKey: SettingsKey.enabledCategories)
        XCTAssertFalse(s.enabledCategories.contains(.processes), "a stored value cannot turn it on either")
        s.autoCleanCategories = Set(Category.allCases)
        XCTAssertFalse(s.autoCleanCategories.contains(.processes))
        XCTAssertFalse(s.effectiveAutoCleanCategories.contains(.processes))
        XCTAssertFalse(AutoCleanConfig(enabled: true, categories: Set(Category.allCases)).categories.contains(.processes))
    }

    func testAutomaticCleaningRefusesAProcessItem() throws {
        var item = try XCTUnwrap(scanner(docker: nil).scan(now: now).items.first { $0.safety == .safe })
        XCTAssertNotNil(AutoCleanSelector.refusal(item, categories: Set(Category.allCases)), "a stop is never automatic")
        // Even with a delete action, the category is never cleaned automatically.
        item.action = .delete(["/nonexistent"])
        XCTAssertNotNil(AutoCleanSelector.refusal(item, categories: Set(Category.allCases)))
        XCTAssertTrue(AutoCleanSelector.select([item], categories: Set(Category.allCases)).isEmpty)
    }

}
