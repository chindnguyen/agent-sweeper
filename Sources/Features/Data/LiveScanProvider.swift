import Foundation

// MARK: - Real scanners → UI
//
// Wraps `ScanEngine` in the `ScanProvider` protocol the UI consumes:
//   engine `.items(c, items)`   → `.finished(scan)` with the items; sizes still being measured are nil
//                                  and the UI shows "—"
//   engine `.sizes(c, sizes)`   → `.finished(scan)` again, with those sizes filled in
//   engine stream ends          → `.completed(date)`
// The Executor it builds has every scanner's precise re-check installed (simulators included).

/// Everything the live provider touches, injectable so tests run against a fake HOME, a fake
/// `simctl` and a file-op recorder.
struct LiveScanEnvironment {
    var home: String
    var settings: AppSettings
    var runner: CommandRunning = ProcessRunner()
    var runningApps: RunningAppsChecking = SystemRunningApps()
    var history: HistoryStore = HistoryStore()
    var fileOps: FileOperating = SystemFileOps()
    var disk: () -> DiskStatus? = { DiskStatus.startupVolume() }
    var scanners: [Scanner] = ScanEngine.all
    /// Last measured sizes, shown while a scan measures again (memory only unless given a folder).
    var sizeCache = SizeCache(directory: nil)
    /// Each item's size after every finished measurement (growth watching, SPEC §9.2); nil = off.
    var ledger: SizeLedger? = nil
    /// Folder walks kept between scans and reused while FSEvents shows them unchanged; nil = always walk.
    var walks: WalkCache? = nil

    static func standard(settings: AppSettings = AppSettings()) -> LiveScanEnvironment {
        LiveScanEnvironment(home: ScanContext.resolveHome(), settings: settings, sizeCache: SizeCache(), ledger: SizeLedger(),
                            walks: .standard)
    }
}

final class LiveScanProvider: ScanProvider {
    let env: LiveScanEnvironment
    private let lock = NSLock()
    /// Repo index of the last scan, reused by re-checks so cleaning does not walk every project again.
    private var lastRepoIndex: RepoIndex?
    /// What earlier snapshots showed about CPU progress (SPEC §15.1): kept in memory only, shared by
    /// the Running pages and the re-check before a stop (`lock`).
    private var activity = ActivityLedger()

    init(env: LiveScanEnvironment = .standard()) {
        self.env = env
    }

    var displayHome: String { env.home }

    func diskStatus() -> DiskStatus? { env.disk() }

    func recentHistory() -> [HistoryEntry] { Array(env.history.load().suffix(200)) }
    func allHistory() -> [HistoryEntry] { env.history.load() }

    /// Project folders that exist right now. Folders on an unplugged drive stay in settings and are
    /// skipped (SPEC §7).
    var accessibleProjectFolders: [String] {
        env.settings.projectFolders.map(\.path).filter(FS.isDirectory)
    }

    /// A fresh context; `repoIndex` nil = build one (walks the project folders, runs git).
    func makeContext(repoIndex: RepoIndex? = nil) -> ScanContext {
        let s = env.settings
        var ctx = ScanContext(home: env.home, projectFolders: accessibleProjectFolders,
                              idleDays: s.worktreeIdleDays, staleDays: s.staleDays, now: Date(),
                              runner: env.runner, runningApps: env.runningApps, repoIndex: repoIndex,
                              files: s.userFileOptions)
        ctx.mergedIdleDays = s.worktreeMergedIdleDays
        ctx.listsWorktrees = s.enabledCategories.contains(.worktrees)
        return ctx
    }

    var enabledCategories: Set<Category> { env.settings.enabledCategories }

    func setEnabled(_ c: Category, _ on: Bool) {
        var s = env.settings.enabledCategories
        if on { s.insert(c) } else { s.remove(c) }
        env.settings.enabledCategories = s
    }

    /// Folders of the enabled "Your files" categories, for the Executor's allowlist (SPEC §4.8).
    func fileFolders() -> [Category: [String]] {
        let enabled = env.settings.enabledCategories
        var out: [Category: [String]] = [:]
        if enabled.contains(.installers) { out[.installers] = [UserFileFolders.downloads(home: env.home)] }
        if enabled.contains(.screenshots) { out[.screenshots] = UserFileFolders.screenshots(home: env.home, runner: env.runner) }
        return out
    }

    func engine(for categories: Set<Category>) -> ScanEngine {
        var e = ScanEngine(scanners: env.scanners.filter { categories.contains($0.category) })
        e.walks = env.walks
        if env.ledger != nil { e.profiles = ProfileSink(bigFileMin: Int64(env.settings.growthBigFileGB) * GrowthDetector.gb) }
        return e
    }

