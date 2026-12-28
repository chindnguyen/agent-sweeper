import Foundation

/// Made-up running processes and Docker stacks for the Running pages in tests and snapshots (the
/// shapes of SPEC §15, with placeholder names). Pids are far above any real pid, every path is under
/// `sampleHome`, and the sample provider's Executor has no process re-check, so a stop started from
/// this data is always skipped before any signal.
extension SampleScanProvider {
    var processesEnabled: Bool { true }

    func readRunning(docker: Bool) -> RunningState? {
        var state = Self.sampleRunning(now: now)
        if !docker {   // as the live provider: Docker is asked only when requested
            state.items.removeAll { $0.docker != nil }
            state.docker = nil
        }
        return state
    }

    /// Two servers declared for every project, with a copy in each of a dozen sessions.
    static func sampleMCPCopies(now: Date) -> RunningState {
        var state = sampleRunning(now: now)
        guard let live = state.items.first(where: { $0.process?.reason == .usedByLiveSession }), let base = live.process else { return state }
        let config = sampleHome + "/.claude.json"
        let desktop = sampleHome + "/Library/Application Support/Claude/claude_desktop_config.json"
        state.items.removeAll { $0.process?.group == .mcpServer && $0.safety == .keep }
        for (title, count, bytes, sources) in [
            ("cloud-proxy-mcp", 12, Int64(248_000_000), [MCPSource(name: "cloud", scope: .user, path: config),
                                                         MCPSource(name: "cloud", scope: .desktop, path: desktop)]),
            ("docs-mcp", 8, Int64(21_000_000), [MCPSource(name: "docs", scope: .user, path: config)]),
        ] {
            for n in 0..<count {
                var p = base
                p.id = "\(title)-\(n)"
                p.title = title
                p.groupKey = title
                p.sessionID = "sample-session-\(n)"
                p.sessionPlace = ["demo-app", "web-app", "pixel-lab"][n % 3]
                p.sessionHolders = ["Claude"]
                p.rssBytes = bytes
                p.copies = count
                p.mcpSources = sources
                state.items.append(RunningScanner.item(p, repoRoot: { _ in nil }))
            }
        }
        return state
    }

