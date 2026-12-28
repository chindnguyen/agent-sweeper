import Foundation

// MARK: - Cleaning from the command line
//
// The `agent-sweeper` command is mostly run by coding agents, with nobody looking at the list on
// screen. So it may touch less than the app, and has checks of its own. The Executor applies them
// (`Trigger.cli`), whatever the command itself did before.

enum CLICleanSelector {
    /// What a command-line run may do: a category and the one kind of action allowed in it. Simulators,
    /// agent data, the user's files and running processes are never cleaned from there.
    static let actions: [Category: Set<CleanAction.Kind>] = [
        .caches: [.delete],
        .build: [.delete],
        .sessions: [.trash],
        .worktrees: [.gitWorktreeRemove, .gitWorktreePrune],
    ]

    /// Why an item may not be cleaned from the command line, or nil when it may.
    static func refusal(_ item: CleanItem, categories: Set<Category>) -> String? {
        guard let action = item.action else { return L("No action") }
        guard let allowed = actions[item.category], allowed.contains(action.kind) else {
            return L("Never cleaned from the command line")
        }
        guard categories.contains(item.category) else { return L("Category not chosen for this run") }
        guard item.safety == .safe else { return L("Only safe items are cleaned from the command line") }
        return nil
    }

    /// The folders an action removes (for a worktree: not its repo, which is often in use and stays).
    static func touched(_ action: CleanAction) -> [String] {
        switch action {
        case .gitWorktreeRemove(_, let path, _), .gitWorktreePrune(_, let path): return [path]
        default: return action.paths
        }
    }

    /// The folders nothing may be using when an item is cleaned. For build data also the folder itself: a
    /// build names that one, and only parts of it may be on the list.
    static func mustBeUnused(_ item: CleanItem, _ action: CleanAction) -> [String] {
        let paths = touched(action)
        return item.category == .build && !paths.contains(item.path) ? paths + [item.path] : paths
    }

    static func select(_ items: [CleanItem], categories: Set<Category>) -> [CleanItem] {
        items.filter { refusal($0, categories: categories) == nil }
    }
}

/// Is anything running from, in or on these paths right now?
protocol InUseChecking {
    /// Why the paths must be left alone, or nil when nothing uses them. Not knowing counts as in use.
    func reason(for paths: [String]) -> String?
    /// The same, not counting what only uses the folders in `except`, which lie inside the paths.
    func reason(for paths: [String], except: [String]) -> String?
    /// The same answers from one read, for a long list.
    func snapshot() -> InUseChecking
}

extension InUseChecking {
    func snapshot() -> InUseChecking { self }
    /// Without a way to tell them apart, everything counts.
    func reason(for paths: [String], except: [String]) -> String? { reason(for: paths) }
}

/// Reads every process: a command line that names the path (an MCP server started by `npx` runs from
/// its cache folder), a program file inside it, or a working folder inside it (a shell or an agent in a
/// worktree). Processes this one started do not count: a scan runs `git` in every worktree. Letter case is
/// ignored, as the disk does: a process reports its folder as it is on disk, git as it was typed.
struct ProcessInUseChecker: InUseChecking {
    var runner: CommandRunning = ProcessRunner(timeout: 10)
    var details: ProcessDetailsReading = DarwinProcessDetails()
    var selfPID: Int32 = getpid()

    func reason(for paths: [String]) -> String? { reason(for: paths, except: []) }
    func reason(for paths: [String], except: [String]) -> String? { snapshot().reason(for: paths, except: except) }

    func snapshot() -> InUseChecking {
        let table = ProcessTable.read(runner: runner)
        let entries = table.entries
        // Our own row and working folder are always readable: without them this read is not to be trusted.
        guard entries[selfPID] != nil, details.workingDirectory(selfPID) != nil else {
            return Snapshot(rows: nil, table: table)
        }
        let others = entries.values.filter { $0.pid == selfPID || !table.isDescendant($0.pid, of: [selfPID]) }
        return Snapshot(rows: others.sorted { $0.pid < $1.pid }.map { e in
            // Our own command line holds no paths; our working folder counts: the caller's shell is in it.
            Row(pid: e.pid, args: e.pid == selfPID ? "" : e.args.lowercased(),
                folders: [details.workingDirectory(e.pid), details.executablePath(e.pid)].compactMap { $0 }
                    .flatMap { [$0, FS.resolvedOrSelf($0)] }.map { $0.lowercased() })
        }, table: table)
    }

    /// What to call a process (first of `chain`, then its ancestors) in "In use by …": an agent by its own
    /// name, also through the helper it is wrapped in (Claude Desktop's `disclaimer`); anything an agent
    /// started with that agent, "uv (Claude Code)"; the rest by its program.
    static func name(_ chain: [ProcessEntry]) -> String {
        // By the program it runs, never by another word on its command line (`vim claude`).
        func agent(_ e: ProcessEntry) -> String? {
            if let cli = RunningClassifier.agentCLI(e.args) { return cli }
            let program = e.args.range(of: " -").map { String(e.args[..<$0.lowerBound]) } ?? e.args
            return program.hasPrefix("/") ? RunningClassifier.agentApp(program) : nil
        }
        guard let own = chain.first else { return "?" }
        if let a = agent(own) { return a }
        // A login shell calls itself "-zsh".
        let program = String(ProcessTable.executableName(own.args).drop { $0 == "-" })
        return chain.dropFirst().lazy.compactMap(agent).first.map { "\(program) (\($0))" } ?? program
    }

    /// `folders`: its working folder and its program file. Paths and command line in lowercase.
    struct Row { var pid: Int32; var args: String; var folders: [String] }

    struct Snapshot: InUseChecking {
        /// nil = the processes could not be read.
        var rows: [Row]?
        var table: ProcessTable

        func reason(for paths: [String]) -> String? { reason(for: paths, except: []) }

        func reason(for paths: [String], except: [String]) -> String? {
            guard let rows else { return L("Could not check what is running") }
            func spellings(_ list: [String]) -> [String] {
                Set(list.flatMap { [$0, FS.resolvedOrSelf($0)] }).map { WalkCache.normalize($0).lowercased() }
            }
            let wanted = spellings(paths), other = spellings(except)
            let user = rows.first { r in
                wanted.contains { p in ProcessInUseChecker.names(p, in: r.args, except: other)
                    || r.folders.contains { f in WalkCache.within(f, p) && !other.contains { WalkCache.within(f, $0) } } }
            }
            return user.map { L("In use by \(ProcessInUseChecker.name(table.chain(from: $0.pid)))") }
        }
    }

    /// The command line contains the path itself or something below it, not just a longer name
    /// (`/a/app` is not in `/a/app-2/x`), and not something in `except`.
    static func names(_ path: String, in args: String, except: [String] = []) -> Bool {
        var from = args.startIndex
        while let r = args.range(of: path, options: .literal, range: from..<args.endIndex) {
            func ends(_ i: String.Index) -> Bool {
                guard i < args.endIndex else { return true }
                let next = args[i]
                return !(next.isLetter || next.isNumber || "-_.+@".contains(next))
            }
            let excepted = except.contains { e in
                guard let m = args.range(of: e, options: [.literal, .anchored], range: r.lowerBound..<args.endIndex) else { return false }
                return ends(m.upperBound)
            }
            if ends(r.upperBound), !excepted { return true }
            from = r.upperBound
        }
        return false
    }
}
