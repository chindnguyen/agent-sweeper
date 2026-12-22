import Foundation

/// What `agent-sweeper scan` found.
struct CLIScanResult {
    var items: [CleanItem] = []
    var problems: [Category: String] = [:]
    /// False when some folders were still being measured when time ran out: their size is nil.
    var sizesComplete = true
}

enum CLIScanner {
    /// Agents stop a command after about two minutes. Sizes still missing by then are left out, and the
    /// walks already done are kept, so running the command again picks up from there.
    static let timeLimit: TimeInterval = 75

    /// Reads settings and scans; writes only `engine.walks`. Waits for every list, then for sizes until
    /// `deadline` (nil = as long as it takes).
    static func collect(_ ctx: ScanContext, engine: ScanEngine, deadline: Date?) -> CLIScanResult {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var items: [Category: [CleanItem]] = [:]
            var sizes: [String: Int64] = [:]
            var problems: [Category: String] = [:]
            let listed = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)

            func apply(_ e: ScanEvent, expected: Int) {
                lock.lock(); defer { lock.unlock() }
                switch e {
                case .items(let c, let list):
                    items[c] = list
                    if items.count == expected { listed.signal() }
                case .problem(let c, let why): problems[c] = why
                case .sizes(_, let s): sizes.merge(s) { a, _ in a }
                case .finished: break
                }
            }
        }
        let box = Box()
        let expected = Set(engine.scanners.map(\.category)).count
        guard expected > 0 else { return CLIScanResult() }
        let start = engine.walks?.mark() ?? 0
        Task.detached(priority: .userInitiated) {
            for await e in engine.events(ctx) { box.apply(e, expected: expected) }
            box.done.signal()
        }
        box.listed.wait()
        var complete = true
        if let deadline {
            complete = box.done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success
        } else {
            box.done.wait()
        }
        box.lock.lock(); defer { box.lock.unlock() }
        var sizes = box.sizes
        if !complete, let walks = engine.walks {
            sizes.merge(walks.measured(since: start)) { a, _ in a }
            walks.save()
        }
        let items = Category.allCases.flatMap { c in
            (box.items[c] ?? []).map { item -> CleanItem in
                var i = item
                i.bytes = item.bytes ?? sizes[item.id]
                return i
            }
        }
        return CLIScanResult(items: items, problems: box.problems, sizesComplete: complete)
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
        var bytes: Int64 = 0, safeBytes: Int64 = 0, reviewBytes: Int64 = 0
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
    /// False: some sizes are missing; run the same command again to finish them.
    var sizesComplete: Bool
    /// Why a category's list may be incomplete, by category.
    var problems: [String: String]?

    static let shortList = 20

    init(_ result: CLIScanResult, categories: [Category], all: Bool, now: Date, devBuild: Bool) {
        generatedAt = now
        self.devBuild = devBuild ? true : nil
        summary = categories.map { c in
            var s = Count(category: CLIParser.name(c))
            for i in result.items where i.category == c {
                let b = i.bytes ?? 0
                s.count += 1; s.bytes += b
                switch i.safety {
                case .safe: s.safe += 1; s.safeBytes += b
                case .review: s.review += 1; s.reviewBytes += b
                case .keep: s.keep += 1
                }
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
        sizesComplete = result.sizesComplete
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
