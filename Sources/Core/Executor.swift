import Foundation

// MARK: - Re-check (SPEC §4.1)

enum RecheckResult {
    /// The item is no longer there (folder gone, git no longer lists the worktree…).
    case gone
    /// The item as it is right now.
    case current(CleanItem)
    /// No way to re-verify this item; the Executor refuses to act.
    case unverifiable(String)
}

protocol Rechecking {
    func recheck(_ item: CleanItem) -> RecheckResult
}

/// Re-scans one item right before the Executor acts on it.
///
/// Worktrees are re-inspected with git. Trash/delete items get a generic check (still there, newest
/// mtime down to depth 3) that keeps the scan-time safety; category scanners register a precise
/// re-check in `custom` (`installRechecks`). An item with no way to re-check it is unverifiable → refused.
final class DefaultRechecker: Rechecking {
    var idleDays: Int
    var mergedIdleDays: Int?
    var inspector: WorktreeInspector
    var custom: [Category: (CleanItem) -> RecheckResult] = [:]

    init(idleDays: Int, mergedIdleDays: Int? = nil, runner: CommandRunning = ProcessRunner()) {
        self.idleDays = idleDays
        self.mergedIdleDays = mergedIdleDays
        inspector = WorktreeInspector(runner: runner)
    }

    func recheck(_ item: CleanItem) -> RecheckResult {
        if let c = custom[item.category] { return c(item) }
        guard let action = item.action else { return .unverifiable(L("No action")) }
        switch action {
        case .gitWorktreeRemove(let repo, let path, _), .gitWorktreePrune(let repo, let path):
            guard let info = inspector.inspectOne(repo: repo, path: path) else { return .gone }
            return .current(info.cleanItem(idleDays: idleDays, mergedIdleDays: mergedIdleDays))
        case .trash(let paths), .delete(let paths):
            let present = paths.filter(FS.exists)
            guard !present.isEmpty else { return .gone }
            var cur = item
            cur.lastUsed = present.compactMap { FS.newestMtime($0, maxDepth: 3) }.max()
            return .current(cur)
        case .simctlDelete, .simctlShutdown, .simctlErase:
            return .unverifiable(L("No simulator re-check available"))
        case .processTerminate, .processKill, .dockerStop:
            return .unverifiable(L("Processes are re-checked on their own path"))
        }
    }
}

// MARK: - File operations

protocol FileOperating {
    /// Moves to the Trash; returns where it ended up.
    func trash(_ path: String) throws -> String?
    func remove(_ path: String) throws
    /// Removes a directory only if it is empty (`rmdir`): never anything inside it.
    func removeEmptyDirectory(_ path: String) throws
}

struct SystemFileOps: FileOperating {
    func trash(_ path: String) throws -> String? {
        var out: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
        return (out as URL?)?.path
    }

    /// `removeItem` deletes a symlink itself, never its target, and does not follow links inside folders.
    /// A tree with read-only folders (the Go module cache) is made writable, inside `path` only, and
    /// removed again.
    func remove(_ path: String) throws {
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            guard FS.makeFoldersWritable(path) > 0 else { throw error }
            try FileManager.default.removeItem(atPath: path)
        }
    }

    func removeEmptyDirectory(_ path: String) throws {
        guard Darwin.rmdir(path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSFilePathErrorKey: path,
                                     NSLocalizedDescriptionKey: String(cString: strerror(errno))])
        }
    }
}

// MARK: - Executor

struct ExecutionOutcome {
    var item: CleanItem
    var result: ExecutionResult
    var reason: String
    /// Where trashed paths ended up (for `trash`).
    var trashedTo: [String] = []
    /// Dev build dry run: the action was only recorded.
    var dryRun = false
}

struct ExecutorPolicy {
    var home: String = NSHomeDirectory()
    var projectFolders: [String] = []
    /// Categories the user enabled for auto clean (SPEC §9), `AppSettings.effectiveAutoCleanCategories`:
    /// `.screenshots` only while `screenshots.autoTrash` is on. Sessions, agent data and installers are
    /// always excluded.
    var autoCleanCategories: Set<Category> = [.caches, .build]
    /// Also `git branch -d` the branch of a removed worktree.
    var deleteMergedBranches: Bool = false
    /// Categories a command-line run was asked to clean. Empty = a `.cli` run touches nothing.
    var cliCategories: Set<Category> = []
    /// SPEC §4.8: folders of the enabled "Your files" categories (~/Downloads; the screenshot location
    /// and ~/Desktop). Only regular files directly inside them can be trashed for those categories.
    var fileFolders: [Category: [String]] = [:]
    /// SPEC §4.2: the user's temporary folder; only Xcode's export folders directly in it can be deleted.
    var userTempDir: String?
}

