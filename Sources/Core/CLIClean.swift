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

    static func select(_ items: [CleanItem], categories: Set<Category>) -> [CleanItem] {
        items.filter { refusal($0, categories: categories) == nil }
    }
}

/// Is anything running from, in or on these paths right now?
protocol InUseChecking {
    /// Why the paths must be left alone, or nil when nothing uses them. Not knowing counts as in use.
    func reason(for paths: [String]) -> String?
}

/// Reads every process: a command line that names the path (an MCP server started by `npx` runs from
/// its cache folder), a program file inside it, or a working folder inside it (a shell or an agent in a
/// worktree).
struct ProcessInUseChecker: InUseChecking {
    var runner: CommandRunning = ProcessRunner(timeout: 10)
    var details: ProcessDetailsReading = DarwinProcessDetails()
    var selfPID: Int32 = getpid()

    func reason(for paths: [String]) -> String? {
        let entries = ProcessTable.read(runner: runner).entries
        // Our own row and working folder are always readable: without them this read is not to be trusted.
        guard entries[selfPID] != nil, details.workingDirectory(selfPID) != nil else {
            return L("Could not check what is running")
        }
        let wanted = Set(paths.flatMap { [$0, FS.resolvedOrSelf($0)] }).map(WalkCache.normalize)
        for e in entries.values.sorted(by: { $0.pid < $1.pid }) {
            let named = e.pid != selfPID && wanted.contains { Self.names($0, in: e.args) }
            // The caller's own shell counts too: its folder must not vanish under it.
            let inside = [details.workingDirectory(e.pid), details.executablePath(e.pid)].compactMap { $0 }.contains { used in
                wanted.contains { WalkCache.within(used, $0) || WalkCache.within(FS.resolvedOrSelf(used), $0) }
            }
            if named || inside { return L("In use by \(ProcessTable.executableName(e.args))") }
        }
        return nil
    }

    /// The command line contains the path itself or something below it, not just a longer name
    /// (`/a/app` is not in `/a/app-2/x`).
    static func names(_ path: String, in args: String) -> Bool {
        var from = args.startIndex
        while let r = args.range(of: path, options: .literal, range: from..<args.endIndex) {
            guard r.upperBound < args.endIndex else { return true }
            let next = args[r.upperBound]
            if !(next.isLetter || next.isNumber || "-_.+@".contains(next)) { return true }
            from = r.upperBound
        }
        return false
    }
}
