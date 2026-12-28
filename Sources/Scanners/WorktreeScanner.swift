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
            let reachable = ScanUtil.keepOutside(items, ctx)
            return ctx.keepsItemsInUse ? ScanUtil.keepInUse(reachable, ctx.inUse) : reachable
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