/// The only place that changes anything on disk. Enforces SPEC §4:
/// 1. re-check right before acting; 2. path allowlist; 3. never follow symlinks; 4. never as root,
/// no shell `rm`; 5. git env (via Shell); 6. every outcome goes to history; 7. auto = `delete` on
/// `safe` items of enabled categories only (and `trash` of safe screenshots with their own switch);
/// 8. command line = what `CLICleanSelector` allows, and nothing a running process uses;
/// 9. a worktree or a cache a running process uses is never removed, whoever asks.
final class Executor {
    let policy: ExecutorPolicy
    let allowlist: PathAllowlist
    let rechecker: Rechecking
    let runningApps: RunningAppsChecking
    let history: HistoryStore?
    let runner: CommandRunning
    let fileOps: FileOperating
    let isRoot: () -> Bool
    let environment: AppEnvironment
    let gate: AppEnvironment.ActionGate
    /// SPEC §15.3: signals (a recorder in a dry run), the re-check of a process, and Docker.
    let signaler: ProcessSignaling
    let processes: ProcessRechecking?
    let docker: DockerControlling?
    /// Worktree removals, caches and command-line runs: what is in use right now. nil = those are refused.
    let inUse: InUseChecking?
    /// Command-line runs: a last look at the item right before acting; a reason skips it.
    let lastCheck: ((CleanItem) -> String?)?
    /// How long `processTerminate` waits for the process to end before "Still running".
    let stopWait: TimeInterval

    /// - Parameter environment: decides dry run vs real actions (dev build). In a dry run the
    ///   `runner` and `fileOps` passed in are replaced by recorders, so nothing can reach the disk,
    ///   git or simctl whatever the caller injected.
    init(policy: ExecutorPolicy,
         rechecker: Rechecking,
         runningApps: RunningAppsChecking = SystemRunningApps(),
         history: HistoryStore? = AppEnvironment.current.historyStore,
         runner: CommandRunning = ProcessRunner(),
         fileOps: FileOperating = SystemFileOps(),
         isRoot: @escaping () -> Bool = { geteuid() == 0 || getuid() == 0 },
         environment: AppEnvironment = .current,
         signaler: ProcessSignaling = SystemSignaler(),
         processes: ProcessRechecking? = nil,
         docker: DockerControlling? = nil,
         inUse: InUseChecking? = ProcessInUseChecker(),
         lastCheck: ((CleanItem) -> String?)? = nil,
         stopWait: TimeInterval = 10) {
        self.environment = environment
        self.processes = processes
        self.docker = docker
        self.inUse = inUse
        self.lastCheck = lastCheck
        self.stopWait = stopWait
        self.gate = environment.actionGate
        var policy = policy
        if case .confined(let home) = gate {
            // Real actions in the dev build: only inside the fake HOME, no project folders or /tmp.
            policy.home = home
            policy.projectFolders = []
            policy.userTempDir = nil
            let root = FS.resolvedOrSelf(home)
            policy.fileFolders = policy.fileFolders.mapValues { $0.filter { FS.resolvedOrSelf($0).hasPrefix(root + "/") } }
        }
        self.policy = policy
        self.allowlist = PathAllowlist(home: policy.home, projectFolders: policy.projectFolders,
                                       allowTmp: !gate.isConfined,
                                       fileFolders: policy.fileFolders.values.flatMap { $0 },
                                       userTemp: policy.userTempDir)
        self.rechecker = rechecker
        self.runningApps = runningApps
        self.history = history
        if gate.isDryRun {
            self.runner = DryRunCommandRunner()
            self.fileOps = DryRunFileOps()
            self.signaler = DryRunSignaler()
        } else {
            self.runner = runner
            self.fileOps = fileOps
            self.signaler = signaler
        }
        self.isRoot = isRoot
    }

    /// Runs the items one by one, never in parallel. Every item yields exactly one outcome and one history line.
    /// `skipAll`: touch nothing and skip every item with that reason (still one history line each).
    /// `stop`: asked before each item; once it gives a reason, that item and the rest are skipped with it.
    /// `progress`: told about each item before it runs (outcome nil) and after (its outcome), on the
    /// caller's thread; it only observes, it cannot change or stop the run.
    func execute(_ items: [CleanItem], trigger: Trigger, skipAll: String? = nil, stop: (() -> String?)? = nil,
                 progress: ((_ index: Int, _ item: CleanItem, _ outcome: ExecutionOutcome?) -> Void)? = nil) -> [ExecutionOutcome] {
        var prunedRepos = Set<String>()
        // `git worktree prune` takes every missing worktree of a repo: from the command line, only when
        // all of them are in this run.
        let prunable: Set<String>? = trigger == .cli ? Set(items.compactMap { item -> String? in
            if case .gitWorktreePrune(_, let path)? = item.action { return FS.resolvedOrSelf(path) } else { return nil }
        }) : nil
        return items.enumerated().map { index, item in
            progress?(index, item, nil)
            // Gone with the first prune of its repo: say so, even when the run is stopped.
            var alreadyPruned = false
            if case .gitWorktreePrune(let repo, _)? = item.action { alreadyPruned = prunedRepos.contains(FS.resolvedOrSelf(repo)) }
            var outcome = (skipAll ?? (alreadyPruned ? nil : stop?())).map { skip(item, $0) } ?? run(item, trigger: trigger, prunable: prunable, prunedRepos: &prunedRepos)
            if gate.isDryRun {
                outcome.dryRun = true
                if outcome.result == .done { outcome.reason = L("Dry run: \(outcome.reason)") }
            }
            // A stopped process: its pid and masked command, and the RSS read at the re-check (§4.20).
            history?.append(HistoryEntry(date: Date(), category: item.category, path: Self.historyPath(item),
                                         action: item.action?.kind, bytes: outcome.item.bytes, result: outcome.result,
                                         reason: outcome.reason, trigger: trigger,
                                         dryRun: outcome.dryRun ? true : nil))
            progress?(index, item, outcome)
            return outcome
        }
    }

