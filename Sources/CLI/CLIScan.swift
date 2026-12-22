import Foundation

/// What `agent-sweeper scan` found.
struct CLIScanResult {
    var items: [CleanItem] = []
    var problems: [Category: String] = [:]
    var sizes = Sizes.complete

    enum Sizes: String, Codable {
        case complete
        /// Time ran out: the sizes still missing are nil.
        case partial
        /// Not measured (`--no-sizes`).
        case none
    }
}

/// Reads disk images one at a time, and none once stopped: the command must not exit between attaching
/// an image and detaching it. Its results are kept apart from the app's.
final class CLIDiskImages: DiskImageInspecting {
    private let inner: DiskImageInspecting
    private let lock = NSLock()
    private var stopped = false

    init(_ inner: DiskImageInspecting) { self.inner = inner }

    func mountedImages() -> Set<String> { inner.mountedImages() }

    func inspect(_ path: String) -> DiskImageContent {
        lock.lock()
        if stopped {
            lock.unlock()
            DispatchSemaphore(value: 0).wait()   // the command is exiting
        }
        defer { lock.unlock() }
        return inner.inspect(path)
    }

    /// Waits for the image being read, then blocks every later one. Call it right before exiting.
    func stop() { lock.lock(); stopped = true; lock.unlock() }
}

enum CLIScanner {
    /// Agents stop a command after about two minutes. Sizes still missing by then are left out, and the
    /// walks already done are kept, so running the command again picks up from there.
    static let timeLimit: TimeInterval = 75

    /// Scans until done or `deadline` (nil = as long as it takes): then returns what there is, with a
    /// problem for each category whose list did not arrive. `context` runs git, so it counts too.
    static func collect(_ context: @escaping @Sendable () -> ScanContext, engine: ScanEngine, deadline: Date?,
                        stopped: () -> Bool = { false }) -> CLIScanResult {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var items: [Category: [CleanItem]] = [:]
            var sizes: [String: Int64] = [:]
            var problems: [Category: String] = [:]
            let done = DispatchSemaphore(value: 0)

            func size(_ id: String, _ bytes: Int64) {
                lock.lock(); defer { lock.unlock() }
                sizes[id] = bytes
            }

            func apply(_ e: ScanEvent) {
                lock.lock(); defer { lock.unlock() }
                switch e {
                case .items(let c, let list): items[c] = list
                case .problem(let c, let why): problems[c] = why
                case .sizes(_, let s): sizes.merge(s) { a, _ in a }
                case .finished: break
                }
            }
        }
        let box = Box()
        var engine = engine
        engine.onSize = { box.size($0, $1) }
        let running = engine
        Task.detached(priority: .userInitiated) {
            for await e in running.events(context()) { box.apply(e) }
            box.done.signal()
        }
        // In short steps, so Ctrl-C (`stopped`) does not wait for the whole scan.
        var complete = false
        while true {
            let left = min(0.2, max(0, deadline?.timeIntervalSinceNow ?? 0.2))
            complete = box.done.wait(timeout: .now() + left) == .success
            if complete || left == 0 || stopped() { break }
        }
        box.lock.lock(); defer { box.lock.unlock() }
        // Walks that finished are not done again next time.
        if !complete { engine.walks?.save() }
        var problems = box.problems
        for c in Set(engine.scanners.map(\.category)) where box.items[c] == nil {
            problems[c] = "Listing did not finish in time."
        }
        let sizes: CLIScanResult.Sizes = !engine.measureSizes ? .none : complete ? .complete : .partial
        let items = Category.allCases.flatMap { c in
            (box.items[c] ?? []).map { item -> CleanItem in
                var i = item
                i.bytes = item.bytes ?? box.sizes[item.id]
                return i
            }
        }
        return CLIScanResult(items: items, problems: problems, sizes: sizes)
    }
}

