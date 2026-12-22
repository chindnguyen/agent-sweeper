import Foundation
import CryptoKit

// MARK: - The list

/// What `agent-sweeper clean` showed. `--yes` cleans from it, never from a new scan alone: only what was
/// on the list, and only what a new scan still finds, unchanged and still safe. What to do always comes
/// from the new scan; the file can only narrow it.
struct CLICleanList: Codable, Equatable {
    struct Item: Codable, Equatable {
        var id: String
        var category: Category
        var title: String
        var path: String
        var reason: String
        var kind: CleanAction.Kind
        /// Folders the action removes.
        var paths: [String]
        var bytes: Int64?
        var lastUsed: Date?
        /// Worktrees: files git ignores (`.env`, `node_modules/`), which go with it, and a digest of them.
        var ignored: [String]?
        var ignoredDigest: String?

        var toTrash: Bool { kind == .trash }

        init?(_ i: CleanItem, ignored: CLIIgnoredFiles? = nil) {
            guard let action = i.action else { return nil }
            id = i.id; category = i.category; title = i.title; path = i.path; reason = i.reason
            kind = action.kind; paths = CLICleanSelector.touched(action); bytes = i.bytes; lastUsed = i.lastUsed
            self.ignored = ignored?.names
            ignoredDigest = ignored?.digest
        }

        /// Why the item as it is now is not what was listed, or nil when it is.
        func difference(_ now: CleanItem) -> String? {
            guard let action = now.action, action.kind == kind, CLICleanSelector.touched(action) == paths else {
                return "Changed since it was listed"
            }
            if let used = now.lastUsed, lastUsed.map({ used.timeIntervalSince($0) > 1 }) ?? true { return "Used since it was listed" }
            return nil
        }

        /// For the history line of an item that is skipped before the Executor sees it.
        var skipped: CleanItem {
            CleanItem(id: id, category: category, title: title, path: path, safety: .keep, reason: reason,
                      bytes: bytes, lastUsed: lastUsed, action: nil)
        }
    }

    static let lifetime: TimeInterval = 15 * 60

    var code: String
    var created: Date
    /// The folder the command ran in.
    var directory: String
    /// Categories typed; empty = the default ones.
    var named: [Category]
    /// Categories listed.
    var categories: [Category]
    var items: [Item]

    var expires: Date { created.addingTimeInterval(Self.lifetime) }
    func isValid(_ now: Date) -> Bool { now < expires && created <= now.addingTimeInterval(60) }
}

/// Files of a worktree that git ignores. `git worktree remove` deletes them without a word, so they are
/// shown, and one that changed afterwards stops the removal.
struct CLIIgnoredFiles: Equatable {
    var names: [String]
    var digest: String