    private func skip(_ item: CleanItem, _ reason: String) -> ExecutionOutcome {
        ExecutionOutcome(item: item, result: .skipped, reason: reason)
    }

    private func run(_ item: CleanItem, trigger: Trigger, prunable: Set<String>?, prunedRepos: inout Set<String>) -> ExecutionOutcome {
        // §4.4 never as root
        if isRoot() { return skip(item, L("Refusing to run as root")) }
        guard let action = item.action else { return skip(item, L("No action")) }
        // From the command line: a short list of categories and actions, safe items only.
        if trigger == .cli, let why = CLICleanSelector.refusal(item, categories: policy.cliCategories) { return skip(item, why) }
        // Shutting a simulator down deletes nothing, so it is allowed on kept (Booted) rows; it has its
        // own, stricter path.
        if case .simctlShutdown(let udid) = action { return runShutdown(item, udid: udid, trigger: trigger) }
        // Erasing keeps the device, and it is what a kept Xcode default device offers: own path too.
        if case .simctlErase(let udid) = action { return runErase(item, udid: udid, trigger: trigger) }
        guard item.safety.isSelectable else { return skip(item, L("Item is kept")) }
        // SPEC §15.3: stopping what runs has its own path (invariants 14–21); nothing on disk changes.
        if action.isRunningAction || item.category.isRunning { return runStop(item, action, trigger: trigger) }

        // §4.8 the user's files: trash only, a regular file directly in its folder. Never automatic,
        // except safe screenshots when their own switch put `.screenshots` in the auto policy (§9).
        if item.category.isUserFiles {
            if trigger == .cli || (trigger == .auto && item.category != .screenshots) {
                return skip(item, L("Your files are never cleaned automatically"))
            }
            if let why = userFileCheck(item, action) { return skip(item, why) }
        }

        // §4.7 auto clean: delete on safe items of enabled categories only
        if trigger == .auto {
            guard environment.autoCleanAllowed else {
                return skip(item, L("Auto clean is off in the dev build"))
            }
            // `delete` on safe items; worktree removal / simulator deletion only in a category the
            // user enabled separately (with its own confirmation). Never sessions or agent data.
            if let why = AutoCleanSelector.refusal(item, categories: policy.autoCleanCategories) {
                return skip(item, why)
            }
        }

        // §4.2 allowlist + §4.3 symlinks (static checks, before touching anything)
        if let why = staticCheck(action) { return skip(item, why) }

        // One prune per repo per run.
        if case .gitWorktreePrune(let repo, _) = action, prunedRepos.contains(FS.resolvedOrSelf(repo)) {
            return ExecutionOutcome(item: item, result: .done, reason: L("Pruned with its repo"))
        }

        // §4.1 re-check
        switch rechecker.recheck(item) {
        case .gone:
            return skip(item, L("No longer exists"))
        case .unverifiable(let why):
            return skip(item, why)
        case .current(let cur):
            if let why = changedReason(scanned: item, current: cur, trigger: trigger) { return skip(item, why) }
            if let app = runningApps.firstRunning(Array(Set(item.ownerBundleIDs + cur.ownerBundleIDs)).sorted()) {
                return skip(item, L("\(KnownApp.named(bundleID: app)) is open"))
            }
        }

        // Paths may have changed type since the static check (e.g. folder swapped for a symlink).
        if let why = staticCheck(action) { return skip(item, why) }
        if item.category.isUserFiles, let why = userFileCheck(item, action) { return skip(item, why) }

        // Last, on processes read now: a session may have started in the worktree since the scan, or an MCP
        // server from its `npx` folder.
        if trigger == .cli || item.category == .caches
            || (item.category == .worktrees && action.kind != .gitWorktreePrune) {
            guard let inUse else { return skip(item, L("Could not check what is running")) }
            if let why = inUse.reason(for: CLICleanSelector.mustBeUnused(item, action)) { return skip(item, why) }
        }
        if trigger == .cli, let why = lastCheck?(item) { return skip(item, why) }

        return perform(item, action, trigger: trigger, prunable: prunable, prunedRepos: &prunedRepos)
    }

