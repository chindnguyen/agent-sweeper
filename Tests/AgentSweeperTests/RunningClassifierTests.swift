import XCTest

// SPEC §15.2: classification of what agents leave running. The fixture is made up: the shape of the
// "typical picture" of §15 (a dozen sessions from an agent app, one MCP server copied per session,
// orphans, dev servers, sleep blockers) with invented names, paths and ports.

private let uid: UInt32 = 501
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let h: TimeInterval = 3600
private let mb: Int64 = 1024 * 1024

private func proc(_ pid: Int32, _ ppid: Int32, _ args: String, age: TimeInterval = 30 * h, cpu: TimeInterval = 1,
                  rss: Int64 = 10 * mb, cwd: String? = nil, stat: String = "S", uid procUID: UInt32 = uid,
                  tty: String? = nil, pgid: Int32? = nil) -> RunningProcess {
    RunningProcess(pid: pid, ppid: ppid, pgid: pgid ?? pid, uid: procUID, start: now.addingTimeInterval(-age), stat: stat,
                   cpuTime: cpu, rssBytes: rss, args: args, cwd: cwd, tty: tty)
}

/// Transcript activity by process start time (one transcript per session).
private struct FakeTranscripts: TranscriptActivityReading {
    var byStart: [Date: Date]
    func match(cwd: String, processStart: Date) -> TranscriptMatch? {
        byStart[processStart].map { TranscriptMatch(path: "/t/\(processStart.timeIntervalSince1970).jsonl", modified: $0, delta: 10) }
    }
}

/// Transcript files of one folder: the closest created after the start, like the real matcher.
private struct FakeTranscriptFiles: TranscriptActivityReading {
    var files: [(path: String, created: Date, modified: Date)]
    func match(cwd: String, processStart: Date) -> TranscriptMatch? {
        files.map { TranscriptMatch(path: $0.path, modified: $0.modified, delta: $0.created.timeIntervalSince(processStart)) }
            .filter { $0.delta >= -5 && $0.delta <= 300 }
            .min { abs($0.delta) < abs($1.delta) }
    }
}

final class RunningClassifierTests: XCTestCase {
    let repo = "/Users/me/code/demo-app"
    let claudeCLI = "/Users/me/Library/Application Support/Claude/claude-code/2.0.0/claude --output-format stream-json"

    // MARK: Fixture

