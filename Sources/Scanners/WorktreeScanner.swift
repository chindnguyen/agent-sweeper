import Foundation

/// SPEC §5.1. Wraps the 1.0 worktree algorithm (`WorktreeInspector`) unchanged: same repo discovery,
/// same activity signals, same classification. Only the mapping to `CleanItem` is new, and that a
/// worktree a process runs in is kept.
struct WorktreeScanner: Scanner {
    let category = Category.worktrees

    func scan(_ ctx: ScanContext) async -> [CleanItem] {
        await offMain {
            let repos = ctx.repoIndex.repos.map(\.path)
            let infos = ctx.worktreeInfos.read(for: category) { WorktreeInspector(runner: ctx.runner).scan(repos: repos) }
            let items = infos.map { info in
                var item = info.cleanItem(idleDays: ctx.idleDays, mergedIdleDays: ctx.mergedIdleDays)
                if info.isMissing { item.bytes = 0 }
                return item
            }
            return ctx.keepsWorktreesInUse ? Self.keepInUse(items, ctx.inUse) : items
        }
    }

    /// A removable worktree with a shell, an agent or anything else running in it is kept: a clean, merged
    /// one can be where a session is about to start its next task. Processes are read once, and only when
    /// something could be removed.
    static func keepInUse(_ items: [CleanItem], _ inUse: InUseChecking) -> [CleanItem] {
        guard items.contains(where: { $0.action?.kind == .gitWorktreeRemove }) else { return items }
        let using = inUse.snapshot()
        return items.map { item in
            guard case .gitWorktreeRemove(_, let path, _)? = item.action, let why = using.reason(for: [path]) else { return item }
            var kept = item
            kept.safety = .keep
            kept.action = nil
            kept.reason = why
            return kept
        }
    }

    /// Git only: the Executor itself checks what is running, right before it removes a worktree.
    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        guard let repo = item.repoPath else { return .unverifiable(L("No repo")) }
        guard let info = WorktreeInspector(runner: ctx.runner).inspectOne(repo: repo, path: item.path,
                                                                         now: ctx.now.timeIntervalSince1970)
        else { return .gone }
        return .current(info.cleanItem(idleDays: ctx.idleDays, mergedIdleDays: ctx.mergedIdleDays))
    }
}