    /// `simctl shutdown <udid>`: manual only, one simulator by UDID (never `all`), re-checked as still
    /// Booted right before. The tools using it are not killed; simctl stops the device and its apps.
    private func runShutdown(_ item: CleanItem, udid: String, trigger: Trigger) -> ExecutionOutcome {
        if trigger != .manual { return skip(item, L("Auto clean never shuts down simulators")) }
        guard item.category == .simulators, UUID(uuidString: udid) != nil, udid.caseInsensitiveCompare(item.id) == .orderedSame else {
            return skip(item, L("Invalid simulator UDID"))
        }
        // Simulators are shared machine-wide; a fake HOME does not isolate them.
        if gate.isConfined { return skip(item, L("The dev build never shuts down simulators")) }
        switch rechecker.recheck(item) {
        case .gone: return skip(item, L("No longer exists"))
        case .unverifiable(let why): return skip(item, why)
        case .current(let cur):
            guard cur.simulator?.booted == true else { return skip(item, L("Already shut down")) }
        }
        let r = Shell.simctl(["shutdown", udid], runner: runner)
        guard r.code == 0 else {
            return ExecutionOutcome(item: item, result: .failed, reason: r.err.isEmpty ? "simctl shutdown: exit \(r.code)" : r.err)
        }
        return ExecutionOutcome(item: item, result: .done, reason: L("Simulator shut down"))
    }

    /// `simctl erase <udid>`: manual only, one simulator by UDID, re-checked right before as still
    /// listed, not running, with its runtime available and not used since the scan. Deletes the apps
    /// and data inside it; the device itself stays.
    private func runErase(_ item: CleanItem, udid: String, trigger: Trigger) -> ExecutionOutcome {
        if trigger != .manual { return skip(item, L("Auto clean never erases simulators")) }
        guard item.category == .simulators, UUID(uuidString: udid) != nil, udid.caseInsensitiveCompare(item.id) == .orderedSame else {
            return skip(item, L("Invalid simulator UDID"))
        }
        // Simulators are shared machine-wide; a fake HOME does not isolate them.
        if gate.isConfined { return skip(item, L("The dev build never erases simulators")) }
        switch rechecker.recheck(item) {
        case .gone: return skip(item, L("No longer exists"))
        case .unverifiable(let why): return skip(item, why)
        case .current(let cur):
            guard let u = cur.simulator else { return skip(item, L("No simulator re-check available")) }
            if u.booted || (u.state != nil && u.state != "Shutdown") { return skip(item, L("Running now; shut it down first")) }
            if u.isAvailable == false { return skip(item, L("Runtime not available right now")) }
            // An app installed since the scan: someone is using it, and the sheet did not list it.
            if let now = cur.lastUsed, item.lastUsed.map({ now.timeIntervalSince($0) > 1 }) ?? true {
                return skip(item, L("Modified since the scan"))
            }
        }
        let r = Shell.simctl(["erase", udid], runner: runner)
        guard r.code == 0 else {
            return ExecutionOutcome(item: item, result: .failed, reason: r.err.isEmpty ? "simctl erase: exit \(r.code)" : r.err)
        }
        return ExecutionOutcome(item: item, result: .done, reason: L("Simulator erased"))
    }

    /// Returns why the item must be skipped, or nil if it is still what was scanned.
    private func changedReason(scanned: CleanItem, current: CleanItem, trigger: Trigger) -> String? {
        if current.action?.kind != scanned.action?.kind || !current.safety.isSelectable {
            return L("State changed since the scan: \(current.reason)")
        }
        // Build data in a checkout stands next to the user's files: never act on an old list of what to delete.
        // Codex sessions: another one may have aged in, or one may be needed again.
        if [.build, .sessions].contains(scanned.category), current.action?.paths != scanned.action?.paths { return L("Modified since the scan") }
        if trigger != .manual, current.safety != .safe {
            return L("No longer safe")
        }
        // Picked as safe, now something to look at first (a `.env` only this worktree has).
        if scanned.safety == .safe, current.safety != .safe { return L("State changed since the scan: \(current.reason)") }
        // What its reason names was agreed to, nothing else.
        if scanned.category == .worktrees, current.safety == .review, current.reason != scanned.reason {
            return L("State changed since the scan: \(current.reason)")
        }
        if let now = current.lastUsed {
            guard let then = scanned.lastUsed else {
                return L("Modified since the scan")
            }
            if now.timeIntervalSince(then) > 1 { return L("Modified since the scan") }
        }
        return nil
    }