    /// Every process of the fixture. `cpuAt` gives CPU time at an earlier moment (default: unchanged).
    func processes() -> [RunningProcess] {
        var p: [RunningProcess] = [
            proc(1, 0, "/sbin/launchd", uid: 0),
            proc(500, 1, "/Applications/Claude.app/Contents/MacOS/Claude", rss: 400 * mb),
            proc(501, 500, "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper --type=renderer"),
            // Two copies of one server held by the app itself.
            proc(600, 500, "uvx sample-mcp-server --stdio", rss: 30 * mb),
            proc(601, 500, "uvx sample-mcp-server --stdio", rss: 30 * mb),
        ]
        // Twelve sessions started by the app, each with one copy of the same MCP server.
        for i in 0..<12 {
            let age: TimeInterval = i < 10 ? 20 * h + Double(i) * 60 : (i == 10 ? 0.5 * h : 3 * h)
            p.append(proc(1000 + Int32(i), 500, "/Applications/Claude.app/Contents/Helpers/disclaimer -- " + claudeCLI, age: age))
            p.append(proc(1100 + Int32(i), 1000 + Int32(i), claudeCLI, age: age, rss: 300 * mb, cwd: repo))
            p.append(proc(1200 + Int32(i), 1100 + Int32(i), "node /Users/me/.npm/_npx/0a1b/node_modules/.bin/example-mcp",
                          age: age, rss: 25 * mb))
        }
        p += [
            // Orphan MCP servers: their session is gone.
            proc(2000, 1, "npx -y @modelcontextprotocol/server-demo@1.2.0", rss: 20 * mb),
            proc(2001, 2000, "node /Users/me/.npm/_npx/9f/node_modules/@modelcontextprotocol/server-demo/dist/index.js", rss: 40 * mb),
            proc(2002, 1, "npx mcp-remote https://mcp.example.com/sse --header Authorization: Bearer abc123"),
            // A session in a terminal.
            proc(3000, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            proc(3001, 3000, "-zsh"),
            proc(3002, 3001, "/Users/me/.local/bin/claude", age: 26 * h, rss: 200 * mb, cwd: repo),
            proc(3003, 3002, "/bin/zsh -c less README.md"),
            proc(3004, 3003, "less README.md", cwd: repo),
            proc(3005, 3002, "/bin/zsh -c node build.js"),
            proc(3006, 3005, "node build.js", cpu: 50),
            proc(3008, 3002, "/bin/zsh -c node spin.js"),
            proc(3007, 3008, "node spin.js", cpu: 100 + 2400 * 0.95),
            proc(3009, 3002, "npm run dev"),
            proc(3010, 3009, "node /Users/me/code/demo-app/node_modules/.bin/vite", age: 21 * h, cwd: repo),
            proc(3011, 3002, "sleep 5", age: 60),
            proc(3013, 3002, "/bin/zsh -c tail -f log.txt"),
            proc(3012, 3013, "tail -f log.txt"),
            // Orphan dev servers.
            proc(4000, 1, "node server.js", age: 40 * h, cwd: repo + "/.claude/worktrees/old-branch"),
            proc(4001, 1, "python3 -m http.server 8080", age: 21 * h, cwd: repo),
            proc(4002, 1, "node other.js", cwd: "/Users/me/elsewhere"),
            proc(4003, 1, "node preview.js", age: 2 * h, cwd: "/private/tmp/claude-ab12"),
            // Not from agents.
            proc(5100, 1, "/Applications/Safari.app/Contents/MacOS/Safari"),
            proc(5101, 3001, "node /Users/me/tools/thing.js"),
            proc(5200, 1, "node /Users/me/tools/fake-mcp-server.js"),   // Agent Sweeper itself in this fixture
            proc(6000, 1, "/usr/local/bin/mcp-proxy-daemon", uid: 0),
            // A booted simulator and an app in it.
            proc(7000, 1, "launchd_sim /Users/me/Library/Developer/CoreSimulator/Devices/5B0F2A11-1111-4222-8333-944455556666/data/var/run/launchd_bootstrap.plist"),
            proc(7001, 7000, "/Users/me/Library/Developer/CoreSimulator/Devices/5B0F2A11-1111-4222-8333-944455556666/data/Containers/Bundle/Application/A1/DemoApp.app/DemoApp"),
        ]
        return p
    }

    let ports: [Int32: [Int]] = [3010: [5173], 4000: [3000], 4001: [8080], 4002: [9000], 4003: [4173], 5101: [7000]]

    let assertions = [
        SleepAssertion(pid: 500, processName: "Claude", type: "PreventUserIdleSystemSleep", name: "Electron", age: 22 * h, createdFor: nil),
        SleepAssertion(pid: 500, processName: "Claude", type: "PreventUserIdleDisplaySleep", name: "Electron", age: 22 * h, createdFor: nil),
        SleepAssertion(pid: 90, processName: "coreaudiod", type: "PreventUserIdleSleep", name: "audio", age: 2 * h, createdFor: 7001),
        SleepAssertion(pid: 5100, processName: "Safari", type: "PreventUserIdleSystemSleep", name: "video", age: h, createdFor: nil),
    ]

    /// The processes alive at `at`, with CPU time as it was then (only the spinning task moved).
    func snapshot(at offset: TimeInterval) -> ProcessSnapshot {
        let t = now.addingTimeInterval(offset)
        let rows: [RunningProcess] = processes().filter { $0.start <= t }.map { p in
            var p = p
            if p.pid == 3007 { p.cpuTime = 100 + (2400 + offset) * 0.95 }
            return p
        }
        return ProcessSnapshot(takenAt: t, uid: uid, processes: rows, listeningPorts: ports, sleepAssertions: assertions)
    }

    func classify(settings: RunningSettings = RunningSettings()) -> [RunningItem] {
        var ledger = ActivityLedger()
        let offsets: [TimeInterval] = [-2400, -900, 0]
        for offset in offsets { ledger = ledger.recording(snapshot(at: offset)) }
        var transcripts: [Date: Date] = [:]
        for p in processes() where p.pid >= 1100 && p.pid < 1110 { transcripts[p.start] = now.addingTimeInterval(-19 * h) }
        transcripts[now.addingTimeInterval(-3 * h)] = now.addingTimeInterval(-5 * 60)            // session 1111
        transcripts[now.addingTimeInterval(-26 * h)] = now.addingTimeInterval(-20 * h)           // terminal session
        let gone: Set<String> = [repo + "/.claude/worktrees/old-branch"]
        let context = RunningContext(selfPID: 5200, agentFolders: ["/Users/me/code"], folderExists: { !gone.contains($0) })
        return RunningClassifier.classify(snapshot(at: 0), ledger: ledger, transcripts: FakeTranscripts(byStart: transcripts),
                                          settings: settings, context: context)
    }

    // MARK: Table

    func testReferenceFixture() {
        let items = classify()
        let byPID = Dictionary(items.map { ($0.identity.pid, $0) }, uniquingKeysWith: { a, _ in a })

        var expected: [(Int32, RunningGroup, Safety, RunningReason)] = []
        for i in 0..<10 {
            expected.append((1100 + Int32(i), .session, .review, .noActivity(duration: 19 * h, rssBytes: 325 * mb, children: 1)))
            expected.append((1200 + Int32(i), .mcpServer, .keep, .usedByLiveSession))   // its session is held by the app
        }
        expected += [
            (1110, .session, .keep, .startedRecently(age: 0.5 * h)),
            (1111, .session, .keep, .activeRecently(ago: 5 * 60)),
            (1210, .mcpServer, .keep, .usedByLiveSession),
            (1211, .mcpServer, .keep, .usedByLiveSession),
            // Both copies the app holds, in one row on the older copy.
            (600, .mcpServer, .review, .extraCopies(app: "Claude", copies: 2)),
            (2000, .mcpServer, .safe, .sessionEnded),
            (2002, .mcpServer, .safe, .sessionEnded),
            (3002, .session, .review, .noActivity(duration: 20 * h, rssBytes: 200 * mb + 11 * 10 * mb, children: 11)),
            (3004, .task, .review, .waitingForInput(command: "less")),
            (3006, .task, .review, .noProgress(duration: 40 * 60)),
            (3007, .task, .review, .spinning(duration: 15 * 60)),
            (3010, .devServer, .review, .leftRunning(agent: "Claude Code", port: 5173, age: 21 * h)),
            (4000, .devServer, .safe, .folderGone(port: 3000)),
            (4001, .devServer, .review, .leftRunning(agent: nil, port: 8080, age: 21 * h)),
            (4003, .devServer, .review, .leftRunning(agent: nil, port: 4173, age: 2 * h)),
            (500, .sleepBlocker, .keep, .keepsAwake(owner: "Claude", duration: 22 * h)),
            (7001, .sleepBlocker, .keep, .keepsAwake(owner: "Simulator", duration: 2 * h)),
        ]

        for (pid, group, safety, reason) in expected {
            guard let item = byPID[pid] else { XCTFail("\(pid) not listed"); continue }
            XCTAssertEqual(item.group, group, "\(pid)")
            XCTAssertEqual(item.safety, safety, "\(pid)")
            XCTAssertEqual(item.reason, reason, "\(pid): \(item.reason.text)")
        }
        XCTAssertEqual(Set(items.map(\.identity.pid)), Set(expected.map(\.0)), "nothing else is listed")
        XCTAssertEqual(items.count, expected.count, "one row per process, one for all the copies an app holds")
    }

    // MARK: Details of the fixture

    func testSessionsHeldByTheAppOfferNoStop() throws {
        let items = classify()
        let desktop = try XCTUnwrap(items.first { $0.identity.pid == 1100 })
        XCTAssertEqual(desktop.title, "Claude Code")
        XCTAssertEqual(desktop.heldBy, "Claude")
        XCTAssertFalse(desktop.canStop)
        XCTAssertFalse(desktop.isSelectable)
        XCTAssertEqual(desktop.hint, "Close it in Claude to end it")
        XCTAssertEqual(desktop.cwd, repo)
        XCTAssertEqual(desktop.processCount, 2)

        let terminal = try XCTUnwrap(items.first { $0.identity.pid == 3002 })
        XCTAssertNil(terminal.heldBy)
        XCTAssertTrue(terminal.canStop)
        XCTAssertTrue(terminal.isSelectable)
        XCTAssertEqual(terminal.ports, [5173])
        XCTAssertTrue(terminal.groupScope)
        XCTAssertTrue(desktop.groupScope)
    }

    func testMCPCopiesAreGroupedAndFollowTheirSession() throws {
        let items = classify().filter { $0.group == .mcpServer }
        let copies = items.filter { $0.groupKey == "example-mcp" }
        XCTAssertEqual(copies.count, 12)
        XCTAssertTrue(copies.allSatisfy { $0.copies == 12 && $0.title == "example-mcp" && !$0.canStop })
        let first = try XCTUnwrap(copies.first { $0.identity.pid == 1200 })
        XCTAssertEqual(first.sessionID, RunningItem.id(ProcessIdentity(pid: 1100, start: now.addingTimeInterval(-20 * h))))

        let held = try XCTUnwrap(items.first { $0.identity.pid == 600 })
        XCTAssertEqual(held.groupKey, "sample-mcp-server --stdio")
        XCTAssertEqual(held.hint, "Quit and reopen Claude to clear the extra copies")
        XCTAssertEqual(held.copies, 2)
        XCTAssertEqual(held.rssBytes, 60 * mb, "the row holds every copy")
        XCTAssertEqual(held.processCount, 2)
        XCTAssertEqual(held.safety, .review)
        XCTAssertFalse(held.canStop)
        XCTAssertFalse(held.isSelectable, "only quitting the app clears them")
        XCTAssertNil(items.first { $0.identity.pid == 601 })

        XCTAssertEqual(first.sessionPlace, "demo-app", "the row says which session uses it")

        let orphan = try XCTUnwrap(items.first { $0.identity.pid == 2000 })
        XCTAssertEqual(orphan.title, "@modelcontextprotocol/server-demo")
        XCTAssertEqual(orphan.processCount, 2, "the node child is part of the server, not a second row")
        XCTAssertEqual(orphan.rssBytes, 60 * mb)
        XCTAssertTrue(orphan.isSelectable)
        XCTAssertNil(orphan.agent)

        let remote = try XCTUnwrap(items.first { $0.identity.pid == 2002 })
        XCTAssertFalse(remote.command.contains("abc123"))
        XCTAssertFalse(remote.groupKey?.contains("abc123") ?? true)
        XCTAssertEqual(remote.title, "mcp-remote · mcp.example.com")
    }

    /// Claude Desktop runs Claude Code from a bundle in Application Support (`…/claude.app/Contents/MacOS/
    /// claude`): each of those is a session held by the app, and the MCP servers each one starts are
    /// that session's, not copies the app holds.
    func testBundledClaudeCodeIsASessionNotAnApp() throws {
        let cli = "/Users/me/Library/Application Support/Claude/claude-code/9.9.9/claude.app/Contents/MacOS/claude --args-from-env"
        let app = "/Applications/Claude.app/Contents"
        var rows = [proc(1, 0, "/sbin/launchd", uid: 0), proc(10, 1, app + "/MacOS/Claude")]
        for i: Int32 in 0..<3 {
            rows.append(proc(20 + i, 10, app + "/Helpers/disclaimer --pgroup -- " + cli, age: h))
            rows.append(proc(30 + i, 20 + i, cli, age: h, cwd: repo, pgid: 20 + i))
            rows.append(proc(40 + i, 30 + i, "uv tool uvx sample-mcp-proxy --region x", age: h, pgid: 20 + i))
        }
        let snap = ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: [:], sleepAssertions: [])
        let items = RunningClassifier.classify(snap, context: RunningContext(selfPID: 99))
        XCTAssertNil(RunningClassifier.agentApp(cli))
        XCTAssertEqual(ProcessTable.executableName(app + "/Helpers/disclaimer --pgroup -- " + cli), "disclaimer",
                       "the bundle in its arguments is not its executable")
        XCTAssertEqual(ProcessTable.executableName(cli), "claude")
        XCTAssertEqual(ProcessTable.executableName("/Applications/Visual Studio Code - Insiders.app/Contents/MacOS/Electron --x"), "Electron")
        let sessions = items.filter { $0.group == .session }
        XCTAssertEqual(Set(sessions.map(\.identity.pid)), [30, 31, 32])
        XCTAssertTrue(sessions.allSatisfy { $0.heldBy == "Claude" && !$0.canStop && $0.groupScope })
        let appStart = try XCTUnwrap(rows.first { $0.pid == 10 }).start
        XCTAssertTrue(sessions.allSatisfy { $0.heldBySince == appStart }, "the app's own start, not its helper's")
        let servers = items.filter { $0.group == .mcpServer }
        XCTAssertEqual(servers.count, 3, "one per session")
        XCTAssertTrue(servers.allSatisfy { $0.reason == .usedByLiveSession && $0.sessionID != nil && $0.copies == 3 })
    }

