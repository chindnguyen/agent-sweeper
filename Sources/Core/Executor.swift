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
        case .simctlDelete, .simctlShutdown:
            return .unverifiable(L("No simulator re-check available"))
        }
    }
}

// MARK: - File operations

protocol FileOperating {
    /// Moves to the Trash; returns where it ended up.
    func trash(_ path: String) throws -> String?
    func remove(_ path: String) throws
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
    /// SPEC §4.8: folders of the enabled "Your files" categories (~/Downloads; the screenshot location
    /// and ~/Desktop). Only regular files directly inside them can be trashed for those categories.
    var fileFolders: [Category: [String]] = [:]
}

/// The only place that changes anything on disk. Enforces SPEC §4:
/// 1. re-check right before acting; 2. path allowlist; 3. never follow symlinks; 4. never as root,
/// no shell `rm`; 5. git env (via Shell); 6. every outcome goes to history; 7. auto = `delete` on
/// `safe` items of enabled categories only (and `trash` of safe screenshots with their own switch).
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
         environment: AppEnvironment = .current) {
        self.environment = environment
        self.gate = environment.actionGate
        var policy = policy
        if case .confined(let home) = gate {
            // Real actions in the dev build: only inside the fake HOME, no project folders or /tmp.
            policy.home = home
            policy.projectFolders = []
            let root = FS.resolvedOrSelf(home)
            policy.fileFolders = policy.fileFolders.mapValues { $0.filter { FS.resolvedOrSelf($0).hasPrefix(root + "/") } }
        }
        self.policy = policy
        self.allowlist = PathAllowlist(home: policy.home, projectFolders: policy.projectFolders,
                                       allowTmp: !gate.isConfined,
                                       fileFolders: policy.fileFolders.values.flatMap { $0 })
        self.rechecker = rechecker
        self.runningApps = runningApps
        self.history = history
        if gate.isDryRun {
            self.runner = DryRunCommandRunner()
            self.fileOps = DryRunFileOps()
        } else {
            self.runner = runner
            self.fileOps = fileOps
        }
        self.isRoot = isRoot
    }

    /// Runs the items one by one, never in parallel. Every item yields exactly one outcome and one history line.
    /// `skipAll`: touch nothing and skip every item with that reason (still one history line each).
    /// `progress`: told about each item before it runs (outcome nil) and after (its outcome), on the
    /// caller's thread; it only observes, it cannot change or stop the run.
    func execute(_ items: [CleanItem], trigger: Trigger, skipAll: String? = nil,
                 progress: ((_ index: Int, _ item: CleanItem, _ outcome: ExecutionOutcome?) -> Void)? = nil) -> [ExecutionOutcome] {
        var prunedRepos = Set<String>()
        return items.enumerated().map { index, item in
            progress?(index, item, nil)
            var outcome = skipAll.map { skip(item, $0) } ?? run(item, trigger: trigger, prunedRepos: &prunedRepos)
            if gate.isDryRun {
                outcome.dryRun = true
                if outcome.result == .done { outcome.reason = L("Dry run: \(outcome.reason)") }
            }
            history?.append(HistoryEntry(date: Date(), category: item.category, path: item.path,
                                         action: item.action?.kind, bytes: item.bytes, result: outcome.result,
                                         reason: outcome.reason, trigger: trigger,
                                         dryRun: outcome.dryRun ? true : nil))
            progress?(index, item, outcome)
            return outcome
        }
    }

    private func skip(_ item: CleanItem, _ reason: String) -> ExecutionOutcome {
        ExecutionOutcome(item: item, result: .skipped, reason: reason)
    }

    private func run(_ item: CleanItem, trigger: Trigger, prunedRepos: inout Set<String>) -> ExecutionOutcome {
        // §4.4 never as root
        if isRoot() { return skip(item, L("Refusing to run as root")) }
        guard let action = item.action else { return skip(item, L("No action")) }
        // Shutting a simulator down deletes nothing, so it is allowed on kept (Booted) rows; it has its
        // own, stricter path.
        if case .simctlShutdown(let udid) = action { return runShutdown(item, udid: udid, trigger: trigger) }
        guard item.safety.isSelectable else { return skip(item, L("Item is kept")) }

        // §4.8 the user's files: trash only, a regular file directly in its folder. Never automatic,
        // except safe screenshots when their own switch put `.screenshots` in the auto policy (§9).
        if item.category.isUserFiles {
            if trigger == .auto, item.category != .screenshots {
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

        return perform(item, action, trigger: trigger, prunedRepos: &prunedRepos)
    }

    /// `simctl shutdown <udid>`: manual only, one simulator by UDID (never `all`), re-checked as still
    /// Booted right before. The tools using it are not killed; simctl stops the device and its apps.
    private func runShutdown(_ item: CleanItem, udid: String, trigger: Trigger) -> ExecutionOutcome {
        if trigger == .auto { return skip(item, L("Auto clean never shuts down simulators")) }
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

    /// Returns why the item must be skipped, or nil if it is still what was scanned.
    private func changedReason(scanned: CleanItem, current: CleanItem, trigger: Trigger) -> String? {
        if current.action?.kind != scanned.action?.kind || !current.safety.isSelectable {
            return L("State changed since the scan: \(current.reason)")
        }
        if trigger == .auto, current.safety != .safe {
            return L("No longer safe")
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
        for p in action.paths {
            if case .denied(let why) = allowlist.check(p) { return "\(why): \(p)" }
        }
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
        case .simctlDelete(let udid), .simctlShutdown(let udid):
            if UUID(uuidString: udid) == nil { return L("Invalid simulator UDID") }
        }
        return nil
    }

    /// Name of another unlocked worktree of `repo` that `git worktree prune` would remove but that we
    /// would not prune on its own; nil when pruning only touches safe entries.
    static func unsafePruneSibling(repo: String, except path: String, runner: CommandRunning) -> String? {
        let inspector = WorktreeInspector(runner: runner)
        let target = FS.resolvedOrSelf(path)
        for raw in inspector.listWorktrees(repo: repo)
        where !raw.locked && raw.path != path && FS.resolvedOrSelf(raw.path) != target {
            let presence = WorktreeInspector.presence(raw.path)
            guard raw.prunable || presence != .present else { continue }
            let info = inspector.inspect(repo: repo, raw: raw, main: "", now: Date().timeIntervalSince1970)
            if info.cleanItem(idleDays: 1).safety != .safe { return info.name }
        }
        return nil
    }

    private func perform(_ item: CleanItem, _ action: CleanAction, trigger: Trigger, prunedRepos: inout Set<String>) -> ExecutionOutcome {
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
                for rel in split.noise {
                    let f = path + "/" + rel
                    guard FS.kind(f) == .file, (FS.realpath(f) ?? "").hasPrefix((FS.realpath(path) ?? path) + "/") else { continue }
                    do { try fileOps.remove(f) } catch { return fail(error.localizedDescription) }
                }
            }
            // Never --force: git refuses a worktree with changes or untracked files, and we do not retry.
            let r = Shell.git(["worktree", "remove", path], in: repo, runner: runner)
            guard r.code == 0 else { return fail(r.err.isEmpty ? "git worktree remove: exit \(r.code)" : r.err) }
            var msg = L("Worktree removed")
            // Never in an automatic run: deleting a branch is a separate, manual decision.
            if policy.deleteMergedBranches, trigger == .manual, let b = branch, !b.isEmpty {
                // -d (never -D): git refuses a branch that is not fully merged.
                let br = Shell.git(["branch", "-d", b], in: repo, runner: runner)
                msg += br.code == 0 ? L("; deleted branch \(b)")
                                    : L("; kept branch \(b)")
            }
            return done(msg)

        case .gitWorktreePrune(let repo, let path):
            // `git worktree prune` acts on the whole repo: refuse when it would also take another
            // worktree we would not prune on its own (drive not connected, detached HEAD).
            if let other = Self.unsafePruneSibling(repo: repo, except: path, runner: runner) {
                return ExecutionOutcome(item: item, result: .skipped,
                                        reason: L("Pruning would also remove \(other), which is not safe to prune"))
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
        }
    }
}