    /// SPEC §4.8: one path, the item's own, a regular file (not a link or folder) directly inside a
    /// folder of its category.
    private func userFileCheck(_ item: CleanItem, _ action: CleanAction) -> String? {
        guard case .trash(let paths) = action, paths == [item.path] else {
            return L("Your files only go to the Trash")
        }
        guard FS.kind(item.path) == .file else { return L("Not a regular file") }
        guard let c = FS.canonical(item.path) else { return L("Cannot resolve the parent folder") }
        let parent = (c as NSString).deletingLastPathComponent
        let folders = (policy.fileFolders[item.category] ?? []).map(FS.resolvedOrSelf)
        guard folders.contains(parent) else { return L("Not directly in a scanned folder") }
        return nil
    }

    private func staticCheck(_ action: CleanAction) -> String? {
        if let why = allowlist.refusal(action) { return why }
        if gate.isConfined {
            // Simulators are shared machine-wide; a fake HOME does not isolate them.
            if case .simctlDelete = action { return L("The dev build never deletes simulators") }
        }
        switch action {
        case .trash(let paths):
            if paths.contains(where: FS.isSymlink) {
                return L("Is a symlink; only caches may remove a link")
            }
        case .delete:
            break   // removeItem deletes the link itself, never its target
        case .gitWorktreeRemove(let repo, let path, let branch):
            if FS.isSymlink(path) { return L("Worktree path is a symlink") }
            if FS.resolvedOrSelf(path) == FS.resolvedOrSelf(repo) {
                return L("Refusing to remove the main checkout")
            }
            if let b = branch, b.hasPrefix("-") { return L("Invalid branch name") }
        case .gitWorktreePrune:
            break
        case .simctlDelete(let udid), .simctlShutdown(let udid), .simctlErase(let udid):
            if UUID(uuidString: udid) == nil { return L("Invalid simulator UDID") }
        case .processTerminate, .processKill, .dockerStop:
            break   // no path: `runStop` does its own checks
        }
        return nil
    }

    /// Name of another unlocked worktree of `repo` that `git worktree prune` would remove but that we
    /// would not prune on its own; nil when pruning only touches safe entries. With `listed` (resolved
    /// paths), an entry that is not in it stops the prune too. No list from git stops it as well.
    static func unsafePruneSibling(repo: String, except path: String, listed: Set<String>? = nil, runner: CommandRunning) -> String? {
        let inspector = WorktreeInspector(runner: runner)
        let target = FS.resolvedOrSelf(path)
        guard let worktrees = inspector.readWorktrees(repo: repo) else { return (repo as NSString).lastPathComponent }
        for raw in worktrees
        where !raw.locked && raw.path != path && FS.resolvedOrSelf(raw.path) != target {
            let presence = WorktreeInspector.presence(raw.path)
            guard raw.prunable || presence != .present else { continue }
            if let listed, !listed.contains(FS.resolvedOrSelf(raw.path)) { return (raw.path as NSString).lastPathComponent }
            let info = inspector.inspect(repo: repo, raw: raw, main: "", now: Date().timeIntervalSince1970)
            if info.cleanItem(idleDays: 1).safety != .safe { return info.name }
        }
        return nil
    }

    /// First entry `git worktree prune` says it would remove that is not in `listed` (resolved paths).
    /// Asked of git itself: `git worktree list` leaves out entries whose `gitdir` file is damaged, and
    /// prune removes those too. Not knowing counts as unlisted.
    static func unlistedPrune(repo: String, listed: Set<String>, runner: CommandRunning) -> String? {
        let dry = Shell.git(["worktree", "prune", "-n", "-v"], in: repo, runner: runner)
        let common = Shell.git(["rev-parse", "--git-common-dir"], in: repo, runner: runner)
        guard dry.code == 0, common.code == 0, !common.out.isEmpty else { return (repo as NSString).lastPathComponent }
        let gitDir = FS.resolvedOrSelf(common.out.hasPrefix("/") ? common.out : repo + "/" + common.out)
        // "Removing worktrees/<id>: <why>", in git's language, on stdout or stderr by version.
        for line in Shell.lines(dry.out) + Shell.lines(dry.err) {
            guard let start = line.range(of: "worktrees/") else { return line }
            let rest = line[start.upperBound...]
            guard let end = rest.range(of: ": ") else { return line }
            let id = String(rest[..<end.lowerBound])
            guard let file = try? String(contentsOfFile: gitDir + "/worktrees/" + id + "/gitdir", encoding: .utf8) else { return id }
            var dotGit = file.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !dotGit.isEmpty else { return id }
            // `worktree.useRelativePaths`: relative to the entry's own folder.
            if !dotGit.hasPrefix("/") { dotGit = ((gitDir + "/worktrees/" + id + "/" + dotGit) as NSString).standardizingPath }
            guard listed.contains(FS.resolvedOrSelf((dotGit as NSString).deletingLastPathComponent)) else { return id }
        }
        return nil
    }