    func testDevServerTitles() {
        let titles = Dictionary(classify().filter { $0.group == .devServer }.map { ($0.identity.pid, $0.title) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(titles, [3010: "vite", 4000: "server.js", 4001: "http.server", 4003: "preview.js"])
    }

    func testReasonsReadWell() throws {
        let items = classify()
        func text(_ pid: Int32) -> String? { items.first { $0.identity.pid == pid }?.reason.text }
        XCTAssertEqual(text(1100), "No activity for 19 h · 325 MB · 1 child process")
        XCTAssertEqual(text(1111), "Active 5 min ago")
        XCTAssertEqual(text(3004), "Waiting for input · less")
        XCTAssertEqual(text(3007), "Using a full CPU core for 15 min")
        XCTAssertEqual(text(4000), "Its folder is gone · port 3000")
        XCTAssertEqual(text(4001), "Left running by an agent · port 8080 · 21 h")
        XCTAssertEqual(text(3010), "Left running by Claude Code · port 5173 · 21 h")
        XCTAssertEqual(text(500), "Claude has kept the Mac awake for 22 h")
        XCTAssertEqual(text(2000), "Its agent session has ended")
    }

    func testIdleThresholdComesFromSettings() throws {
        let items = classify(settings: RunningSettings(idleHours: 24, stuckMinutes: 60))
        let session = try XCTUnwrap(items.first { $0.identity.pid == 1100 })
        XCTAssertEqual(session.safety, .keep)
        XCTAssertEqual(session.reason, .activeRecently(ago: 19 * h))
        XCTAssertEqual(items.first { $0.identity.pid == 1200 }?.reason, .usedByLiveSession)
        XCTAssertNil(items.first { $0.identity.pid == 3006 }, "40 min without progress is under 60")
    }

    func testNoSnapshotHistoryMeansNoStuckTasks() {
        let gone: Set<String> = [repo + "/.claude/worktrees/old-branch"]
        let context = RunningContext(selfPID: 5200, agentFolders: ["/Users/me/code"], folderExists: { !gone.contains($0) })
        let items = RunningClassifier.classify(snapshot(at: 0), context: context)
        let tasks = items.filter { $0.group == .task }
        // One snapshot shows only the pager: no progress and spinning need an earlier snapshot (the
        // spinning task has not used 80 % of a core over its whole life).
        XCTAssertEqual(Set(tasks.map(\.identity.pid)), [3004])
        // Without transcripts or history, an old session's activity is unknown, never "idle".
        XCTAssertEqual(items.first { $0.identity.pid == 1100 }?.reason, .activityUnknown(age: 20 * h))
        XCTAssertEqual(items.first { $0.identity.pid == 1111 }?.reason, .startedRecently(age: 3 * h))
    }

    func testNothingIsListedWithoutAgents() {
        let rows = [
            proc(10, 1, "/Applications/Safari.app/Contents/MacOS/Safari"),
            proc(11, 1, "node server.js", cwd: "/Users/me/elsewhere"),
            proc(12, 11, "less x"),
        ]
        let snap = ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: [11: [3000]])
        XCTAssertEqual(RunningClassifier.classify(snap, context: RunningContext(selfPID: 99)), [])
    }

    func testOtherUsersAndSelfAreNeverListed() {
        let rows = [
            proc(10, 1, "npx mcp-remote https://mcp.example.com/sse", uid: 0),
            proc(11, 1, "npx mcp-remote https://mcp.example.com/sse"),
            proc(12, 11, "/Applications/Agent Sweeper.app/Contents/MacOS/Agent Sweeper"),
        ]
        let snap = ProcessSnapshot(takenAt: now, uid: uid, processes: rows)
        // pid 12 is the app; its parent 11 is an ancestor, so it is excluded too.
        XCTAssertEqual(RunningClassifier.classify(snap, context: RunningContext(selfPID: 12)), [])
        XCTAssertEqual(RunningClassifier.classify(snap, context: RunningContext(selfPID: 99)).map(\.identity.pid), [11])
    }

    func testStdioChildOfASessionIsAnMCPServer() {
        let rows = [
            proc(10, 1, "/Users/me/.local/bin/claude", age: h, cwd: repo),
            proc(11, 10, "node /Users/me/servers/notes/index.js"),
            proc(12, 10, "/bin/zsh -c npm test"),
        ]
        let items = RunningClassifier.classify(ProcessSnapshot(takenAt: now, uid: uid, processes: rows), context: RunningContext(selfPID: 99))
        XCTAssertEqual(items.first { $0.identity.pid == 11 }?.group, .mcpServer)
        XCTAssertEqual(items.first { $0.identity.pid == 11 }?.title, "index.js")
        XCTAssertNil(items.first { $0.identity.pid == 12 })
    }

    func testDevServerListeningInAChildIsNotAnMCPServer() throws {
        for command in ["pnpm dev", "node /opt/tools/bin/pnpm run dev", "npx vite", "python3 manage.py runserver"] {
            let child = command.hasPrefix("python3") ? command : "node /Users/me/code/demo-app/node_modules/vite/bin/vite.js"
            let rows = [
                proc(10, 1, "/Users/me/.local/bin/claude", age: 0.5 * h, cwd: repo),
                proc(11, 10, command, cwd: repo),
                proc(12, 11, "sh -c vite", cwd: repo),
                proc(13, command.hasPrefix("python3") ? 11 : 12, child, cwd: repo),
            ]
            let items = RunningClassifier.classify(ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: [13: [5173]]),
                                                   context: RunningContext(selfPID: 99, folderExists: { _ in true }))
            XCTAssertFalse(items.contains { $0.group == .mcpServer }, command)
            let server = try XCTUnwrap(items.first { $0.group == .devServer }, command)
            XCTAssertEqual(server.identity.pid, 13, command)
            XCTAssertEqual(server.ports, [5173], command)
            XCTAssertEqual(server.reason, .usedByLiveSession, command)
        }
    }

