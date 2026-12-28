import Foundation

// MARK: - Context

/// Everything a scanner needs, injected so tests can use a fake HOME, a fake `simctl` and fake
/// running apps. Scanners only read: they never change anything on disk.
struct ScanContext: @unchecked Sendable {
    /// Environment variable that points every scanner at another home folder (tests, `--scan-json`).
    static let homeOverrideKey = "AGENT_SWEEPER_HOME"

    var home: String
    var projectFolders: [String]
    var idleDays: Int = 7
    /// Worktrees merged and clean (work done) wait this long instead; nil = `idleDays`.
    var mergedIdleDays: Int? = nil
    var staleDays: Int = 30
    var now: Date = Date()
    var runner: CommandRunning = ProcessRunner()
    var runningApps: RunningAppsChecking = SystemRunningApps()
    /// What running processes use, read anew on every call (`snapshot()` for a long list).
    var inUse: InUseChecking = ProcessInUseChecker()
    /// Worktrees and caches in use are listed as kept. False where the caller checks them itself and says so
    /// (`agent-sweeper clean` names what it left out).
    var keepsItemsInUse = true
    /// Git worktrees are listed too (in the app: the category is on; from the command line: it is part of
    /// the run). Build data of a worktree that can be removed is then left to that category.
    var listsWorktrees = true
    /// Set by the engine when one scan covers worktrees and build data: they read the worktrees once.
    var sharesWorktrees = false
    let worktreeInfos = SharedWorktreeInfos()
    var repoIndex: RepoIndex
    /// Settings of the "Your files" categories (SPEC §5.7, §5.8).
    var files = UserFileOptions()
    /// Where tools keep their caches (`CARGO_HOME`, `GOPATH`…). A clean from the command line leaves it
    /// empty: whoever runs the command sets its environment, and must not choose what is a cache.
    var environment: [String: String] = ProcessInfo.processInfo.environment
    /// `TempFolders`: nil with a fake HOME, and then their leftovers are not looked for.
    var claudeTempDir: String?
    var userTempDir: String?
    /// Start times and working folders of running processes.
    var processDetails: ProcessDetailsReading = DarwinProcessDetails()

    init(home: String, projectFolders: [String], idleDays: Int = 7, staleDays: Int = 30, now: Date = Date(),
         runner: CommandRunning = ProcessRunner(), runningApps: RunningAppsChecking = SystemRunningApps(),
         repoIndex: RepoIndex? = nil, files: UserFileOptions = UserFileOptions()) {
        self.files = files
        self.home = home
        self.claudeTempDir = TempFolders.claude(home: home)
        self.userTempDir = TempFolders.user(home: home)
        self.projectFolders = projectFolders
        self.idleDays = idleDays
        self.staleDays = staleDays
        self.now = now
        self.runner = runner
        self.runningApps = runningApps
        self.repoIndex = repoIndex ?? RepoIndex.build(projectFolders: projectFolders, runner: runner)
    }

    /// `$AGENT_SWEEPER_HOME` if set (dev build, or the read-only `--scan-json`), else the user's home
    /// folder. The installed app ignores it, so its environment cannot point cleaning somewhere else.
    static func resolveHome(environment: [String: String] = ProcessInfo.processInfo.environment,
                            allowOverride: Bool = AppEnvironment.current.isDev) -> String {
        if allowOverride, let h = environment[homeOverrideKey], h.hasPrefix("/") { return h }
        return NSHomeDirectory()
    }

    /// `home + "/" + rel`.
    func path(_ rel: String) -> String { home + "/" + rel }

    func isStale(_ date: Date?, days: Int) -> Bool {
        guard let date else { return true }
        return now.timeIntervalSince(date) >= TimeInterval(days) * 86400
    }

    func runningOwner(_ bundleIDs: [String]) -> String? { runningApps.firstRunning(bundleIDs) }
}

// MARK: - Scanner