/// `agent-sweeper scan --json`. Fields may be added; renaming or removing one needs a new `schemaVersion`.
struct CLIScanOutput: Codable, Equatable {
    struct Item: Codable, Equatable {
        var category: String
        /// `safe`, `review` or `keep`.
        var tier: Safety
        var title: String
        var path: String
        var repo: String?
        var bytes: Int64?
        var lastUsed: Date?
        var action: CleanAction.Kind?
        /// A sentence for people; it can change between versions.
        var reason: String
        /// May hold sign-ins or passwords (browser profiles).
        var sensitive: Bool?
    }
    struct Count: Codable, Equatable {
        var category: String
        var count = 0, safe = 0, review = 0, keep = 0
        /// Left out when sizes were not measured.
        var bytes: Int64?, safeBytes: Int64?, reviewBytes: Int64?
    }

    var schemaVersion = 1
    var command = "scan"
    var generatedAt: Date
    /// True in the development build.
    var devBuild: Bool?
    var summary: [Count]
    /// Largest first. Without `--all`: the 20 largest that can be cleaned (`keep` items left out).
    var items: [Item]
    /// How many items were found in all, listed above or not.
    var totalItems: Int
    var truncated: Bool
    /// `partial`: time ran out and some sizes are missing; `none`: not measured (`--no-sizes`).
    var sizes: CLIScanResult.Sizes
    /// Why a category's list may be incomplete, by category.
    var problems: [String: String]?

    static let shortList = 20

    init(_ result: CLIScanResult, categories: [Category], all: Bool, now: Date, devBuild: Bool) {
        generatedAt = now
        self.devBuild = devBuild ? true : nil
        summary = categories.map { c in
            var s = Count(category: CLIParser.name(c))
            for i in result.items where i.category == c {
                s.count += 1
                switch i.safety {
                case .safe: s.safe += 1
                case .review: s.review += 1
                case .keep: s.keep += 1
                }
            }
            if result.sizes != .none {
                func sum(_ tiers: Set<Safety>) -> Int64 {
                    result.items.reduce(0) { $1.category == c && tiers.contains($1.safety) ? $0 + ($1.bytes ?? 0) : $0 }
                }
                s.bytes = sum(Set(Safety.allCases)); s.safeBytes = sum([.safe]); s.reviewBytes = sum([.review])
            }
            return s
        }
        let sorted = result.items.sorted { ($0.bytes ?? -1, $1.path) > ($1.bytes ?? -1, $0.path) }
        let shown = all ? sorted : Array(sorted.filter { $0.safety != .keep }.prefix(Self.shortList))
        items = shown.map {
            Item(category: CLIParser.name($0.category), tier: $0.safety, title: $0.title, path: $0.path, repo: $0.repoPath,
                 bytes: $0.bytes, lastUsed: $0.lastUsed, action: $0.action?.kind, reason: $0.reason,
                 sensitive: $0.sensitive ? true : nil)
        }
        totalItems = result.items.count
        truncated = shown.count < result.items.count
        sizes = result.sizes
        problems = result.problems.isEmpty ? nil
            : Dictionary(uniqueKeysWithValues: result.problems.map { (CLIParser.name($0.key), $0.value) })
    }
}

/// `agent-sweeper history --json`, newest first.
struct CLIHistoryOutput: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var date: Date
        var category: String
        var path: String
        var action: CleanAction.Kind?
        var bytes: Int64?
        /// `done`, `skipped` or `failed`.
        var result: ExecutionResult
        var reason: String
        /// `manual`, `auto` or `cli`.
        var trigger: Trigger
        /// True: recorded by the development build, nothing changed on disk.
        var dryRun: Bool?
    }

    var schemaVersion = 1
    var command = "history"
    var entries: [Entry]
    var totalEntries: Int
    var truncated: Bool

    init(_ all: [HistoryEntry], everything: Bool) {
        let newest = all.reversed().map {
            Entry(date: $0.date, category: CLIParser.name($0.category), path: $0.path, action: $0.action, bytes: $0.bytes,
                  result: $0.result, reason: $0.reason, trigger: $0.trigger, dryRun: $0.dryRun)
        }
        entries = everything ? newest : Array(newest.prefix(CLIScanOutput.shortList))
        totalEntries = all.count
        truncated = entries.count < all.count
    }
}

struct CLIErrorOutput: Codable, Equatable {
    struct Detail: Codable, Equatable { var code: String; var message: String }
    var schemaVersion = 1
    var error: Detail
}