    func testHelpersOfADevServerAreNotStuckTasks() {
        let rows = [
            proc(10, 1, "/Users/me/.local/bin/claude", age: h, cwd: repo),
            proc(11, 10, "pnpm dev", cwd: repo),
            proc(12, 11, "node /Users/me/code/demo-app/node_modules/.bin/vite", cwd: repo),
            proc(13, 11, "node worker.js", cwd: repo),
            proc(20, 10, "/bin/zsh -c node build.js", cwd: repo),
            proc(21, 20, "node build.js", cwd: repo),
        ]
        func snap(_ at: TimeInterval) -> ProcessSnapshot {
            ProcessSnapshot(takenAt: now.addingTimeInterval(at), uid: uid, processes: rows, listeningPorts: [12: [5173]])
        }
        let items = RunningClassifier.classify(snap(0), ledger: ActivityLedger().recording(snap(-2400)).recording(snap(0)),
                                               context: RunningContext(selfPID: 99, folderExists: { _ in true }))
        XCTAssertEqual(items.filter { $0.group == .devServer }.map(\.identity.pid), [12])
        XCTAssertEqual(items.filter { $0.group == .task }.map(\.identity.pid), [21], "only the build, not the dev server's helper")
    }

    func testMCPServerWithAListeningChildStaysAnMCPServer() {
        for command in ["npm exec @scope/notes-server", "node /Users/me/servers/notes/index.js", "uv run server.py",
                        "pnpm dlx notes-server", "pnpm run mcp:dev", "npx -y example-mcp", "bun run /Users/me/servers/notes/index.ts"] {
            let rows = [
                proc(10, 1, "/Users/me/.local/bin/claude", age: 0.5 * h, cwd: repo),
                proc(11, 10, command),
                proc(12, 11, "node /Users/me/servers/bridge.js"),
            ]
            let items = RunningClassifier.classify(ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: [12: [9100]]),
                                                   context: RunningContext(selfPID: 99))
            XCTAssertEqual(items.first { $0.identity.pid == 11 }?.group, .mcpServer, command)
            XCTAssertFalse(items.contains { $0.group == .devServer }, command)
        }
    }

    func testStoppedProcessIsWaitingForInput() {
        let rows = [
            proc(10, 1, "/Users/me/.local/bin/claude", age: h),
            proc(11, 10, "/bin/zsh -c git push"),
            proc(12, 11, "git push", stat: "T+"),
        ]
        let items = RunningClassifier.classify(ProcessSnapshot(takenAt: now, uid: uid, processes: rows), context: RunningContext(selfPID: 99))
        XCTAssertEqual(items.first { $0.identity.pid == 12 }?.reason, .waitingForInput(command: "git"))
    }
}

// MARK: - Ancestry, orphans and process groups (SPEC §15.1, §4 invariant 17)

final class RunningAncestryTests: XCTestCase {
    let context = RunningContext(selfPID: 99, agentFolders: ["/Users/me/code"], folderExists: { _ in true })

