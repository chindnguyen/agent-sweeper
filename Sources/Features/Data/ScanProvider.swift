import Foundation

// MARK: - What the UI needs from a scan
//
// The UI does not know about scanners. It consumes a `ScanProvider` that streams one
// `CategoryScan` per category as each finishes. `SampleScanProvider` (Features/Preview) feeds the
// UI with the data of docs/design; `LiveScanProvider` wraps the real scanners in this protocol.

/// Display hints for one folder group (when grouping by folder, SPEC §6).
struct FolderHint: Hashable {
    var id: String
    var title: String
    /// Meta line under the title (paths are shown in mono when they start with `/` or `~`).
    var subtitle: String?
}

/// The result of scanning one category.
struct CategoryScan {
    var category: Category
    var items: [CleanItem]
    /// Repos referenced by `items[].repoPath`, for group headers (branch, remote).
    var repos: [String: RepoInfo] = [:]
    /// Why this list may be incomplete (e.g. the simulator list could not be read); shown on the page.
    var problem: String? = nil
    /// Listed, but some sizes are still being measured (`du` runs after the listing): the sidebar and
    /// the overview card show a spinner instead of an item count until the sizes arrive.
    var measuringSizes = false
    /// The engine is done with this category: every size is from this scan (growth watching).
    var complete = false
    /// One-sentence summary for the overview card ("44 simulators. 22 belong to demo-app…").
    var summary: String? = nil
    /// Detail line under an item's title, by item id. Defaults to the item's reason
    /// (worktrees use it for the branch, since their reason has its own column).
    var details: [String: String] = [:]
    /// Folder group of an item, by item id. Items without a hint use `FolderGrouping.defaultHint`.
    var folderHints: [String: FolderHint] = [:]
    /// Title and meta line of the group of items that belong to no repo ("Shared by Xcode").
    var noRepoTitle: String? = nil
    var noRepoSubtitle: String? = nil
    /// Meta line of a repo group whose rows are all kept, by repo path (e.g. "3 worktrees · in use").
    var groupNotes: [String: String] = [:]
}

/// Free space of the startup volume and of other watched volumes (sidebar, overview bar).
struct DiskStatus: Equatable {
    var name: String
    var totalBytes: Int64
    var freeBytes: Int64
    /// Space macOS can free on its own (not counted in `freeBytes`).
    var purgeableBytes: Int64 = 0
    var others: [(name: String, freeBytes: Int64)] = []

    var usedBytes: Int64 { max(0, totalBytes - freeBytes) }

    static func == (a: DiskStatus, b: DiskStatus) -> Bool {
        a.name == b.name && a.totalBytes == b.totalBytes && a.freeBytes == b.freeBytes
            && a.others.map(\.name) == b.others.map(\.name) && a.others.map(\.freeBytes) == b.others.map(\.freeBytes)
    }

    /// Reads the startup volume (read-only).
    static func startupVolume() -> DiskStatus? {
        guard let r = VolumeSpace.read("/"), let total = r.total else { return nil }
        return DiskStatus(name: r.name, totalBytes: total, freeBytes: r.free, purgeableBytes: r.purgeable)
    }
}

enum UIScanEvent {
    /// A category started scanning (shows a spinner on its card).
    case started(Category)
    case finished(CategoryScan)
    /// Every category is done.
    case completed(Date)
}

protocol ScanProvider: AnyObject {
    /// True for the sample data: the UI shows a "sample data" marker.
    var isSample: Bool { get }
    /// HOME used to abbreviate paths to `~/…`.
    var displayHome: String { get }
    /// Streams scan events. Each call starts a new scan.
    func scan(categories: [Category]) -> AsyncStream<UIScanEvent>
    func diskStatus() -> DiskStatus?
    /// Recent history (newest last), for the overview's "Cleanup history".
    func recentHistory() -> [HistoryEntry]
    /// The whole history, for "Total since you started" on the share card (SPEC §9.3).
    /// It can be long: call it off the main thread.
    func allHistory() -> [HistoryEntry]
    /// The Executor every clean goes through. Adapters register category re-checks here.
    func makeExecutor() -> Executor
    /// Where free-space samples and per-scan category totals are kept (overview chart, sparklines).
    func makeTrendStore() -> TrendStore
    var ledger: SizeLedger? { get }
    /// Starts watching the folders behind `categories`; `onChange` fires when one of them changes
    /// after the last scan. Keep the returned object alive for as long as the watch should run.
    func watchChanges(_ categories: [Category], onChange: @escaping (Category) -> Void) -> AnyObject?
    /// Categories that are scanned; the others show as off (the user's files start off).
    var enabledCategories: Set<Category> { get }
    func setEnabled(_ c: Category, _ on: Bool)
    /// SPEC §15: the Running group is shown and read (`processes.enabled`).
    var processesEnabled: Bool { get }
    /// One read of what runs; Docker only when `docker` (it is read only on the Docker page until it
    /// is known whether asking Docker wakes a resting VM, SPEC §15.8). Slow (ps, lsof, pmset): call it
    /// off the main thread. nil when the group is off.
    func readRunning(docker: Bool) -> RunningState?
}

extension ScanProvider {
    var isSample: Bool { false }
    var displayHome: String { AppEnvironment.current.home }
    func diskStatus() -> DiskStatus? { DiskStatus.startupVolume() }
    func recentHistory() -> [HistoryEntry] { HistoryStore().loadRecent(200) }
    func allHistory() -> [HistoryEntry] { HistoryStore().load() }
    func makeTrendStore() -> TrendStore { TrendStore.standard() }
    /// Growth watching (SPEC §9.2): nil for the sample data and tests that do not need it.
    var ledger: SizeLedger? { nil }

    var enabledCategories: Set<Category> { AppSettings().enabledCategories }

    var processesEnabled: Bool { RunningProcesses.isBuilt && AppSettings().processesEnabled }
    func readRunning(docker: Bool) -> RunningState? { nil }

    func setEnabled(_ c: Category, _ on: Bool) {
        let s = AppSettings()
        var e = s.enabledCategories
        if on { e.insert(c) } else { e.remove(c) }
        s.enabledCategories = e
    }

    func watchChanges(_ categories: [Category], onChange: @escaping (Category) -> Void) -> AnyObject? {
        let folders = AppSettings().projectFolders.map(\.path)
        var roots: [Category: [String]] = [:]
        for c in categories { roots[c] = WatchRoots.defaults(for: c, projectFolders: folders) }
        return FolderWatcher(roots: roots, onChange: onChange)
    }

    /// The standard Executor: SPEC §4 policy from the user's settings, generic re-checks.
    func makeExecutor() -> Executor {
        let s = AppSettings()
        return Executor(policy: ExecutorPolicy(home: AppEnvironment.current.home,
                                               projectFolders: s.projectFolders.map(\.path),
                                               autoCleanCategories: s.effectiveAutoCleanCategories,
                                               deleteMergedBranches: s.deleteMergedBranches),
                        rechecker: DefaultRechecker(idleDays: s.worktreeIdleDays, mergedIdleDays: s.worktreeMergedIdleDays))
    }
}