/// One category scanner (SPEC §5). `scan` lists items quickly; sizes that need a `du` of a large
/// folder are left nil and filled in afterwards by `ScanEngine` (they "arrive later" in the UI).
protocol Scanner: Sendable {
    var category: Category { get }
    func scan(_ ctx: ScanContext) async -> [CleanItem]
    /// Items plus why the list may be incomplete (a tool failed): the page then says so instead of
    /// "Nothing found". Defaults to `scan` with no problem.
    func scanReport(_ ctx: ScanContext) async -> ScanReport
    /// Re-scans one item right before the Executor acts on it (SPEC §4.1).
    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult
}

struct ScanReport: Sendable {
    var items: [CleanItem]
    /// Shown on the category page; nil when the scan could read everything it needed.
    var problem: String? = nil
}

extension Scanner {
    func scanReport(_ ctx: ScanContext) async -> ScanReport { ScanReport(items: await scan(ctx)) }
}

/// Runs blocking work (processes, directory walks) off the cooperative thread pool.
/// At most `limit` folder-size walks at once across every category (each category scans in
/// parallel; without a shared limit a full scan ran 30+ walks at once and busied every core).
actor SizeGate {
    static let shared = SizeGate(limit: 3)
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func run<T>(qos: DispatchQoS.QoSClass = .background, _ work: @escaping () -> T) async -> T {
        if running >= limit { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        // Background QoS: on Apple Silicon the walks run on the efficiency cores with throttled disk I/O,
        // so a scan of hundreds of GB does not compete with what the user is doing (slower, never hotter).
        // The command line asks for more: someone is waiting for its answer.
        let r = await offMain(qos: qos, work)
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
        return r
    }
}

func offMain<T>(qos: DispatchQoS.QoSClass = .utility, _ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { cont in
        DispatchQueue.global(qos: qos).async { cont.resume(returning: work()) }
    }
}

// MARK: - Engine

enum ScanEvent {
    /// A category finished listing; some `bytes` may still be nil.
    case items(Category, [CleanItem])
    /// The listing may be incomplete (sent before `.items`): e.g. `simctl` failed.
    case problem(Category, String)
    /// Sizes measured afterwards, by item id.
    case sizes(Category, [String: Int64])
    /// Nothing more will come for this category.
    case finished(Category)
}

/// Runs scanners in parallel (TaskGroup), never on the main thread.
struct ScanEngine: Sendable {
    var scanners: [Scanner]
    /// How many `du` walks run at once per category.
    var sizeConcurrency = 4
    /// False = list only: sizes the scanners do not know stay nil.
    var measureSizes = true
    /// Priority of the size walks.
    var sizeQoS: DispatchQoS.QoSClass = .background
    /// Told each size as soon as it is known; `.sizes` comes once per category, when all of them are.
    var onSize: (@Sendable (_ id: String, _ bytes: Int64) -> Void)? = nil
    /// Growth watching (SPEC §9.2): where each measured item's big files and largest children go.
    var profiles: ProfileSink? = nil
    /// Walks kept from earlier scans, reused while FSEvents shows their folders unchanged; nil = always walk.
    var walks: WalkCache? = nil

    static let all: [Scanner] = [WorktreeScanner(), SimulatorScanner(), CacheScanner(), DerivedDataScanner(),
                                 SessionScanner(), AgentDataScanner(), InstallerScanner(), ScreenshotScanner()]

    init(scanners: [Scanner] = ScanEngine.all) { self.scanners = scanners }

    init(categories: Set<Category>) {
        scanners = Self.all.filter { categories.contains($0.category) }
    }

    func scanner(for category: Category) -> Scanner? { scanners.first { $0.category == category } }

    /// Streams results as each category (then its sizes) completes.
    func events(_ ctx: ScanContext) -> AsyncStream<ScanEvent> {
        AsyncStream { continuation in
            var ctx = ctx
            ctx.sharesWorktrees = scanner(for: .worktrees) != nil && scanner(for: .build) != nil
            let task = Task.detached(priority: .utility) { [ctx] in
                await withTaskGroup(of: Void.self) { group in
                    for s in scanners {
                        group.addTask {
                            let report = await s.scanReport(ctx)
                            let items = report.items.map { GraceWindow.apply($0, now: ctx.now) }
                            if let p = report.problem { continuation.yield(.problem(s.category, p)) }
                            continuation.yield(.items(s.category, items))
                            let sizes = measureSizes ? await measure(items, category: s.category) : [:]
                            if !sizes.isEmpty { continuation.yield(.sizes(s.category, sizes)) }
                            continuation.yield(.finished(s.category))
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Waits for everything (used by `--scan-json` and tests). Items keep scanner order per category.
    func scanAll(_ ctx: ScanContext) async -> [CleanItem] {
        var byCat: [Category: [CleanItem]] = [:]
        var sizes: [String: Int64] = [:]
        for await e in events(ctx) {
            switch e {
            case .items(let c, let items): byCat[c] = items
            case .sizes(_, let s): sizes.merge(s) { a, _ in a }
            case .problem, .finished: break
            }
        }
        return Category.allCases.flatMap { c in
            (byCat[c] ?? []).map { item in
                var i = item
                if i.bytes == nil, let b = sizes[i.id] { i.bytes = b }
                return i
            }
        }
    }

    /// `du` of `item.path` (or of every path a multi-path action removes) for every item without a size, a few at a time.
    func measure(_ items: [CleanItem], category: Category? = nil) async -> [String: Int64] {
        var todo = items.filter { $0.bytes == nil && FS.exists($0.path) }
        var out: [String: Int64] = [:]
        let sink = profiles
        let walks = walks
        // Taken before any walk: a change made while walking shows up next time.
        let mark = walks?.mark() ?? 0
        defer { if let walks, let category { walks.finish(category, keeping: Set(items.map(\.id))) } }
        if let walks, !todo.isEmpty {
            let hits = await offMain {
                walks.reusable(Dictionary(todo.map { ($0.id, Self.walkPaths($0)) }, uniquingKeysWith: { a, _ in a }),
                               bigFileMin: sink?.bigFileMin, mark: mark)
            }
            for (id, hit) in hits {
                out[id] = hit.bytes
                onSize?(id, hit.bytes)
                if let sink, let p = hit.profile { sink.put(id, p) }
            }
            todo.removeAll { hits[$0.id] != nil }
        }
        guard !todo.isEmpty else { return out }
        await withTaskGroup(of: (String, Int64).self) { group in
            var next = 0
            func add() {
                guard next < todo.count else { return }
                let item = todo[next]; next += 1
                let paths = Self.walkPaths(item)
                group.addTask {
                    (item.id, await SizeGate.shared.run(qos: sizeQoS) {
                        guard let sink else {
                            let bytes = paths.reduce(Int64(0)) { $0 + FS.allocatedSize($1) }
                            if let walks, let c = category {
                                walks.store(item.id, category: c, paths: paths, bytes: bytes, bigFileMin: nil, profile: nil, mark: mark)
                            }
                            return bytes
                        }
                        // One walk gives the size, the big files and the largest children.
                        let m = paths.map { FS.measure($0, bigFileMin: sink.bigFileMin) }
                        let profile = ItemProfile(bigFiles: Array(m.flatMap(\.bigFiles).sorted { $0.bytes > $1.bytes }.prefix(5)),
                                                  children: paths.count == 1 ? m[0].children : [])
                        sink.put(item.id, profile)
                        let bytes = m.reduce(Int64(0)) { $0 + $1.bytes }
                        if let walks, let c = category {
                            walks.store(item.id, category: c, paths: paths, bytes: bytes, bigFileMin: sink.bigFileMin,
                                        profile: profile, mark: mark)
                        }
                        return bytes
                    })
                }
            }
            for _ in 0..<min(sizeConcurrency, todo.count) { add() }
            while let (id, b) = await group.next() {
                out[id] = b
                onSize?(id, b)
                add()
            }
        }
        return out
    }

    /// What a size walk covers: an item that removes several paths (Cargo, Codex sessions) is the sum of them.
    static func walkPaths(_ item: CleanItem) -> [String] {
        switch item.action {
        case .delete(let p)?, .trash(let p)?: return p.count > 1 ? p : [item.path]
        default: return [item.path]
        }
    }

    /// Registers each scanner's precise re-check on the Executor's rechecker (replaces the generic one).
    func installRechecks(on rechecker: DefaultRechecker, context: @escaping () -> ScanContext) {
        for s in scanners {
            rechecker.custom[s.category] = { item in
                let r = s.recheck(item, context())
                if case .current(let current) = r { return .current(GraceWindow.apply(current, now: Date())) }
                return r
            }
        }
    }
}

// MARK: - Grace window

/// Nothing changed in the last hour is offered for cleaning (learned from egoist/gostash): a cache,
/// build folder, simulator or transcript written that recently may belong to a build, an install or
/// an agent session still running, which a process check can miss. Applied to every scan result and
/// again in the re-check right before acting, so an automatic run never takes it either.
enum GraceWindow {
    static let seconds: TimeInterval = 3600
    static let categories: Set<Category> = [.caches, .build, .simulators, .sessions, .agentData]

    static func apply(_ item: CleanItem, now: Date) -> CleanItem {
        guard categories.contains(item.category), item.safety != .keep, let used = item.lastUsed,
              used > now.addingTimeInterval(-seconds) else { return item }   // a future mtime counts as recent
        var i = item
        i.safety = .keep
        i.reason = used > now.addingTimeInterval(60)
            ? L("Has a modification date in the future; check the clock or the files")
            : L("Changed less than an hour ago; may be in use")
        i.action = nil
        return i
    }
}

// MARK: - Helpers shared by scanners

enum ScanUtil {
    /// Directory entries (names), sorted, hidden included; [] if unreadable.
    static func list(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    }

    /// A plist file as a dictionary.
    static func plist(_ path: String) -> [String: Any]? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any]
    }

    static func json(_ path: String) -> Any? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    /// True if the folder holds less than `limit` allocated bytes (stops counting early).
    static func isNearlyEmpty(_ path: String, limit: Int64 = 64 * 1024) -> Bool {
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var total: Int64 = 0
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                     errorHandler: { _, _ in true }) else { return true }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
            if total >= limit { return false }
        }
        return true
    }

    /// A worktree with a shell, an agent or anything else running in it is kept: a clean, merged one can be
    /// where a session is about to start its next task. So is a cache something runs from (an MCP server
    /// started by `npx`). Processes are read once, and only when something could be removed.
    static func keepInUse(_ items: [CleanItem], _ inUse: InUseChecking) -> [CleanItem] {
        // A worktree's record whose folder is gone has nothing to be in use.
        func checked(_ a: CleanAction) -> Bool { a.kind != .gitWorktreePrune }
        guard items.contains(where: { $0.action.map(checked) == true }) else { return items }
        let using = inUse.snapshot()
        return items.map { item in
            guard let action = item.action, checked(action),
                  let why = using.reason(for: CLICleanSelector.mustBeUnused(item, action)) else { return item }
            var kept = item
            kept.safety = .keep
            kept.action = nil
            kept.reason = why
            return kept
        }
    }

    /// Items the Executor would refuse for where they are: kept, and not counted as space to free.
    static func keepOutside(_ items: [CleanItem], _ ctx: ScanContext) -> [CleanItem] {
        let allowed = PathAllowlist(home: ctx.home, projectFolders: ctx.projectFolders, userTemp: ctx.userTempDir)
        return items.map { item in
            guard let action = item.action, let why = allowed.refusal(action) else { return item }
            var kept = item
            kept.safety = .keep
            kept.action = nil
            // Or a folder that is never cleaned wherever it is, such as a project folder itself.
            kept.reason = why.hasPrefix(L("Outside the allowed folders"))
                ? L("Not in your home or project folders, so it is never cleaned") : why
            return kept
        }
    }

    /// Re-check that rebuilds the item from its path with the scanner's own rules.
    static func recheckPath(_ item: CleanItem, _ rebuild: (String) -> CleanItem?) -> RecheckResult {
        guard FS.exists(item.path) else { return .gone }
        guard let cur = rebuild(item.path) else { return .gone }
        return .current(cur)
    }
}