    func classify(_ rows: [RunningProcess], jobs: Set<Int32> = [], ports: [Int32: [Int]] = [:], ledger: ActivityLedger? = nil) -> [RunningItem] {
        let snap = ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: ports, launchdJobPIDs: jobs)
        return RunningClassifier.classify(snap, ledger: ledger ?? ActivityLedger().recording(snap), context: context)
    }

    func testEditorsCountOnlyThroughTheirAgentProcesses() throws {
        let vscode = "/Applications/Visual Studio Code.app/Contents"
        let rows = [
            proc(10, 1, vscode + "/MacOS/Electron"),
            proc(11, 10, vscode + "/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin) --type=utility"),
            proc(12, 11, "/bin/zsh -l"),                                                // the built-in terminal
            proc(13, 12, "npx example-mcp"),                                            // run by the user
            proc(14, 12, "node server.js", cwd: "/Users/me/code/demo-app"),             // run by the user
            proc(15, 11, "node /Users/me/.vscode/extensions/example-mcp-ext/server.js"), // an editor helper
            proc(16, 12, "/Users/me/.local/bin/claude", age: 0.5 * h, cwd: "/Users/me/code/demo-app"),
            proc(17, 11, "/Users/me/.local/bin/claude", age: 0.5 * h, cwd: "/Users/me/code/demo-app"),
            proc(18, 17, "npx -y example-mcp"),
        ]
        let items = classify(rows, ports: [14: [3000]])
        XCTAssertEqual(items.map(\.identity.pid).sorted(), [16, 17, 18])
        let terminal = try XCTUnwrap(items.first { $0.identity.pid == 16 })
        XCTAssertNil(terminal.heldBy, "started in the editor's terminal")
        XCTAssertTrue(terminal.canStop)
        XCTAssertTrue(terminal.groupScope)
        let extensionSession = try XCTUnwrap(items.first { $0.identity.pid == 17 })
        XCTAssertEqual(extensionSession.heldBy, "VS Code")
        XCTAssertFalse(extensionSession.canStop)
        XCTAssertEqual(items.first { $0.identity.pid == 18 }?.reason, .usedByLiveSession)
    }

    func testOrphansMustBeLeftoversThemselves() {
        let rows = [
            proc(10, 1, "npx -y mcp-proxy --port 9000"),                                    // a launchd job
            proc(11, 1, "/Applications/Foo-MCP.app/Contents/MacOS/Foo-MCP"),                // an app
            proc(12, 1, "/usr/libexec/example-mcp-helper"),                                 // a system program
            proc(13, 1, "node server.js", cwd: "/Users/me/code/demo-app"),                  // a launchd job
            proc(14, 1, "/Users/me/bin/launcher"),
            proc(15, 14, "npx -y example-mcp"),                                             // its parent is alive
            proc(16, 1, "npx -y example-mcp"),                                              // a real orphan
        ]
        let items = classify(rows, jobs: [10, 13], ports: [13: [3000]])
        XCTAssertEqual(items.map(\.identity.pid), [16])
        XCTAssertEqual(items.first?.safety, .safe)
    }

    func testListeningChildIsPartOfItsServer() throws {
        // pids wrapped: the child has the lower pid.
        let rows = [
            proc(900, 1, "node /Users/me/code/demo-app/node_modules/.bin/next dev", cwd: "/Users/me/code/demo-app"),
            proc(50, 900, "node /Users/me/code/demo-app/node_modules/next/dist/server/lib/start-server.js", cwd: "/Users/me/code/demo-app"),
        ]
        let items = classify(rows, ports: [900: [3000], 50: [3001]])
        XCTAssertEqual(items.map(\.identity.pid), [900])
        XCTAssertEqual(items.first?.ports, [3000, 3001])
        XCTAssertEqual(items.first?.processCount, 2)
    }

    func testNpmExecIsNpx() throws {
        let rows = [
            proc(10, 1, "/Users/me/.local/bin/claude", age: 0.5 * h),
            proc(11, 10, "npm exec @scope/notes-server"),
            proc(12, 11, "sh -c notes-server"),
            proc(13, 12, "node /Users/me/.npm/_npx/77/node_modules/.bin/notes-server"),
            proc(20, 10, "/bin/zsh -c npx create-thing"),
            proc(21, 20, "npm exec create-thing"),
        ]
        let before = ProcessSnapshot(takenAt: now.addingTimeInterval(-2400), uid: uid, processes: rows)
        let ledger = ActivityLedger().recording(before).recording(ProcessSnapshot(takenAt: now, uid: uid, processes: rows))
        let items = classify(rows, ledger: ledger)
        XCTAssertEqual(items.first { $0.identity.pid == 11 }?.group, .mcpServer)
        XCTAssertEqual(items.first { $0.identity.pid == 11 }?.title, "@scope/notes-server")
        XCTAssertNil(items.first { $0.identity.pid == 13 }, "part of the server, not a stuck task")
        XCTAssertEqual(items.first { $0.identity.pid == 21 }?.reason, .waitingForInput(command: "npx"))
    }

    func testProcessGroupScope() throws {
        let app = "/Applications/Claude.app/Contents"
        let rows = [
            proc(1, 0, "/sbin/launchd", uid: 0),
            proc(10, 1, app + "/MacOS/Claude"),
            proc(20, 10, app + "/Helpers/disclaimer -- claude"),                         // its own group
            proc(21, 20, "/Users/me/.local/bin/claude", pgid: 20),
            proc(30, 10, "/Users/me/.local/bin/claude", pgid: 10),                       // the app's group
            proc(40, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            proc(41, 40, "-zsh"),
            proc(42, 41, "/Users/me/.local/bin/claude", pgid: 42),                       // led by itself
            proc(43, 41, "/Users/me/.local/bin/claude", pgid: 41),                       // the shell's group
        ]
        let scope = Dictionary(classify(rows).filter { $0.group == .session }.map { ($0.identity.pid, $0.groupScope) },
                               uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(scope, [21: true, 30: false, 42: true, 43: false])
    }
}

// MARK: - Second review

final class RunningReviewTests: XCTestCase {
    let repo = "/Users/me/code/demo-app"
    let context = RunningContext(selfPID: 99, agentFolders: ["/Users/me/code"], folderExists: { _ in true })

    func classify(_ rows: [RunningProcess], ports: [Int32: [Int]] = [:], assertions: [SleepAssertion] = [],
                  earlier: TimeInterval? = nil, transcripts: TranscriptActivityReading = NoTranscriptActivity()) -> [RunningItem] {
        let snap = ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: ports, sleepAssertions: assertions)
        var ledger = ActivityLedger()
        if let earlier { ledger = ledger.recording(ProcessSnapshot(takenAt: now.addingTimeInterval(-earlier), uid: uid, processes: rows)) }
        return RunningClassifier.classify(snap, ledger: ledger.recording(snap), transcripts: transcripts, context: context)
    }

    func testTitleNeverShowsASecret() throws {
        let rows = [proc(10, 1, "env OPENAI_API_KEY=sk-abc123456789abcdef node server.js", cwd: repo)]
        let item = try XCTUnwrap(classify(rows, ports: [10: [3000]]).first)
        XCTAssertEqual(item.title, "server.js")
        XCTAssertFalse(item.command.contains("sk-abc"))
    }

    func testLeftOverNpmRunDev() throws {
        let rows = [
            proc(900, 1, "npm run dev", age: 5 * h, cwd: repo),
            proc(901, 900, "sh -c vite", cwd: repo),
            proc(902, 901, "node /Users/me/code/demo-app/node_modules/.bin/vite", cwd: repo),
        ]
        let items = classify(rows, ports: [902: [5173]])
        XCTAssertEqual(items.map(\.identity.pid), [900], "the orphan is the row, with its listening child")
        XCTAssertEqual(items.first?.reason, .leftRunning(agent: nil, port: 5173, age: 5 * h))
        XCTAssertEqual(items.first?.ports, [5173])
        XCTAssertEqual(items.first?.processCount, 3)
    }

    func testDevServerUnderTmuxOrPm2IsNeverTheirServer() {
        let tmux = [
            proc(800, 1, "tmux new -s dev"),
            proc(801, 800, "-zsh", cwd: repo, tty: "ttys004"),
            proc(802, 801, "npm run dev", cwd: repo, tty: "ttys004"),
            proc(803, 802, "node /Users/me/code/demo-app/node_modules/.bin/vite", cwd: repo, tty: "ttys004"),
        ]
        XCTAssertFalse(classify(tmux, ports: [803: [5173]]).contains { [800, 801, 802].contains($0.identity.pid) },
                       "the tmux server, its shell and npm in a terminal are never a dev server row")
        let pm2 = [
            proc(810, 1, "PM2 v5.3.0: God Daemon (/Users/me/.pm2)"),
            proc(811, 810, "node /Users/me/code/demo-app/server.js", cwd: repo),
        ]
        XCTAssertFalse(classify(pm2, ports: [811: [3000]]).contains { $0.identity.pid == 810 }, "never the process manager")
        let launcher = [
            proc(820, 1, "screen -dmS web"),
            proc(821, 820, "sh -c npm start", cwd: repo),
            proc(822, 821, "node server.js", cwd: repo),
        ]
        XCTAssertFalse(classify(launcher, ports: [822: [8080]]).contains { $0.identity.pid == 820 }, "never the screen server")
        let forever = [
            proc(830, 1, "node /Users/me/.npm-global/lib/node_modules/forever/bin/monitor server.js", cwd: repo),
            proc(831, 830, "node server.js", cwd: repo),
        ]
        XCTAssertFalse(classify(forever, ports: [831: [3000]]).contains { $0.identity.pid == 830 }, "a node process manager is not a runner")
        let local = [
            proc(832, 1, "node /Users/me/code/demo-app/node_modules/.bin/forever server.js", cwd: repo),
            proc(833, 832, "node server.js", cwd: repo),
        ]
        XCTAssertFalse(classify(local, ports: [833: [3000]]).contains { $0.identity.pid == 832 }, "not even from node_modules/.bin")
    }

    func testLeftOverReloaderAndNodeRunnerAreRows() {
        let reloader = [
            proc(840, 1, "python3 manage.py runserver", cwd: repo),
            proc(841, 840, "python3 manage.py runserver", cwd: repo),
        ]
        XCTAssertEqual(classify(reloader, ports: [841: [8000]]).map(\.identity.pid), [840], "the reloader is the orphan")
        let npm = [
            proc(850, 1, "node /usr/local/lib/node_modules/npm/bin/npm-cli.js run dev", cwd: repo),
            proc(851, 850, "node /Users/me/code/demo-app/node_modules/.bin/vite", cwd: repo),
        ]
        XCTAssertEqual(classify(npm, ports: [851: [5173]]).map(\.identity.pid), [850])
    }

    func testSessionBelowAnMCPServerKeepsItsOwnRows() throws {
        let rows = [
            proc(10, 1, "/Applications/Claude.app/Contents/MacOS/Claude"),
            proc(11, 10, "npx -y claude-code-mcp"),
            proc(12, 11, "/Users/me/.local/bin/claude -p", age: h),
            proc(13, 12, "npx -y example-mcp"),
            proc(14, 12, "less notes.md"),
        ]
        let items = classify(rows)
        XCTAssertEqual(items.first { $0.identity.pid == 13 }?.group, .mcpServer)
        XCTAssertEqual(items.first { $0.identity.pid == 13 }?.reason, .usedByLiveSession)
        XCTAssertEqual(items.first { $0.identity.pid == 14 }?.reason, .waitingForInput(command: "less"))
        XCTAssertEqual(items.first { $0.identity.pid == 11 }?.processCount, 1, "the session is not part of the server")
    }

    func testBriefSSHIsNotWaiting() {
        let rows = [
            proc(10, 1, "/Users/me/.local/bin/claude", age: h),
            proc(11, 10, "git push"),
            proc(12, 11, "ssh git@example.com git-receive-pack x"),
        ]
        XCTAssertNil(classify(rows).first { $0.identity.pid == 12 }, "just started: no history")
        XCTAssertNil(classify(rows, earlier: 30).first { $0.identity.pid == 12 }, "quiet for 30 s only")
        XCTAssertEqual(classify(rows, earlier: 120).first { $0.identity.pid == 12 }?.reason, .waitingForInput(command: "ssh"))
    }

    func testIDsAreUnique() {
        let rows = [
            proc(500, 1, "/Applications/Claude.app/Contents/MacOS/Claude"),
            proc(10, 1, "/Users/me/.local/bin/claude", age: h),
            proc(11, 10, "less notes.md"),
        ]
        let assertions = [
            SleepAssertion(pid: 500, processName: "Claude", type: "PreventUserIdleSystemSleep", name: "a", age: h, createdFor: nil),
            SleepAssertion(pid: 500, processName: "Claude", type: "PreventSystemSleep", name: "b", age: 2 * h, createdFor: nil),
            SleepAssertion(pid: 11, processName: "less", type: "PreventUserIdleSystemSleep", name: "c", age: 60, createdFor: nil),
        ]
        let items = classify(rows, assertions: assertions)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        let blockers = items.filter { $0.group == .sleepBlocker }
        XCTAssertEqual(blockers.count, 2, "one row per process")
        XCTAssertEqual(blockers.first { $0.identity.pid == 500 }?.reason, .keepsAwake(owner: "Claude", duration: 2 * h))
        XCTAssertEqual(blockers.first { $0.identity.pid == 11 }?.reason, .keepsAwake(owner: "Claude Code", duration: 60))
    }

    func testATranscriptBelongsToOneSession() {
        let startA = now.addingTimeInterval(-3 * h)
        let rows = [
            proc(10, 1, "/Users/me/.local/bin/claude", age: 3 * h, cwd: repo),          // left at the prompt
            proc(11, 1, "/Users/me/.local/bin/claude", age: 3 * h - 30, cwd: repo),     // started 30 s later, used
        ]
        let files = FakeTranscriptFiles(files: [("/t/b.jsonl", startA.addingTimeInterval(31), now.addingTimeInterval(-120))])
        let items = classify(rows, transcripts: files)
        XCTAssertEqual(items.first { $0.identity.pid == 11 }?.reason, .activeRecently(ago: 120))
        XCTAssertEqual(items.first { $0.identity.pid == 10 }?.reason, .startedRecently(age: 3 * h))
    }

    func testFolderGoneOnlyWhenItIsReallyGone() throws {
        let env = try TestEnv()
        defer { env.cleanup() }
        let file = try env.write(env.home + "/file.txt")
        XCTAssertFalse(RunningContext.isGone(env.home))
        XCTAssertTrue(RunningContext.isGone(env.home + "/missing"))
        XCTAssertTrue(RunningContext.isGone(file + "/below-a-file"))
    }
}