    /// Folders of a worktree that may hold only agent files: every parent folder of a noise file, the
    /// folders agents write into (`.claude`), and every untracked folder git lists that is not the
    /// user's (relative paths). Only those left empty are ever removed.
    static func agentNoiseFolders(untracked: [String], real: [String], noise: [String]) -> [String] {
        var rels: Set<String> = []
        for f in noise + Array(WorktreeInspector.agentNoise) {
            var parts = f.split(separator: "/").dropLast()
            while !parts.isEmpty { rels.insert(parts.joined(separator: "/")); parts = parts.dropLast() }
        }
        for u in untracked where u.hasSuffix("/") && !real.contains(u) { rels.insert(String(u.dropLast())) }
        return rels.filter { !$0.isEmpty && !$0.split(separator: "/").contains("..") && !real.contains($0 + "/") }.sorted()
    }

    /// Those folders that exist inside the worktree, with the folders below them (no symlinks, at most
    /// 50 each), deepest first (absolute paths).
    static func agentNoiseFolderTree(_ rels: [String], in wt: String) -> [String] {
        var dirs: Set<String> = []
        for rel in rels {
            let top = wt + "/" + rel
            guard FS.kind(top) == .directory else { continue }
            dirs.insert(top)
            guard let e = FileManager.default.enumerator(atPath: top) else { continue }
            var n = 0
            while let f = e.nextObject() as? String, n < 50 {
                let p = top + "/" + f
                if FS.kind(p) == .directory { dirs.insert(p); n += 1 }
            }
        }
        return dirs.sorted { ($0.split(separator: "/").count, $0) > ($1.split(separator: "/").count, $1) }
    }

    private func perform(_ item: CleanItem, _ action: CleanAction, trigger: Trigger, prunable: Set<String>?,
                         prunedRepos: inout Set<String>) -> ExecutionOutcome {
        func fail(_ why: String) -> ExecutionOutcome { ExecutionOutcome(item: item, result: .failed, reason: why) }
        func done(_ why: String) -> ExecutionOutcome { ExecutionOutcome(item: item, result: .done, reason: why) }

        switch action {
        case .trash(let paths):
            var moved: [String] = []
            for p in paths where FS.exists(p) {
                do { if let to = try fileOps.trash(p) { moved.append(to) } }
                catch { return ExecutionOutcome(item: item, result: .failed, reason: error.localizedDescription, trashedTo: moved) }
            }
            return ExecutionOutcome(item: item, result: .done, reason: L("Moved to Trash"), trashedTo: moved)

        case .delete(let paths):
            for p in paths where FS.exists(p) {
                do { try fileOps.remove(p) } catch { return fail(error.localizedDescription) }
            }
            return done(L("Deleted"))

        case .gitWorktreeRemove(let repo, let path, let branch):
            // Agent settings (`.claude/settings.local.json`…) are the only untracked files git would
            // refuse over: removed first, after checking again that nothing else is untracked or changed.
            let st = WorktreeInspector.parseStatus(Shell.git(["status", "--porcelain=v1", "-z", "--untracked-files=normal"], in: path, runner: runner).out)
            let split = WorktreeInspector.splitAgentNoise(st.untracked, in: path)
            if st.changed.isEmpty, split.real.isEmpty {
                let root = (FS.realpath(path) ?? path) + "/"
                var removed: Set<String> = []
                for rel in split.noise {
                    let f = path + "/" + rel
                    guard FS.kind(f) == .file, (FS.realpath(f) ?? "").hasPrefix(root) else { continue }
                    do { try fileOps.remove(f); removed.insert(f) } catch { return fail(error.localizedDescription) }
                }
                // Folders left empty (`.claude/`) go too: with `core.untrackedCache` git still lists an
                // empty untracked folder, and `git worktree remove` refuses over it. Only empty folders,
                // deepest first, never the worktree itself.
                for dir in Self.agentNoiseFolderTree(Self.agentNoiseFolders(untracked: st.untracked, real: split.real,
                                                                               noise: split.noise), in: path) {
                    guard FS.kind(dir) == .directory, (FS.realpath(dir) ?? "").hasPrefix(root),
                          let entries = try? FileManager.default.contentsOfDirectory(atPath: dir),
                          entries.allSatisfy({ removed.contains(dir + "/" + $0) }) else { continue }
                    do { try fileOps.removeEmptyDirectory(dir); removed.insert(dir) }
                    catch { return fail(error.localizedDescription) }
                }
            }
            // Never --force: git refuses a worktree with changes or untracked files, and we do not retry.
            let r = Shell.git(["worktree", "remove", path], in: repo, runner: runner)
            guard r.code == 0 else { return fail(r.err.isEmpty ? "git worktree remove: exit \(r.code)" : r.err) }
            var msg = L("Worktree removed")
            // Never in an automatic run: deleting a branch is a separate, manual decision.
            if policy.deleteMergedBranches, trigger == .manual, let b = branch, !b.isEmpty {
                // -d (never -D): git refuses a branch that is not fully merged. But it accepts one that is only
                // on its own remote branch, which goes away after a squash merge: main must have its commits.
                let main = WorktreeInspector(runner: runner).mainRef(repo: repo)
                let inMain = Shell.git(["merge-base", "--is-ancestor", "refs/heads/" + b, main], in: repo, runner: runner).code == 0
                let deleted = inMain && Shell.git(["branch", "-d", b], in: repo, runner: runner).code == 0
                msg += deleted ? L("; deleted branch \(b)") : L("; kept branch \(b)")
            }
            return done(msg)

        case .gitWorktreePrune(let repo, let path):
            // `git worktree prune` acts on the whole repo: refuse when it would also take another
            // worktree we would not prune on its own (drive not connected, detached HEAD).
            if let other = Self.unsafePruneSibling(repo: repo, except: path, listed: prunable, runner: runner) {
                return ExecutionOutcome(item: item, result: .skipped,
                                        reason: trigger == .cli ? L("Pruning would also remove \(other), which is not in this run")
                                            : L("Pruning would also remove \(other), which is not safe to prune"))
            }
            // A dry run has no git to ask, and prunes nothing.
            if !gate.isDryRun, let prunable, let other = Self.unlistedPrune(repo: repo, listed: prunable, runner: runner) {
                return ExecutionOutcome(item: item, result: .skipped,
                                        reason: L("Pruning would also remove \(other), which is not in this run"))
            }
            let r = Shell.git(["worktree", "prune"], in: repo, runner: runner)
            guard r.code == 0 else { return fail(r.err.isEmpty ? "git worktree prune: exit \(r.code)" : r.err) }
            prunedRepos.insert(FS.resolvedOrSelf(repo))
            return done(L("Pruned"))

        case .simctlDelete(let udid):
            let r = Shell.simctl(["delete", udid], runner: runner)
            guard r.code == 0 else { return fail(r.err.isEmpty ? "simctl delete: exit \(r.code)" : r.err) }
            return done(L("Simulator deleted"))

        case .simctlShutdown:
            return fail(L("Shut down runs on its own path"))   // unreachable: run() routes it to runShutdown
        case .simctlErase:
            return fail(L("Erase runs on its own path"))   // unreachable: run() routes it to runErase
        case .processTerminate, .processKill, .dockerStop:
            return fail(L("Processes are stopped on their own path"))   // unreachable: run() routes them to runStop
        }
    }
}