    static func sampleRunning(now: Date) -> RunningState {
        let h: TimeInterval = 3600
        let mb: Int64 = 1_000_000
        let home = sampleHome
        let demo = home + "/Developer/demo-app"
        let worktree = demo + "/.claude/worktrees/checkout-3f2a"
        let web = home + "/Developer/web-app"
        let lab = home + "/Developer/pixel-lab"
        var pid: Int32 = 4_100_000
        func row(_ group: RunningGroup, _ safety: Safety, _ reason: RunningReason, title: String, command: String,
                 cwd: String?, ports: [Int] = [], rss: Int64, cpu: TimeInterval, count: Int = 1, agent: String? = "Claude Code",
                 session: String? = nil, copies: Int = 1, canStop: Bool = true, hint: String? = nil, age: TimeInterval = 20 * h,
                 groupScope: Bool = false, pgid: Int32? = nil) -> RunningItem {
            pid += 7
            let identity = ProcessIdentity(pid: pid, start: now.addingTimeInterval(-age))
            return RunningItem(id: RunningItem.id(identity), group: group, safety: safety, reason: reason, identity: identity,
                               pgid: pgid ?? pid, title: title, command: command, cwd: cwd, ports: ports, rssBytes: rss, cpuTime: cpu,
                               processCount: count, agent: agent, heldBy: nil, sessionID: session, groupKey: nil, copies: copies,
                               canStop: canStop, hint: hint, groupScope: groupScope)
        }
        let s1Row = row(.session, .review, .noActivity(duration: 18 * h, rssBytes: 544 * mb, children: 3), title: "claude",
                     command: "claude", cwd: worktree, ports: [3001], rss: 544 * mb, cpu: 41, count: 4, groupScope: true)
        // A session row holds its whole tree; its stop reaches the members of its process group.
        var s1 = s1Row
        s1.reach = StopReach(own: .init(count: 1, rssBytes: 340 * mb, ports: []),
                             group: .init(count: 4, rssBytes: 544 * mb, ports: [3001]), outsideGroup: [])
        let s1mcp = row(.mcpServer, .keep, .followsSession, title: "docs-mcp", command: "npx docs-mcp", cwd: worktree,
                        rss: 22 * mb, cpu: 0, session: s1.id, canStop: false, pgid: s1.pgid)
        let s1dev = row(.devServer, .keep, .followsSession, title: "npm run start", command: "npm run start", cwd: worktree,
                        ports: [3001], rss: 180 * mb, cpu: 2, session: s1.id, canStop: false, pgid: s1.pgid)
        let s1less = row(.task, .review, .waitingForInput(command: "less"), title: "less", command: "less build.log",
                         cwd: worktree, rss: 2 * mb, cpu: 0, session: s1.id, age: 17 * h, pgid: s1.pgid)
        let s2 = row(.session, .review, .noActivity(duration: 22 * h, rssBytes: 420 * mb, children: 1), title: "claude",
                     command: "claude", cwd: web, rss: 420 * mb, cpu: 18, count: 2, age: 23 * h, groupScope: true)
        let s3 = row(.session, .review, .activityUnknown(age: 13 * h), title: "claude", command: "claude", cwd: web,
                     rss: 380 * mb, cpu: 9, age: 13 * h, groupScope: true)
        let s4 = row(.session, .keep, .activeRecently(ago: 12 * 60), title: "claude", command: "claude", cwd: lab,
                     rss: 410 * mb, cpu: 120, count: 4, age: 3 * h, groupScope: true)
        let orphanMCP = row(.mcpServer, .safe, .sessionEnded, title: "docs-mcp", command: "npx docs-mcp", cwd: nil,
                            rss: 24 * mb, cpu: 1, agent: nil, copies: 3)
        let orphanMCP2 = row(.mcpServer, .safe, .sessionEnded, title: "browser-mcp", command: "npx browser-mcp", cwd: nil,
                             rss: 60 * mb, cpu: 3, agent: nil)
        let liveMCP = row(.mcpServer, .keep, .usedByLiveSession, title: "docs-mcp", command: "npx docs-mcp", cwd: lab,
                          rss: 21 * mb, cpu: 0, session: s4.id, canStop: false, pgid: s4.pgid)
        let goneDev = row(.devServer, .safe, .folderGone(port: 5173), title: "vite", command: "node vite",
                          cwd: demo + "/.claude/worktrees/old-branch", ports: [5173], rss: 150 * mb, cpu: 30, agent: nil, age: 40 * h)
        let leftDev = row(.devServer, .review, .leftRunning(agent: "Claude Code", port: 8000, age: 21 * h), title: "python3 -m http.server",
                          command: "python3 -m http.server 8000", cwd: web, ports: [8000], rss: 14 * mb, cpu: 1, agent: nil, age: 21 * h)
        var blocker = row(.sleepBlocker, .keep, .keepsAwake(owner: "Claude", duration: 22 * h), title: "Claude",
                          command: "Claude", cwd: nil, rss: 0, cpu: 0, agent: "Claude", canStop: false,
                          hint: L("Quit \("Claude") to release it"), age: 23 * h)
        blocker.duration = 22 * h
        // CPU over the last hour, as two reads an hour apart would give; nil: seen only once.
        var rows = [s1, s1mcp, s1dev, s1less, s2, s3, s4, orphanMCP, orphanMCP2, liveMCP, goneDev, leftDev, blocker]
        let hour: [TimeInterval?] = [4, 0, 2, 0, 0, nil, 600, 0, 1, 0, 1_500, 0, nil]
        for (n, cpu) in hour.enumerated() { rows[n].cpuLastHour = cpu }
        let items = rows.map {
            RunningScanner.item($0, repoRoot: { path in
                [demo, web, lab].first { path == $0 || path.hasPrefix($0 + "/") }
            })
        }
        let started = now.addingTimeInterval(-26 * h)
        func container(_ n: Int, _ project: String) -> DockerContainer {
            DockerContainer(id: String(repeating: String(n % 10), count: 64), name: "supabase_service\(n)_\(project)", image: "postgres",
                            running: true, startedAt: started, labels: ["com.supabase.cli.project": project])
        }
        let stack = DockerStack(project: .supabase("web-app"), containers: (1...3).map { container($0, "web-app") },
                                workingDir: nil, repoPath: web, startedAt: started, safety: .review,
                                reason: .running(since: started, tiedTo: "web-app", now: now),
                                socket: home + "/.docker/run/docker.sock")
        return RunningState(items: items + [RunningScanner.item(stack)], problem: nil, docker: .running([stack]), at: now,
                            dockerAt: now)
    }
}