// MARK: - Spinning orphans (SPEC §15.1)

final class SpinningOrphanTests: XCTestCase {
    let rows: [RunningProcess] = [
        proc(10, 1, "/Users/me/bin/render-tool --out /private/var/folders/ab/cd12ef/T/render-1/out.mp4"),
        proc(11, 1, "ffmpeg -i input.mov output.mp4", cwd: "/Users/me/code/demo-app"),
        // Not spinning orphans, although they spin as much:
        proc(12, 1, "/Applications/Example.app/Contents/MacOS/Example /tmp/x"),       // a GUI app
        proc(13, 1, "/Users/me/bin/sync-tool /tmp/x"),                                // a launchd job
        proc(14, 1, "/Users/me/bin/watcher /tmp/x", tty: "ttys004"),                  // has a terminal
        proc(15, 1, "/usr/libexec/exampled /tmp/x"),                                  // a system daemon
        proc(16, 1, "/Users/me/bin/cruncher", cwd: "/Users/me/elsewhere"),            // nowhere agents work
        proc(17, 16, "/Users/me/bin/child /tmp/x"),                                   // its parent is alive
        proc(18, 1, "/Applications/Some Editor.app/Contents/Frameworks/Some Editor Helper.app/Contents/MacOS/Some Editor Helper --user-data-dir=/private/var/folders/ab/cd12ef/T/x"),
    ]

    /// Snapshots every 5 minutes for `minutes`, every process using `share` of a core.
    func classify(minutes: Double, share: Double = 0.95) -> [RunningItem] {
        var ledger = ActivityLedger()
        var last: ProcessSnapshot?
        var offset = -minutes * 60
        while offset <= 0 {
            let elapsed = minutes * 60 + offset
            let current = rows.map { p -> RunningProcess in
                var p = p
                p.cpuTime = 100 + elapsed * share
                return p
            }
            let snap = ProcessSnapshot(takenAt: now.addingTimeInterval(offset), uid: uid, processes: current, launchdJobPIDs: [13])
            ledger = ledger.recording(snap)
            last = snap
            offset += 300
        }
        let context = RunningContext(selfPID: 99, agentFolders: ["/Users/me/code"], temporaryFolders: [])
        return RunningClassifier.classify(last!, ledger: ledger, context: context)
    }

    func testOnlyCommandLineToolsLeftInAgentFoldersAreListed() throws {
        let items = classify(minutes: 40)
        XCTAssertEqual(items.map(\.identity.pid), [10, 11])
        let tool = try XCTUnwrap(items.first)
        XCTAssertEqual(tool.group, .task)
        XCTAssertEqual(tool.safety, .review)
        XCTAssertTrue(tool.canStop)
        XCTAssertEqual(tool.reason, .spinningOrphan(duration: 1800, place: .temporaryFolder))
        XCTAssertEqual(tool.reason.text, "Using a full CPU core for 30 min · its parent has exited · started in a temporary folder")
        XCTAssertEqual(items.last?.reason, .spinningOrphan(duration: 1800, place: .projectFolder))
    }

    /// `sh -c "ffmpeg … && …"`: the agent exited, the shell is left waiting for the tool, which spins.
    func testToolUnderAnOrphanedShellIsListed() throws {
        let tmp = "/private/var/folders/ab/cd12ef/T/voice"
        let shellRows = [
            proc(30, 1, "/bin/zsh -c ffmpeg -i \(tmp)/a.wav -af apad \(tmp)/out.wav && rm \(tmp)/a.wav"),
            proc(31, 30, "ffmpeg -i \(tmp)/a.wav -af apad \(tmp)/out.wav"),
            // A shell under a terminal, and a shell whose parent is alive: not orphans.
            proc(40, 1, "/bin/sh -c ffmpeg -i /tmp/x.wav /tmp/y.wav", tty: "ttys002"),
            proc(41, 40, "ffmpeg -i /tmp/x.wav /tmp/y.wav"),
            proc(50, 1, "/Users/me/bin/runner", cwd: "/Users/me/elsewhere"),
            proc(51, 50, "/bin/sh -c ffmpeg -i /tmp/x.wav /tmp/z.wav"),
            proc(52, 51, "ffmpeg -i /tmp/x.wav /tmp/z.wav"),
            // A login or interactive shell left without its terminal: the user's, not an agent's.
            proc(60, 1, "-zsh"),
            proc(61, 60, "ffmpeg -i /tmp/x.wav /tmp/w.wav"),
            proc(70, 1, "/bin/zsh -i"),
            proc(71, 70, "ffmpeg -i /tmp/x.wav /tmp/v.wav"),
        ]
        var ledger = ActivityLedger()
        var last: ProcessSnapshot?
        var offset: TimeInterval = -2400
        while offset <= 0 {
            let elapsed = 2400 + offset
            let current = shellRows.map { p -> RunningProcess in
                var p = p
                // Only the tools spin; the shells wait.
                p.cpuTime = p.executableName == "ffmpeg" ? 100 + elapsed * 0.95 : 1
                return p
            }
            let snap = ProcessSnapshot(takenAt: now.addingTimeInterval(offset), uid: uid, processes: current)
            ledger = ledger.recording(snap)
            last = snap
            offset += 300
        }
        let context = RunningContext(selfPID: 99, agentFolders: ["/Users/me/code"], temporaryFolders: [])
        let items = RunningClassifier.classify(last!, ledger: ledger, context: context)
        XCTAssertEqual(items.map(\.identity.pid), [31])
        let tool = try XCTUnwrap(items.first)
        XCTAssertEqual(tool.reason, .spinningOrphan(duration: 1800, place: .temporaryFolder, viaShell: true))
        XCTAssertEqual(tool.hint, "Started through a shell that is still waiting for it")
        XCTAssertTrue(tool.reason.text.contains("its agent has exited"))
        XCTAssertTrue(tool.canStop)
        XCTAssertFalse(tool.groupScope, "the tool alone, never the shell's group")
    }