// MARK: - Stopping what runs (SPEC §15.3, §4 invariants 14–21)

extension Executor {
    /// History path of an item: for a process, its pid and masked command (never the raw command
    /// line); for a Docker stack, its project; otherwise the item's path.
    static func historyPath(_ item: CleanItem) -> String {
        if let p = item.process { return "pid \(p.identity.pid) · \(p.command)" }
        if let d = item.docker { return "docker · \(d.project)" }
        return item.path
    }

    /// The stop path. Manual only, never in the dev build for real, re-checked right before, then
    /// signals through `kill`/`killpg` (no shell) or `docker stop` through the socket that listed it.
    fileprivate func runStop(_ item: CleanItem, _ action: CleanAction, trigger: Trigger) -> ExecutionOutcome {
        // Invariant 18: never automatic.
        if trigger != .manual { return skip(item, L("Running processes are never stopped automatically")) }
        guard item.category == .processes, action.isRunningAction else { return skip(item, L("Not a running process")) }
        // Invariant 21: processes are not under a fake HOME, so the dev build with real actions refuses.
        if gate.isConfined { return skip(item, L("The dev build never stops processes")) }
        switch action {
        case .dockerStop(let ids, let socket):
            return runDockerStop(item, ids: ids, socket: socket)
        case .processTerminate(let pid, let start, let scope):
            return runSignal(item, ProcessIdentity(pid: pid, start: start), scope: scope, signal: SIGTERM)
        case .processKill(let pid, let start, let scope):
            return runSignal(item, ProcessIdentity(pid: pid, start: start), scope: scope, signal: SIGKILL)
        default:
            return skip(item, L("Not a running process"))
        }
    }

