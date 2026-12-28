import Foundation

// MARK: - Running processes as items (SPEC §15)
//
// Turns one process snapshot (and, when asked, one Docker pass) into `.processes` items. Read-only:
// it sends no signal and stops no container. A row that offers a stop carries the action the Executor
// runs after its own re-check (§15.3): `processTerminate` (the session's group for a session, the
// process alone otherwise) or `dockerStop` through the socket that listed the stack. It is not one of `ScanEngine.all`: snapshots follow their own rhythm (§15.6), and
// what earlier snapshots showed about CPU progress lives in the `ActivityLedger` the caller keeps.

struct RunningScanner {
    /// Takes one snapshot of the current user's processes.
    var snapshot: () -> ProcessSnapshot
    /// One Docker pass; nil = Docker is not read (the caller asked not to, or no socket was looked for).
    var docker: (() -> DockerState)?
    var transcripts: TranscriptActivityReading = NoTranscriptActivity()
    /// Claude Desktop's list of Claude Code sessions, for a link that opens a session (nil: not read).
    var desktopSessions: DesktopSessionReading? = nil
    /// The config files that declare MCP servers, to say where one comes from (nil: not read).
    var mcpConfig: MCPConfigReading? = nil
    var settings = RunningSettings()
    var context = RunningContext()
    /// The repo a working directory belongs to (for grouping by repo).
    var repoRoot: (String) -> String? = RepoIndex.repoRoot
    /// From how many bytes a group of processes is worth a warning.
    var heavyMemory = HeavyMemory.threshold(physicalMemory: ProcessInfo.processInfo.physicalMemory)

    struct Result {
        var items: [CleanItem]
        /// Why the list may be incomplete ("Docker did not answer"); nil when everything was read.
        var problem: String?
        /// nil when Docker was not read.
        var docker: DockerState?
        /// The ledger with this snapshot recorded: keep it for the next pass.
        var ledger: ActivityLedger
        /// Groups of processes that hold a large part of the Mac's memory (SPEC §15.5a); nil when the
        /// processes could not be read.
        var heavy: [HeavyMemory]? = []
    }

    /// The scanner the app and `--scan-json` use: real `ps`/`lsof`/`pmset`/`launchctl`, transcripts
    /// under `home/.claude/projects`, Docker through the first socket that answers.
    static func live(home: String, projectFolders: [String], repos: [String], settings: RunningSettings,
                     readDocker: Bool = true) -> RunningScanner {
        var context = RunningContext()
        context.agentFolders = projectFolders
        let docker: (() -> DockerState)? = readDocker ? {
            DockerSource(locator: DockerLocator(home: home)).snapshot(repos: repos, now: Date(), projectRoots: projectFolders)
        } : nil
        return RunningScanner(snapshot: { ProcessSnapshotReader().read() }, docker: docker,
                              transcripts: ClaudeTranscriptMatcher(projectsDir: home + "/.claude/projects"),
                              desktopSessions: ClaudeDesktopSessionIndex.shared(home: home),
                              mcpConfig: MCPConfigReader.shared(home: home),
                              settings: settings, context: context)
    }

    /// One pass. The snapshot is recorded in the ledger before classifying, so CPU progress is
    /// measured against the earlier snapshots only.
    func scan(ledger: ActivityLedger = ActivityLedger(), now: Date? = nil) -> Result {
        let snap = snapshot()
        let recorded = ledger.recording(snap)
        let rows = RunningClassifier.classify(snap, ledger: recorded, transcripts: transcripts, settings: settings,
                                              context: context, now: now)
        let named = MCPSources.annotate(SessionLinks.annotate(rows, desktop: desktopSessions), config: mcpConfig,
                                        projectFolders: context.agentFolders)
        var items = named.map { Self.item($0, repoRoot: repoRoot) }
        let state = docker?()
        var problem: String?
        switch state {
        case .running(let stacks)?: items += stacks.map(Self.item)
        case .noAnswer?: problem = L("Docker did not answer")
        case .notRunning?, nil: break
        }
        return Result(items: items, problem: problem, docker: state, ledger: recorded,
                      heavy: snap.processes.isEmpty ? nil : HeavyMemory.find(snap, items: rows, threshold: heavyMemory))
    }

    /// A process row as an item: RSS stands in for the size; sleep blockers have none.
    static func item(_ r: RunningItem, repoRoot: (String) -> String? = RepoIndex.repoRoot) -> CleanItem {
        var i = CleanItem(id: "process:" + r.id, category: .processes, title: r.sessionName ?? r.title, path: r.cwd ?? "",
                          repoPath: r.cwd.flatMap(repoRoot), safety: r.safety, reason: r.reason.text,
                          bytes: r.group == .sleepBlocker ? nil : r.rssBytes, lastUsed: nil,
                          action: r.canStop && r.group != .sleepBlocker
                              ? .processTerminate(pid: r.identity.pid, start: r.identity.start, scope: r.groupScope ? .group : .process)
                              : nil)
        i.process = r
        return i
    }

    /// A Docker stack as an item. Its size is unknown (containers do not report memory here).
    static func item(_ s: DockerStack) -> CleanItem {
        var i = CleanItem(id: s.project.id, category: .processes, title: s.project.name,
                          path: s.workingDir ?? s.repoPath ?? "", repoPath: s.repoPath, safety: s.safety,
                          reason: s.reason.text, bytes: nil, lastUsed: nil,
                          action: s.socket.map { .dockerStop(ids: s.containerIDs, socket: $0) })
        i.docker = DockerStackInfo(s)
        return i
    }
}