    /// python.org and Homebrew Python run from a bundle inside their framework: still a command-line tool.
    func testFrameworkPythonIsNotAnApp() {
        let org = "/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python -m http.server 8000"
        let brew = "/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python serve.py"
        for args in [org, brew] {
            XCTAssertFalse(RunningClassifier.isBundledCommand(args), args)
            XCTAssertEqual(ProcessTable.executableName(args), "python3")
        }
        XCTAssertTrue(RunningClassifier.isBundledCommand("/Applications/Some.app/Contents/MacOS/Some --x"))
        XCTAssertTrue(RunningClassifier.isBundledCommand(
            "/Applications/Some.app/Contents/Frameworks/Python.framework/Versions/3.11/Resources/Python.app/Contents/MacOS/Python x.py"),
            "an app's own embedded Python stays part of the app")
        XCTAssertTrue(RunningClassifier.isBundledCommand(
            "/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python -m idlelib"), "IDLE is the user's")
        XCTAssertNil(RunningClassifier.agentApp(org))
    }

    func testOnlyCommandShells() {
        XCTAssertTrue(RunningClassifier.runsCommand("/bin/zsh -c ffmpeg -i a.wav b.wav"))
        XCTAssertTrue(RunningClassifier.runsCommand("/bin/zsh -c -l source x && eval y"))
        XCTAssertTrue(RunningClassifier.runsCommand("bash -lc make"))
        XCTAssertFalse(RunningClassifier.runsCommand("/bin/zsh -i"))
        XCTAssertFalse(RunningClassifier.runsCommand("/bin/zsh -l"))
        XCTAssertFalse(RunningClassifier.runsCommand("/bin/sh script.sh -c"))
    }

    func testUnderThirtyMinutesIsNotListed() {
        XCTAssertEqual(classify(minutes: 20), [])
    }

    func testBelowTheThresholdIsNotListed() {
        XCTAssertEqual(classify(minutes: 40, share: 0.5), [])
    }

    func testNeverGuessedFromTheStartTime() {
        // One snapshot only: CPU time over the whole life says 100 %, but nothing was measured.
        let busy = rows.map { p -> RunningProcess in var p = p; p.cpuTime = 30 * 3600; return p }
        let snap = ProcessSnapshot(takenAt: now, uid: uid, processes: busy)
        let context = RunningContext(selfPID: 99, agentFolders: ["/Users/me/code"], temporaryFolders: [])
        let ledger = ActivityLedger().recording(snap)
        XCTAssertEqual(RunningClassifier.classify(snap, ledger: ledger, context: context), [])
    }
}

// MARK: - Recognizers

final class RunningRecognizerTests: XCTestCase {
    func testAgentCLI() {
        let table: [(String, String?)] = [
            ("/Users/me/.local/bin/claude --resume", "Claude Code"),
            ("/Users/me/Library/Application Support/Claude/claude-code/2.0.0/claude --output-format stream-json", "Claude Code"),
            ("node /opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js", "Claude Code"),
            ("node /usr/local/bin/claude", "Claude Code"),
            ("/opt/homebrew/bin/codex exec", "Codex"),
            ("node /usr/local/lib/node_modules/@openai/codex/bin/codex.js", "Codex"),
            ("node /Users/me/servers/x/index.js --name claude", nil),
            ("/Applications/Claude.app/Contents/MacOS/Claude", nil),
            ("grep claude", nil),
        ]
        for (args, expected) in table { XCTAssertEqual(RunningClassifier.agentCLI(args), expected, args) }
    }

    func testAgentApp() {
        XCTAssertEqual(RunningClassifier.agentApp("/Applications/Claude.app/Contents/Helpers/disclaimer -- x"), "Claude")
        XCTAssertEqual(RunningClassifier.agentApp("/Applications/Cursor.app/Contents/MacOS/Cursor"), "Cursor")
        XCTAssertNil(RunningClassifier.agentApp("/Applications/Safari.app/Contents/MacOS/Safari"))
        XCTAssertNil(RunningClassifier.agentApp("/Users/me/.local/bin/claude"))
        XCTAssertNil(RunningClassifier.agentApp("/Users/me/Library/Application Support/Claude/claude-code/1.0.0/claude.app/Contents/MacOS/claude"))
    }

    func testLooksLikeMCP() {
        let yes = [
            "npx -y mcp-remote https://mcp.example.com/sse",
            "node /Users/me/.npm/_npx/0a1b/node_modules/.bin/example-mcp",
            "uvx sample-mcp-server",
            "uvx --from git+https://example.com/tools fetchmcp",
            "npx @modelcontextprotocol/server-filesystem /tmp",
            "/usr/local/bin/mcp-proxy --port 9000",
            "npx -y example-mcp@1.2.3",
            "npm exec @playwright/mcp@latest",
            "node /Users/me/.npm/_npx/12/node_modules/@playwright/mcp/cli.js",
        ]
        let no = ["node server.js", "python3 -m http.server 8080", "npm run dev", "-zsh", "less README.md", "/usr/bin/mcpx",
                  "npm exec @scope/notes-server", "uv run pytest tests/test_mcp_client.py", "git commit -m add-mcp-support",
                  "node /Users/me/servers/x/index.js --name example-mcp"]
        for a in yes { XCTAssertTrue(RunningClassifier.looksLikeMCP(a), a) }
        for a in no { XCTAssertFalse(RunningClassifier.looksLikeMCP(a), a) }
    }

    func testStartsDevServer() {
        for args in ["pnpm dev", "pnpm run start", "pnpm --filter web dev", "pnpm -C /Users/me/code/demo-app dev", "pnpm exec vite",
                     "node /Users/me/.cache/pnpm/9.0.0/bin/pnpm.cjs dev", "bun run dev", "deno task dev", "npx next@15 dev",
                     "node /Users/me/code/demo-app/node_modules/next/dist/bin/next dev", "uv run uvicorn app:app --reload",
                     "uv run python manage.py runserver", "uv --directory /Users/me/code/demo-app run uvicorn app:app",
                     "node /opt/tools/bin/yarn workspace web dev"] {
            XCTAssertTrue(RunningClassifier.startsDevServer(args), args)
        }
        for args in ["pnpm", "pnpm dlx notes-server", "pnpm exec notes-server", "pnpm run mcp:dev", "pnpm --filter=notes-mcp start",
                     "pnpm --filter @acme/mcp-tools dev", "node /opt/tools/bin/yarn workspace notes-mcp start", "npx notes-server", "npx tsx src/index.ts",
                     "bunx notes-server", "bun x notes-server", "bun run index.ts", "bun /Users/me/servers/notes/index.ts",
                     "deno run server.ts", "uvx notes-server", "uv run server.py", "node server.js", "docker run -i --rm example/notes",
                     "python3 -m notes_server"] {
            XCTAssertFalse(RunningClassifier.startsDevServer(args), args)
        }
    }

    func testMCPKeyCollapsesCopies() {
        XCTAssertEqual(RunningClassifier.mcpKey("npx -y example-mcp@1.2.3").key, RunningClassifier.mcpKey("npx example-mcp").key)
        XCTAssertEqual(RunningClassifier.mcpKey("node /a/.npm/_npx/11/node_modules/.bin/example-mcp").key,
                       RunningClassifier.mcpKey("node /a/.npm/_npx/22/node_modules/.bin/example-mcp").key)
        XCTAssertNotEqual(RunningClassifier.mcpKey("npx mcp-remote https://one.example.com/sse").key,
                          RunningClassifier.mcpKey("npx mcp-remote https://two.example.com/sse").key)
        let k = RunningClassifier.mcpKey("npx mcp-remote https://mcp.example.com/sse --header Authorization: Bearer s3cr3t")
        XCTAssertEqual(k.key, "mcp-remote https://mcp.example.com/sse --header ***")
        XCTAssertEqual(k.title, "mcp-remote · mcp.example.com")
    }

    func testDisplayName() {
        let table: [(String, String)] = [
            ("/a/node_modules/.bin/example-mcp", "example-mcp"),
            ("/a/node_modules/@scope/pkg/dist/index.js", "@scope/pkg"),
            ("@scope/pkg@2.0.0", "@scope/pkg"),
            ("example-mcp@latest", "example-mcp"),
            ("/usr/local/bin/tool", "tool"),
            ("https://mcp.example.com/sse", "https://mcp.example.com/sse"),
        ]
        for (word, expected) in table { XCTAssertEqual(RunningClassifier.displayName(word), expected, word) }
    }