    var ledger: SizeLedger? { env.ledger }

    // MARK: Scan

    func scan(categories: [Category]) -> AsyncStream<UIScanEvent> {
        let enabled = env.settings.enabledCategories
        let wanted = categories.filter(enabled.contains)
        return AsyncStream { cont in
            let task = Task.detached(priority: .utility) { [self] in
                for c in wanted { cont.yield(.started(c)) }
                let ctx = makeContext()
                remember(ctx.repoIndex)
                var builder = ScanAssembler(home: env.home, repoIndex: ctx.repoIndex, cache: env.sizeCache)
                let engine = engine(for: Set(wanted))
                for await event in engine.events(ctx) {
                    if Task.isCancelled { break }
                    let scan = builder.apply(event)
                    // Sizes are stored (and the ledger written) before the UI hears the category is done.
                    if case .finished(let c) = event {
                        builder.storeSizes(c)
                        builder.recordLedger(c, ledger: env.ledger, profiles: engine.profiles, at: Date())
                    }
                    if var scan {
                        if case .finished = event { scan.complete = true }
                        cont.yield(.finished(scan))
                    }
                }
                if !Task.isCancelled { cont.yield(.completed(Date())) }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private func remember(_ index: RepoIndex) {
        lock.lock(); defer { lock.unlock() }
        lastRepoIndex = index
    }

    // MARK: Running processes (SPEC §15)

    var processesEnabled: Bool { RunningProcesses.isBuilt && env.settings.processesEnabled }

    /// The scanner over this Mac's processes: the user's project folders, their repos, the settings.
    func runningScanner(docker: Bool) -> RunningScanner {
        let s = env.settings
        lock.lock(); let repos = lastRepoIndex?.repos.map(\.path) ?? []; lock.unlock()
        return RunningScanner.live(home: env.home, projectFolders: accessibleProjectFolders, repos: repos,
                                   settings: RunningSettings(idleHours: s.processesIdleHours, stuckMinutes: s.processesStuckMinutes),
                                   readDocker: docker)
    }

    func readRunning(docker: Bool) -> RunningState? {
        guard processesEnabled else { return nil }
        lock.lock(); let ledger = activity; lock.unlock()
        let r = runningScanner(docker: docker).scan(ledger: ledger)
        lock.lock(); activity = r.ledger; lock.unlock()
        return RunningState(items: r.items, problem: r.problem, docker: r.docker, at: Date(), heavy: r.heavy)
    }

    private func currentActivity() -> ActivityLedger {
        lock.lock(); defer { lock.unlock() }
        return activity
    }

    // MARK: Executor

    /// SPEC §4 policy from settings, with each scanner's own re-check on the rechecker.
    func makeExecutor() -> Executor {
        let s = env.settings
        let rechecker = DefaultRechecker(idleDays: s.worktreeIdleDays, mergedIdleDays: s.worktreeMergedIdleDays, runner: env.runner)
        lock.lock(); let cached = lastRepoIndex; lock.unlock()
        let index = IndexBox(cached)
        engine(for: Set(Category.allCases)).installRechecks(on: rechecker) { [self] in
            makeContext(repoIndex: index.get { makeContext().repoIndex })
        }
        return Executor(policy: ExecutorPolicy(home: env.home,
                                               projectFolders: s.projectFolders.map(\.path),
                                               autoCleanCategories: s.effectiveAutoCleanCategories,
                                               deleteMergedBranches: s.deleteMergedBranches,
                                               fileFolders: fileFolders(),
                                               userTempDir: TempFolders.user(home: env.home)),
                        rechecker: rechecker, runningApps: env.runningApps, history: env.history,
                        runner: env.runner, fileOps: env.fileOps,
                        // Stops (SPEC §15.3): a fresh snapshot classified with the live ledger, and
                        // Docker through the socket that listed the stack.
                        processes: SnapshotProcessRechecker(scanner: runningScanner(docker: false),
                                                            ledger: { [self] in currentActivity() }),
                        docker: DockerSource(locator: DockerLocator(home: env.home)))
    }
}

/// A lazily built repo index shared by the re-checks of one Executor run.
private final class IndexBox {
    private var value: RepoIndex?
    private let lock = NSLock()
    init(_ v: RepoIndex?) { value = v }
    func get(_ make: () -> RepoIndex) -> RepoIndex {
        lock.lock(); defer { lock.unlock() }
        if let v = value { return v }
        let v = make()
        value = v
        return v
    }
}

// MARK: - Engine events → CategoryScan

/// Accumulates engine events per category and produces the `CategoryScan` the UI shows.
struct ScanAssembler {
    var home: String
    var repoIndex: RepoIndex
    private(set) var items: [Category: [CleanItem]] = [:]
    private(set) var sizes: [Category: [String: Int64]] = [:]
    private(set) var problems: [Category: String] = [:]
    /// Categories the engine is done with (sizes included).
    private(set) var done: Set<Category> = []

    /// Sizes from the last scan, shown until this scan measures them again.
    var cache: SizeCache?

    init(home: String, repoIndex: RepoIndex, cache: SizeCache? = nil) {
        self.home = home
        self.repoIndex = repoIndex
        self.cache = cache
    }

    /// Once a category is done: remember what was measured (and forget items no longer listed).
    func storeSizes(_ c: Category) {
        guard let cache, let list = items[c] else { return }
        let ids = Set(list.map(\.id))
        let own = Dictionary(list.compactMap { i in i.bytes.map { (i.id, $0) } }, uniquingKeysWith: { a, _ in a })
        cache.replace(c, with: own.merging((sizes[c] ?? [:]).filter { ids.contains($0.key) }) { _, m in m })
    }

    /// Growth watching: the sizes measured in this scan (never a size shown from the last scan).
    func recordLedger(_ c: Category, ledger: SizeLedger?, profiles: ProfileSink?, at now: Date) {
        guard let ledger, let list = items[c], problems[c] == nil else { return }
        let measured = sizes[c] ?? [:]
        var fresh: [String: Int64] = [:]
        var titles: [String: String] = [:]
        var paths: [String: String] = [:]
        for i in list {
            guard let b = measured[i.id] ?? i.bytes else { continue }
            fresh[i.id] = b
            titles[i.id] = i.title
            paths[i.id] = i.path
        }
        guard !fresh.isEmpty else { return }
        let found = profiles?.take(Set(fresh.keys)) ?? [:]
        ledger.update { $0.record(c, sizes: fresh, titles: titles, paths: paths, profiles: found, at: now) }
    }

    /// Returns the updated scan for the event's category, or nil when nothing changed.
    mutating func apply(_ event: ScanEvent) -> CategoryScan? {
        switch event {
        case .problem(let c, let why):
            problems[c] = why
            return nil
        case .items(let c, let list):
            items[c] = list
            return scan(c)
        case .sizes(let c, let s):
            sizes[c, default: [:]].merge(s) { _, new in new }
            return items[c] == nil ? nil : scan(c)
        case .finished(let c):
            done.insert(c)
            // Categories that produced no `.items` (should not happen) still end with an empty page.
            guard items[c] != nil else { return CategoryScan(category: c, items: []) }
            // Sizes that never came (a folder gone meanwhile): stop showing "measuring".
            return scan(c)
        }
    }

    func scan(_ c: Category) -> CategoryScan {
        let measured = sizes[c] ?? [:]
        var waiting = false
        let list = (items[c] ?? []).map { item -> CleanItem in
            var i = item
            if i.bytes == nil, let b = measured[i.id] { i.bytes = b }
            if i.bytes == nil, !done.contains(c) {
                // Not measured yet: last scan's size meanwhile.
                if let b = cache?.size(i.id, in: c) { i.bytes = b } else { waiting = true }
            }
            return i
        }
        var repos: [String: RepoInfo] = [:]
        for p in Set(list.compactMap(\.repoPath)) {
            repos[p] = repoIndex.repo(atRoot: p) ?? RepoInfo(path: p)
        }
        var details: [String: String] = [:]
        if c == .worktrees {
            for i in list { details[i.id] = Self.branch(of: i) ?? i.reason }
        }
        if c == .simulators {
            for i in list { if let line = SimulatorUsageCopy.line(i.simulator, repos: repos) { details[i.id] = line } }
        }
        var out = CategoryScan(category: c, items: list, repos: repos, details: details)
        if c.isUserFiles { out.folderHints = UserFileGrouping.hints(list, home: home) }
        out.problem = problems[c]
        out.measuringSizes = waiting
        return out
    }

    /// Branch of a worktree, read from its git files (no process): the action's branch when it has
    /// one, else `HEAD` of the worktree's gitdir. nil when detached or unreadable.
    static func branch(of item: CleanItem) -> String? {
        if case .gitWorktreeRemove(_, _, let b)? = item.action, let b { return b }
        let gitFile = item.path + "/.git"
        guard let text = try? String(contentsOfFile: gitFile, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        var gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitdir.hasPrefix("/") { gitdir = item.path + "/" + gitdir }
        guard let head = try? String(contentsOfFile: gitdir + "/HEAD", encoding: .utf8) else { return nil }
        let h = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard h.hasPrefix("ref: refs/heads/") else { return nil }
        return String(h.dropFirst("ref: refs/heads/".count))
    }
}