    private func runSignal(_ item: CleanItem, _ identity: ProcessIdentity, scope: ProcessScope, signal sig: Int32) -> ExecutionOutcome {
        // What was listed: the action must name the listed process, which offered a stop.
        guard let listed = item.process, abs(listed.identity.start.timeIntervalSince(identity.start)) < 0.001,
              listed.identity.pid == identity.pid, item.id == "process:" + listed.id else {
            return skip(item, L("Invalid process"))
        }
        guard listed.canStop else { return skip(item, listed.hint ?? L("This process can't be stopped from here")) }
        if scope == .group, !listed.groupScope { return skip(item, L("Only a session's own process group can be stopped")) }
        // Invariant 15, before anything is read: never launchd, never ourselves.
        let selfPID = getpid()
        guard identity.pid > 1, identity.pid != selfPID else { return skip(item, L("This process can't be stopped from here")) }
        guard let processes else { return skip(item, L("No process re-check available")) }

        // Invariant 14: same pid, start time and command line, and still listed for a stop.
        let current: RunningProcess, found: RunningItem?, snap: ProcessSnapshot
        switch processes.recheck(identity) {
        case .gone: return skip(item, L("No longer running"))
        case .unverifiable(let why): return skip(item, why)
        case .current(let p, let r, let s): current = p; found = r; snap = s
        }
        guard current.maskedArgs == listed.command, let row = found, row.group == listed.group, row.command == listed.command else {
            return skip(item, L("Process changed since the scan"))
        }
        // Invariant 16: still listed for the same kind of reason, still offering a stop.
        guard row.isSelectable, row.safety.isSelectable, row.reason.kind == listed.reason.kind else {
            return skip(item, L("Process changed since the scan: \(row.reason.text)"))
        }
        // Invariant 15: the current user's own processes only; never ourselves or an ancestor, an
        // agent app's own process or a shell.
        guard current.uid == snap.uid, snap.uid == getuid(), current.uid != 0 else {
            return skip(item, L("Not one of your processes"))
        }
        if snap.chain(from: selfPID).contains(where: { $0.pid == identity.pid }) {
            return skip(item, L("This process can't be stopped from here"))
        }
        if RunningClassifier.agentApp(current.args) != nil || RunningClassifier.shells.contains(current.executableName) {
            return skip(item, L("This process can't be stopped from here"))
        }

        // Invariant 17: a group only when it is the session's own.
        var target = identity.pid
        if scope == .group {
            let pgid = current.pgid
            let parentGroup = snap.processes[current.ppid]?.pgid
            let ourGroups = Set(snap.chain(from: selfPID).map(\.pgid) + [getpgrp()])
            guard row.groupScope, pgid == listed.pgid, pgid > 1, parentGroup != pgid, !ourGroups.contains(pgid) else {
                return skip(item, L("Only a session's own process group can be stopped"))
            }
            target = pgid
        }

        // The re-check took seconds (ps, lsof…): the pid must still be this process, in this group,
        // at the moment of the signal.
        guard signaler.confirm(identity, pgid: current.pgid) else { return skip(item, L("Process changed since the scan")) }

        var done = item
        done.bytes = row.rssBytes   // RSS at stop time (invariant 20)
        let send = { (s: Int32) in scope == .group ? self.signaler.signalGroup(target, s) : self.signaler.signal(target, s) }
        let err = send(sig)
        if err == ESRCH { return skip(item, L("No longer running")) }
        guard err == 0 else {
            return ExecutionOutcome(item: done, result: .failed, reason: String(cString: strerror(err)))
        }
        // A stopped process (state T, e.g. waiting to read a terminal) keeps SIGTERM pending until it
        // is continued: continue the same checked target so the SIGTERM is delivered.
        if sig == SIGTERM, current.stat.hasPrefix("T") { _ = send(SIGCONT) }
        // Wait for it to end (every member of a group); a process that ignores SIGTERM is reported,
        // never killed without asking.
        let deadline = Date().addingTimeInterval(sig == SIGKILL ? min(stopWait, 2) : stopWait)
        while signaler.isRunning(identity) || (scope == .group && signaler.groupHasMembers(target)) {
            guard Date() < deadline else {
                return ExecutionOutcome(item: done, result: .failed, reason: L("Still running"))
            }
            usleep(100_000)
        }
        return ExecutionOutcome(item: done, result: .done, reason: L("Stopped"))
    }

    private func runDockerStop(_ item: CleanItem, ids: [String], socket: String) -> ExecutionOutcome {
        // Exactly the containers that were listed, through the socket that listed them.
        guard let info = item.docker, !ids.isEmpty, ids.allSatisfy(Shell.isContainerID),
              Set(ids) == Set(info.containerIDs), info.socket == socket else {
            return skip(item, L("Invalid Docker stack"))
        }
        guard let docker else { return skip(item, L("Docker cannot be checked")) }
        // Invariant 14: same container ids, still running.
        guard let running = docker.stillRunning(ids, socket: socket) else { return skip(item, L("Docker did not answer")) }
        let still = ids.filter(running.contains)
        guard !still.isEmpty else { return skip(item, L("Already stopped")) }
        let r = docker.stop(still, socket: socket, runner: runner)
        guard r.code == 0 else {
            return ExecutionOutcome(item: item, result: .failed, reason: r.err.isEmpty ? "docker stop: exit \(r.code)" : r.err)
        }
        return ExecutionOutcome(item: item, result: .done,
                                reason: still.count == 1 ? L("Stopped 1 container") : L("Stopped \(still.count) containers"))
    }
}