    /// nil when git could not say.
    static func read(_ worktree: String, runner: CommandRunning) -> CLIIgnoredFiles? {
        let r = Shell.git(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignored=traditional"], in: worktree, runner: runner)
        guard r.code == 0 else { return nil }
        let names = r.out.split(separator: "\0").filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }.sorted()
        let stamps = names.map { name -> String in
            // A folder's own date: what changes deeper down (a build cache) is not looked at.
            let a = try? FileManager.default.attributesOfItem(atPath: worktree + "/" + name)
            let date = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(name)\0\(date)\0\(name.hasSuffix("/") ? 0 : (a?[.size] as? Int64 ?? 0))"
        }
        let digest = SHA256.hash(data: Data(stamps.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
        return CLIIgnoredFiles(names: names, digest: digest)
    }
}

/// Lists waiting for `--yes`: one file each, in the app's data folder.
struct CLIListStore {
    var folder: URL

    private func url(_ code: String) -> URL { folder.appendingPathComponent(code + ".json") }

    static func isCode(_ s: String) -> Bool {
        s.count == 4 && s.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Lists still valid; expired and unreadable ones are removed.
    func load(now: Date) -> [CLICleanList] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        return names.compactMap { name in
            let code = (name as NSString).deletingPathExtension
            guard name.hasSuffix(".json"), Self.isCode(code) else { return nil }
            guard let d = try? Data(contentsOf: url(code)), let l = try? JSONDecoder().decode(CLICleanList.self, from: d),
                  l.code == code, l.isValid(now) else { remove(code); return nil }
            return l
        }
    }

    /// Replaces an older list made in the same folder for the same categories.
    func save(_ list: CLICleanList) throws {
        for old in load(now: list.created) where old.directory == list.directory && Set(old.named) == Set(list.named) { remove(old.code) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(list).write(to: url(list.code), options: .atomic)
    }

    func remove(_ code: String) {
        guard Self.isCode(code) else { return }
        try? FileManager.default.removeItem(at: url(code))
    }

    func newCode(now: Date) -> String {
        let taken = Set(load(now: now).map(\.code))
        while true {
            let c = String(format: "%04x", UInt32.random(in: 0...0xffff))
            if !taken.contains(c) { return c }
        }
    }

    /// The list `--yes` means. Without a code: the only one made in this folder, for the categories typed
    /// (if any). Two of them, or one from another folder, need the code: nobody cleans an unseen list.
    static func pick(_ lists: [CLICleanList], code: String?, named: [Category], directory: String) throws -> CLICleanList {
        func none(_ m: String) -> CLIError { CLIError(exit: .needsList, code: "no_list", message: m) }
        let again = "Run: agent-sweeper clean" + named.map { " " + CLIParser.name($0) }.joined()
        let fits = lists.filter { named.isEmpty || Set($0.named) == Set(named) }
        if let code {
            guard let l = lists.first(where: { $0.code == code }) else {
                throw none("list \(code) does not exist, was already used or is older than 15 minutes. \(again)")
            }
            guard fits.contains(l) else { throw none("list \(code) is for other categories. \(again)") }
            return l
        }
        let here = fits.filter { $0.directory == directory }
        guard let l = here.first else { throw none("there is no list to clean yet, or it is older than 15 minutes. \(again)") }
        guard here.count == 1 else {
            throw CLIError(exit: .needsList, code: "several_lists", message: "several lists are waiting; add the code: "
                + here.map { "agent-sweeper clean --yes \($0.code)" }.joined(separator: " or "))
        }
        return l
    }
}

// MARK: - Output

/// `agent-sweeper clean --json`, before and after. Fields may be added; renaming or removing one needs a
/// new `schemaVersion`.
struct CLICleanOutput: Codable, Equatable {
    struct Item: Codable, Equatable {
        var category: String
        var title: String
        var path: String
        /// `delete` (for good), `trash`, `gitWorktreeRemove` or `gitWorktreePrune` (both for good).
        var action: CleanAction.Kind?
        var bytes: Int64?
        var lastUsed: Date?
        var reason: String
        /// Worktrees: files git ignores, deleted with it.
        var ignoredFiles: [String]?
        /// After cleaning: `done`, `skipped` or `failed`, and why.
        var result: ExecutionResult?
        var detail: String?
    }
    struct Total: Codable, Equatable { var count = 0; var bytes: Int64 = 0 }
    /// Before: what would be cleaned. After: what was (`done` items only).
    struct Summary: Codable, Equatable {
        var count = 0
        var bytes: Int64 = 0
        var delete = Total(), trash = Total()
        var skipped: Int?, failed: Int?

        mutating func add(toTrash: Bool, _ b: Int64) {
            count += 1; bytes += b
            if toTrash { trash.count += 1; trash.bytes += b } else { delete.count += 1; delete.bytes += b }
        }
    }

    var schemaVersion = 1
    var command = "clean"
    /// False: only a list, nothing was deleted.
    var applied: Bool
    /// The development build only records what it would do.
    var dryRun: Bool?
    var summary: Summary
    var items: [Item]
    /// Safe items left out because something uses them right now.
    var inUse: [Item]?
    var sizes: CLIScanResult.Sizes?
    var problems: [String: String]?
    var code: String?
    var expiresAt: Date?
    /// The command that cleans exactly this list.
    var next: String?

    /// A list.
    init(_ list: CLICleanList, inUse: [Item], scan: CLIScanResult, saved: Bool, dryRun: Bool) {
        applied = false
        self.dryRun = dryRun ? true : nil
        var s = Summary()
        for i in list.items { s.add(toTrash: i.toTrash, i.bytes ?? 0) }
        summary = s
        items = list.items.map {
            Item(category: CLIParser.name($0.category), title: $0.title, path: $0.path, action: $0.kind, bytes: $0.bytes,
                 lastUsed: $0.lastUsed, reason: $0.reason, ignoredFiles: $0.ignored?.isEmpty == false ? $0.ignored : nil)
        }
        self.inUse = inUse.isEmpty ? nil : inUse
        sizes = scan.sizes
        problems = scan.problems.isEmpty ? nil : Dictionary(uniqueKeysWithValues: scan.problems.map { (CLIParser.name($0.key), $0.value) })
        if saved, !list.items.isEmpty {
            code = list.code
            expiresAt = list.expires
            next = "agent-sweeper clean --yes \(list.code)"
        }
    }

    /// A result: each listed item with its outcome.
    init(_ results: [(item: CLICleanList.Item, result: ExecutionResult, detail: String)], dryRun: Bool) {
        applied = true
        self.dryRun = dryRun ? true : nil
        var s = Summary()
        for r in results where r.result == .done { s.add(toTrash: r.item.toTrash, r.item.bytes ?? 0) }
        s.skipped = results.filter { $0.result == .skipped }.count
        s.failed = results.filter { $0.result == .failed }.count
        summary = s
        items = results.map {
            Item(category: CLIParser.name($0.item.category), title: $0.item.title, path: $0.item.path, action: $0.item.kind,
                 bytes: $0.item.bytes, lastUsed: $0.item.lastUsed, reason: $0.item.reason, result: $0.result, detail: $0.detail)
        }
    }
}

extension CLIText {
    private static func summary(_ s: CLICleanOutput.Summary) -> [String] {
        func line(_ label: String, _ n: Int, _ b: Int64) -> String {
            "  " + pad(label, 18) + pad(items(n), 11, right: true) + pad(bytes(b), 10, right: true)
        }
        return [line("Deleted for good", s.delete.count, s.delete.bytes), line("Moved to Trash", s.trash.count, s.trash.bytes),
                line("Total", s.count, s.bytes)]
    }

    private static func row(_ i: CLICleanOutput.Item, home: String, note: String) -> [String] {
        ["  " + pad(bytes(i.bytes), 8, right: true) + "  " + clean(i.title) + (i.action == .trash ? "  (to Trash)" : ""),
         "            " + clean(Fmt.abbreviate(i.path, home: home)), "            " + clean(note)]
    }

    /// The whole list, always: nobody should say yes to something that was not shown.
    static func cleanList(_ o: CLICleanOutput, worktreesNamed: Bool, home: String) -> String {
        var out: [String] = []
        if o.items.isEmpty {
            out.append("Nothing to clean.")
        } else {
            for c in CLIParser.categoryNames.map(\.name) {
                let list = o.items.filter { $0.category == c }
                guard !list.isEmpty else { continue }
                out.append("\(c.uppercased()): \(items(list.count)), \(bytes(list.reduce(0) { $0 + ($1.bytes ?? 0) }))")
                for i in list {
                    out += row(i, home: home, note: i.reason)
                    if let f = i.ignoredFiles {
                        out.append("            Also deletes files git ignores: " + clean(f.joined(separator: ", ")))
                    }
                }
                out.append("")
            }
            out.append("SUMMARY")
            out += summary(o.summary)
            if o.sizes != .complete { out.append("  Some sizes (?) could not be measured in time.") }
            out.append("")
            out.append(o.dryRun == true ? "Dry run (development build): nothing will be deleted." : "Nothing has been deleted yet.")
        }
        if let used = o.inUse {
            out.append("Left out, in use right now:")
            for i in used { out.append("  " + clean(i.title) + " (" + clean(i.reason) + ")") }
        }
        for (c, why) in (o.problems ?? [:]).sorted(by: { $0.key < $1.key }) { out.append("Incomplete: \(c): \(clean(why))") }
        if !worktreesNamed { out.append("Git worktrees are not included. See them with: agent-sweeper clean worktrees") }
        if let next = o.next {
            out.append("")
            out.append("To clean exactly this list, within 15 minutes:")
            out.append("  " + next)
        }
        return out.joined(separator: "\n")
    }

    static func question(_ o: CLICleanOutput) -> String {
        let what = o.summary.count == 1 ? "this item" : "these \(o.summary.count) items"
        return "Clean \(what) (\(bytes(o.summary.bytes)))? [y/N] "
    }

    static func cleanResult(_ o: CLICleanOutput, home: String) -> String {
        let s = o.summary
        var out = [(o.dryRun == true ? "DRY RUN, nothing was deleted. Would clean: " : "CLEANED: ") + "\(items(s.count)), \(bytes(s.bytes))"]
        if s.count > 0 {
            out += summary(s)
            if s.trash.count > 0, o.dryRun != true { out.append("  Space in the Trash is free once you empty it.") }
        }
        for (result, title) in [(ExecutionResult.failed, "FAILED"), (ExecutionResult.skipped, "SKIPPED")] {
            let list = o.items.filter { $0.result == result }
            guard !list.isEmpty else { continue }
            out.append("")
            out.append("\(title): \(items(list.count))")
            for i in list { out += row(i, home: home, note: i.detail ?? "") }
        }
        return out.joined(separator: "\n")
    }
}

// MARK: - Stopping

/// Ctrl-C or a caller that gives up: finish the item being cleaned, then stop and report.
final class CLIStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var sources: [DispatchSourceSignal] = []

    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func stop() { lock.lock(); stopped = true; lock.unlock() }

    func listen() {
        for s in [SIGINT, SIGTERM, SIGHUP] {
            signal(s, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
            source.setEventHandler { [weak self] in self?.stop() }
            source.resume()
            sources.append(source)
        }
    }

    func finish() {
        for s in sources { s.cancel() }
        sources = []
        for s in [SIGINT, SIGTERM, SIGHUP] { signal(s, SIG_DFL) }
    }
}

// MARK: - The command

extension CLI {
    static let defaultClean: [Category] = [.caches, .build, .sessions]

    var lists: CLIListStore { CLIListStore(folder: environment.dataDirectory.appendingPathComponent("cli-lists", isDirectory: true)) }
    /// The file `ProcessLock.autoCleanURL` names, under this environment's folder.
    var lockURL: URL { environment.applicationSupport.appendingPathComponent(ProcessLock.autoCleanURL.lastPathComponent) }

    func clean(_ o: CLICommand.Clean) throws -> CLIExit {
        if o.yes { return try cleanSaved(o) }
        let cats = try cleanCategories(o.categories)
        let deadline = timeLimit.map { Date().addingTimeInterval($0) }
        progress("Looking for what can be cleaned. The first time can take a few minutes…")
        let scan = scanForClean(cats, sizes: true, deadline: deadline)
        // Read once for the whole list; each item is checked again right before it is cleaned.
        let using = inUse.snapshot()
        var used: [CLICleanOutput.Item] = []
        let found = CLICleanSelector.select(scan.items, categories: Set(cats)).compactMap { i -> CLICleanList.Item? in
            guard let action = i.action else { return nil }
            var why = using.reason(for: CLICleanSelector.touched(action))
            var ignored: CLIIgnoredFiles?
            if why == nil, case .gitWorktreeRemove(_, let path, _) = action {
                ignored = CLIIgnoredFiles.read(path, runner: runner)
                if ignored == nil { why = "Could not read the files git ignores" }
            }
            if let why {
                used.append(.init(category: CLIParser.name(i.category), title: i.title, path: i.path, action: action.kind,
                                  bytes: i.bytes, lastUsed: i.lastUsed, reason: why))
                return nil
            }
            return CLICleanList.Item(i, ignored: ignored)
        }
        let order = Dictionary(uniqueKeysWithValues: CLIParser.categoryNames.enumerated().map { ($1.category, $0) })
        let items = found.sorted { a, b in
            let x = order[a.category] ?? 0, y = order[b.category] ?? 0
            return x != y ? x < y : (a.bytes ?? -1) != (b.bytes ?? -1) ? (a.bytes ?? -1) > (b.bytes ?? -1) : a.path < b.path
        }
        let now = Date()
        let list = CLICleanList(code: lists.newCode(now: now), created: now, directory: directory, named: o.categories,
                                categories: cats, items: items)
        let asks = ask != nil && !o.json
        if !asks, !items.isEmpty { try lists.save(list) }
        let output = CLICleanOutput(list, inUse: used, scan: scan, saved: !asks, dryRun: environment.actionGate.isDryRun)
        out(o.json ? try Self.json(output) : CLIText.cleanList(output, worktreesNamed: cats.contains(.worktrees), home: environment.home))
        guard asks, let ask, !items.isEmpty else { return .ok }

        let answer = ask(CLIText.question(output))
        guard ["y", "Y"].contains(answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""), list.isValid(Date()) else {
            out("Nothing was deleted.")
            return .ok
        }
        return try locked { try apply(list, json: false) }
    }

    /// `--yes`. The list is used up only once the lock is held, so it survives "another clean is running".
    private func cleanSaved(_ o: CLICommand.Clean) throws -> CLIExit {
        try locked {
            let list = try CLIListStore.pick(lists.load(now: Date()), code: o.code, named: o.categories, directory: directory)
            lists.remove(list.code)
            return try apply(list, json: o.json)
        }
    }

    private func locked(_ body: () throws -> CLIExit) throws -> CLIExit {
        do {
            return try ProcessLock.runExclusively(at: lockURL, body)
        } catch ProcessLock.Failure.busy {
            throw CLIError(exit: .busy, code: "busy", message: "Agent Sweeper is already cleaning; try again when it is done")
        } catch ProcessLock.Failure.unavailable {
            throw CLIError(exit: .failed, code: "no_lock", message: "cannot create \(lockURL.path), which keeps two cleans apart")
        }
    }

    /// The categories to clean: only those the command line may touch and that are on in Settings.
    func cleanCategories(_ named: [Category]) throws -> [Category] {
        if let no = named.first(where: { CLICleanSelector.actions[$0] == nil }) {
            throw CLIError(exit: .notAllowed, code: "not_cleanable",
                           message: "\(CLIParser.name(no)) can only be cleaned in the app. From here: caches, build, sessions, worktrees")
        }
        if named.isEmpty { return Self.defaultClean.filter(settings.enabledCategories.contains) }
        return try categories(named)
    }

    private func apply(_ list: CLICleanList, json: Bool) throws -> CLIExit {
        let stop = CLIStop()
        if handlesSignals { stop.listen() }
        defer { if handlesSignals { stop.finish() } }
        let cats = list.categories.filter { CLICleanSelector.actions[$0] != nil && settings.enabledCategories.contains($0) }
        progress("Checking the list again…")
        let scan = scanForClean(cats, sizes: false, deadline: timeLimit.map { Date().addingTimeInterval($0) })
        let current = Dictionary(CLICleanSelector.select(scan.items, categories: Set(cats)).map { ("\($0.category.rawValue)|\($0.id)", $0) },
                                 uniquingKeysWith: { a, _ in a })
        var ready: [CleanItem] = []
        var refused: [Int: String] = [:]
        for (n, listed) in list.items.enumerated() {
            guard var now = current["\(listed.category.rawValue)|\(listed.id)"] else {
                refused[n] = scan.problems[listed.category] ?? "No longer safe to clean, or already gone"
                continue
            }
            if let why = listed.difference(now) { refused[n] = why; continue }
            if case .gitWorktreeRemove(_, let path, _)? = now.action,
               CLIIgnoredFiles.read(path, runner: runner)?.digest != listed.ignoredDigest {
                refused[n] = "Files git ignores changed since it was listed"
                continue
            }
            now.bytes = listed.bytes   // measured for the list; not measured again
            ready.append(now)
        }

        let executor = makeExecutor(categories: Set(cats))
        // One history line per item, those refused here too.
        for (n, why) in refused.sorted(by: { $0.key < $1.key }) {
            _ = executor.execute([list.items[n].skipped], trigger: .cli, skipAll: why)
        }
        var done = executor.execute(ready, trigger: .cli, stop: { stop.isStopped ? "Stopped before this item" : nil }) { n, item, outcome in
            if outcome == nil { progress("Cleaning \(n + 1) of \(ready.count): \(CLIText.clean(item.title))") }
        }.makeIterator()
        let results = list.items.enumerated().map { n, listed -> (item: CLICleanList.Item, result: ExecutionResult, detail: String) in
            if let why = refused[n] { return (listed, .skipped, why) }
            guard let r = done.next() else { return (listed, .failed, "No result") }
            return (listed, r.result, r.reason)
        }
        let output = CLICleanOutput(results, dryRun: executor.gate.isDryRun)
        out(json ? try Self.json(output) : CLIText.cleanResult(output, home: environment.home))
        return (output.summary.failed ?? 0) > 0 ? .failed : .ok
    }

    private func scanForClean(_ cats: [Category], sizes: Bool, deadline: Date?) -> CLIScanResult {
        var engine = ScanEngine(categories: Set(cats))
        engine.measureSizes = sizes
        engine.sizeQoS = .utility
        if sizes { engine.walks = walkCache }
        var r = CLIScanner.collect(cleanContext(), engine: engine, deadline: deadline)
        addFolderProblems(&r, cats)
        return r
    }

    /// As for a scan, but the caller's environment has no say in what counts as a cache.
    private func cleanContext() -> @Sendable () -> ScanContext {
        let base = scanContext()
        return { var c = base(); c.environment = [:]; return c }
    }

    private func makeExecutor(categories: Set<Category>) -> Executor {
        let rechecker = DefaultRechecker(idleDays: settings.worktreeIdleDays, mergedIdleDays: settings.worktreeMergedIdleDays, runner: runner)
        let make = cleanContext()
        // One context for the run: building it walks the project folders.
        var shared: ScanContext?
        ScanEngine(categories: categories).installRechecks(on: rechecker) {
            var c = shared ?? make()
            shared = c
            c.now = Date()
            return c
        }
        return Executor(policy: ExecutorPolicy(home: environment.home, projectFolders: settings.projectFolders.map(\.path),
                                               autoCleanCategories: [], cliCategories: categories),
                        rechecker: rechecker, runningApps: runningApps, history: environment.historyStore, runner: runner,
                        fileOps: fileOps, environment: environment, inUse: inUse)
    }
}