    func testFolderNamesOfTranscripts() {
        XCTAssertEqual(ClaudeTranscriptMatcher.folderNames("/Users/me/code/demo.app"), ["-Users-me-code-demo-app"])
        XCTAssertEqual(ClaudeTranscriptMatcher.folderNames("/Users/me/my app"), ["-Users-me-my app", "-Users-me-my-app"])
        // One dash per UTF-16 code unit, as JavaScript counts: a decomposed accent and an emoji.
        XCTAssertEqual(ClaudeTranscriptMatcher.folderNames("/Users/me/cafe\u{301}").last, "-Users-me-cafe-")
        XCTAssertEqual(ClaudeTranscriptMatcher.folderNames("/a/\u{1F600}").last, "-a---")
    }

    func testDurationFormat() {
        XCTAssertEqual(RunningFormat.duration(10), "1 min")
        XCTAssertEqual(RunningFormat.duration(12 * 60), "12 min")
        XCTAssertEqual(RunningFormat.duration(18 * 3600), "18 h")
        XCTAssertEqual(RunningFormat.duration(50 * 3600), "2 d")
    }
}

// MARK: - Activity between snapshots

final class ActivityLedgerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func snap(_ offset: TimeInterval, cpu: TimeInterval, start: Date? = nil) -> ProcessSnapshot {
        let p = RunningProcess(pid: 42, ppid: 1, pgid: 42, uid: 501, start: start ?? t0.addingTimeInterval(-3600), stat: "S",
                               cpuTime: cpu, rssBytes: 0, args: "node x.js", cwd: nil)
        return ProcessSnapshot(takenAt: t0.addingTimeInterval(offset), uid: 501, processes: [p])
    }

    func testTimerTicksAreNotProgress() {
        var l = ActivityLedger().recording(snap(0, cpu: 10))
        let id = ProcessIdentity(pid: 42, start: t0.addingTimeInterval(-3600))
        XCTAssertNil(l.quietSince(id, now: t0), "seen once: unknown")
        l = l.recording(snap(60, cpu: 10.1))
        XCTAssertEqual(l.quietSince(id, now: t0.addingTimeInterval(60)), t0)
        l = l.recording(snap(120, cpu: 10.35))
        XCTAssertNil(l.entry(id)?.lastProgress, "0.25 s in a minute is under half a percent of a core")
        l = l.recording(snap(600, cpu: 14))
        XCTAssertEqual(l.entry(id)?.lastProgress, t0.addingTimeInterval(600))
        XCTAssertEqual(l.quietSince(id, now: t0.addingTimeInterval(600)), t0.addingTimeInterval(600))
    }

    func testWorkAfterALongIdleTimeIsProgress() {
        let id = ProcessIdentity(pid: 42, start: t0.addingTimeInterval(-3600))
        var l = ActivityLedger().recording(snap(0, cpu: 10))
        l = l.recording(snap(36_000, cpu: 10.5))          // 10 h of idle timers
        XCTAssertNil(l.entry(id)?.lastProgress)
        l = l.recording(snap(37_200, cpu: 70.5))          // then 60 s of work in 20 min
        XCTAssertEqual(l.entry(id)?.lastProgress, t0.addingTimeInterval(37_200))
    }

    func testCPUOverTheLastHour() {
        let start = t0.addingTimeInterval(-5 * 3600)
        func p(_ s: ProcessSnapshot) -> RunningProcess { s.processes[42]! }
        let first = snap(0, cpu: 10, start: start)
        var l = ActivityLedger().recording(first)
        XCTAssertNil(l.cpuLastHour(p(first), now: t0), "seen once and older than an hour: unknown")
        let second = snap(1_200, cpu: 40, start: start)
        l = l.recording(second)
        XCTAssertNil(l.cpuLastHour(p(second), now: t0.addingTimeInterval(1_200)), "watched for 20 min only: unknown")
        let third = snap(4_800, cpu: 100, start: start)
        l = l.recording(third)
        XCTAssertEqual(l.cpuLastHour(p(third), now: t0.addingTimeInterval(4_800)), 60, "since the sample an hour back")
        // Reads 15 min apart: the base sample is 75 min back: 125 s scaled to one hour.
        let fourth = snap(5_700, cpu: 165, start: start)
        l = l.recording(fourth)
        XCTAssertEqual(l.cpuLastHour(p(fourth), now: t0.addingTimeInterval(5_700))!, 100, accuracy: 0.001)
        let young = snap(0, cpu: 7, start: t0.addingTimeInterval(-600))
        XCTAssertEqual(ActivityLedger().cpuLastHour(p(young), now: t0), 7, "younger than an hour: its whole life")
    }

    func testAReusedPidIsANewProcess() {
        var l = ActivityLedger().recording(snap(0, cpu: 10))
        l = l.recording(snap(60, cpu: 0, start: t0.addingTimeInterval(30)))
        XCTAssertNil(l.entry(ProcessIdentity(pid: 42, start: t0.addingTimeInterval(-3600))), "the old process is gone")
        XCTAssertEqual(l.entry(ProcessIdentity(pid: 42, start: t0.addingTimeInterval(30)))?.firstSeen, t0.addingTimeInterval(60))
    }

    func testSpinningShareUsesTheWindow() throws {
        var l = ActivityLedger()
        let samples: [(TimeInterval, TimeInterval)] = [(0, 0), (300, 290), (700, 680), (900, 870)]
        for (offset, cpu) in samples { l = l.recording(snap(offset, cpu: cpu)) }
        let current = snap(900, cpu: 870).processes[42]!
        let share = try XCTUnwrap(l.cpuShare(current, now: t0.addingTimeInterval(900)))
        // The newest sample at least 10 minutes old is the one at t0 + 300.
        XCTAssertEqual(share.over, 600)
        let expectedShare: Double = 580.0 / 600.0
        XCTAssertEqual(share.share, expectedShare, accuracy: 0.0001)
    }
}

// MARK: - Transcript matching (temporary folder)

final class TranscriptMatcherTests: XCTestCase {
    var env: TestEnv!
    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// The modification date must be after the creation date: an earlier one moves the creation date too.
    func transcript(_ name: String, createdAfter delta: TimeInterval, modified: Date) throws {
        let path = try env.write(env.home + "/.claude/projects/-Users-me-code-demo-app/" + name, "{}\n")
        try FileManager.default.setAttributes([.creationDate: start.addingTimeInterval(delta), .modificationDate: modified],
                                              ofItemAtPath: path)
    }

    var matcher: ClaudeTranscriptMatcher { ClaudeTranscriptMatcher(projectsDir: env.home + "/.claude/projects") }

    func testClosestTranscriptAfterTheStartWins() throws {
        let modified = start.addingTimeInterval(7200)
        try transcript("a.jsonl", createdAfter: 20, modified: modified)
        try transcript("b.jsonl", createdAfter: 200, modified: start.addingTimeInterval(300))
        try transcript("c.jsonl", createdAfter: -3600, modified: start.addingTimeInterval(9000))
        XCTAssertEqual(matcher.match(cwd: "/Users/me/code/demo-app", processStart: start)?.modified, modified)
    }

    func testTwoCandidatesAsCloseAreUnknown() throws {
        try transcript("a.jsonl", createdAfter: 20, modified: start.addingTimeInterval(1000))
        try transcript("b.jsonl", createdAfter: 20.5, modified: start.addingTimeInterval(1000))
        XCTAssertNil(matcher.match(cwd: "/Users/me/code/demo-app", processStart: start))
    }

    func testNothingCloseEnoughIsUnknown() throws {
        try transcript("a.jsonl", createdAfter: 900, modified: start.addingTimeInterval(2000))
        XCTAssertNil(matcher.match(cwd: "/Users/me/code/demo-app", processStart: start))
        XCTAssertNil(matcher.match(cwd: "/Users/me/code/other", processStart: start))
    }
}
