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
        /// The repo it belongs to, if any.
        var project: String?
        /// Worktrees: files that are not in git (`.env`, `node_modules/`), which go with it, and a digest.
        var loose: [String]?
        var looseDigest: String?

        var toTrash: Bool { kind == .trash }

        init?(_ i: CleanItem, loose: CLILooseFiles? = nil) {
            guard let action = i.action else { return nil }
            id = i.id; category = i.category; title = i.title; path = i.path; reason = i.reason
            kind = action.kind; paths = CLICleanSelector.touched(action); bytes = i.bytes; lastUsed = i.lastUsed
            project = i.repoPath
            self.loose = loose?.names
            looseDigest = loose?.digest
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

/// Files of a worktree that are not in git: those it ignores, and the agent settings a worktree may still
/// hold. Removing the worktree deletes them, so they are shown, and any change to them stops the removal.
struct CLILooseFiles: Equatable {
    var names: [String]
    var digest: String

    /// Entries looked at in one worktree; past this it is left alone.
    static let limit = 500_000

    /// nil when git could not say, or there is too much to compare.
    static func read(_ worktree: String, runner: CommandRunning, limit: Int = CLILooseFiles.limit) -> CLILooseFiles? {
        let r = Shell.git(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignored=traditional"], in: worktree, runner: runner)
        guard r.code == 0 else { return nil }
        let names = r.out.split(separator: "\0").filter { $0.hasPrefix("!! ") || $0.hasPrefix("?? ") }.map { String($0.dropFirst(3)) }.sorted()
        var hash = SHA256(), left = limit
        for name in names {
            // git shows only the top of an ignored folder; what is inside counts too.
            guard let stamp = stamp(worktree + "/" + name, left: &left) else { return nil }
            hash.update(data: Data((name + "\0" + stamp + "\n").utf8))
        }
        return CLILooseFiles(names: names, digest: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Count, total size and dates of everything at or below `path`; never follows a link.
    private static func stamp(_ path: String, left: inout Int) -> String? {
        guard let dup = strdup(path) else { return nil }
        defer { free(dup) }
        var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(fts) }
        var count = 0, newest: Int64 = 0
        var bytes: Int64 = 0, dates: Int64 = 0
        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            if info == FTS_DP { continue }
            guard info != FTS_DNR, info != FTS_ERR, info != FTS_NS, let st = e.pointee.fts_statp?.pointee else { return nil }
            left -= 1
            guard left >= 0 else { return nil }
            let time = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
            count += 1
            newest = max(newest, time)
            dates = dates &+ time
            bytes = bytes &+ Int64(st.st_size)
        }
        return "\(count) \(bytes) \(newest) \(dates)"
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

    /// Replaces a list with the same items made in the same folder. One with other items stays: another
    /// agent may have shown it, and a bare `--yes` must then ask which one is meant.
    func save(_ list: CLICleanList) throws {
        func content(_ l: CLICleanList) -> Set<String> { Set(l.items.map { "\($0.category.rawValue)|\($0.id)" }) }
        for old in load(now: list.created) where old.directory == list.directory && Set(old.named) == Set(list.named)
            && content(old) == content(list) { remove(old.code) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(list).write(to: url(list.code), options: .atomic)
    }

    /// After a no, or a new look that found nothing: what the same command showed here before is off the table.
    func removeAll(madeIn directory: String, named: [Category], now: Date) {
        for l in load(now: now) where l.directory == directory && Set(l.named) == Set(named) { remove(l.code) }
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
                throw none("list \(code) does not exist, was already used or replaced, or is older than 15 minutes. \(again)")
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
        /// Every folder removed, when there is more than `path`.
        var paths: [String]?
        /// `delete` (for good), `trash`, `gitWorktreeRemove` or `gitWorktreePrune` (both for good).
        var action: CleanAction.Kind?
        var bytes: Int64?
        var lastUsed: Date?
        var reason: String
        /// The repo it belongs to, if any.
        var project: String?
        /// Worktrees: files that are not in git, deleted with it.
        var looseFiles: [String]?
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
    /// True after a real clean. False for a list and for a dry run: nothing was deleted.
    var applied: Bool
    /// The development build only records what it would do.
    var dryRun: Bool?
    var summary: Summary
    var items: [Item]
    /// Safe items left out: something uses them right now, or that could not be checked.
    var leftOut: [Item]?
    var sizes: CLIScanResult.Sizes?
    var problems: [String: String]?
    var code: String?
    var expiresAt: Date?
    /// The command that cleans exactly this list.
    var next: String?

    /// A list.
    init(_ list: CLICleanList, leftOut: [Item], scan: CLIScanResult, saved: Bool, dryRun: Bool) {
        applied = false
        self.dryRun = dryRun ? true : nil
        var s = Summary()
        for i in list.items { s.add(toTrash: i.toTrash, i.bytes ?? 0) }
        summary = s
        items = list.items.map {
            Item(category: CLIParser.name($0.category), title: $0.title, path: $0.path, paths: $0.paths.count > 1 ? $0.paths : nil,
                 action: $0.kind, bytes: $0.bytes, lastUsed: $0.lastUsed, reason: $0.reason, project: $0.project,
                 looseFiles: $0.loose?.isEmpty == false ? $0.loose : nil)
        }
        self.leftOut = leftOut.isEmpty ? nil : leftOut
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
        applied = !dryRun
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
    /// Totals of `list`; a size nobody could measure is "?", not 0.
    private static func summary(_ list: [CLICleanOutput.Item]) -> [String] {
        let trash = list.filter { $0.action == .trash }, delete = list.filter { $0.action != .trash }
        func line(_ label: String, _ l: [CLICleanOutput.Item]) -> String {
            "  " + pad(label, 18) + pad(items(l.count), 11, right: true) + pad(bytes(total(l)), 10, right: true)
        }
        var out: [String] = []
        if !delete.isEmpty { out.append(line("Deleted for good", delete)) }
        if !trash.isEmpty { out.append(line("Moved to Trash", trash)) }
        return out + [line("Total", list)]
    }

    private static func row(_ size: Int64?, _ text: String) -> String { "  " + pad(bytes(size), 8, right: true) + "  " + text }

    private static func loose(_ i: CLICleanOutput.Item) -> String? { i.looseFiles.map { clean($0.joined(separator: ", ")) } }

    /// Folders that a build or an install makes again.
    private static let rebuilt: Set<String> = ["node_modules", ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", "dist", "build",
                                               ".build", "coverage", "target", "DerivedData", "__pycache__", ".pytest_cache"]

    /// The files that may matter by name, folders like `node_modules/` only counted. `--all` names them too.
    private static func shortLoose(_ i: CLICleanOutput.Item) -> String {
        guard let files = i.looseFiles else { return "" }
        let named = files.filter { !($0.hasSuffix("/") && rebuilt.contains(($0 as NSString).lastPathComponent)) }
        let hidden = files.count - named.count
        // Files (`.env`) before folders.
        var parts = (named.filter { !$0.hasSuffix("/") } + named.filter { $0.hasSuffix("/") }).map(clean)
        if hidden > 0 { parts.append((named.isEmpty ? "" : "+ ") + (hidden == 1 ? "1 build folder" : "\(hidden) build folders")) }
        return "  (not in git: " + parts.joined(separator: ", ") + ")"
    }

    /// `--all`: the item with every path and its reason.
    private static func full(_ i: CLICleanOutput.Item, home: String) -> [String] {
        var details = (i.paths ?? [i.path]).map { clean(Fmt.abbreviate($0, home: home)) }
        details.append(reason(i.reason, home: home))
        if let files = loose(i) { details.append("Also deletes files that are not in git: " + files) }
        return [row(i.bytes, clean(i.title) + (i.action == .trash ? "  (to Trash)" : ""))] + details.map { "            " + $0 }
    }

    /// nil when none of the sizes is known.
    private static func sum(_ sizes: [Int64?]) -> Int64? {
        let known = sizes.compactMap { $0 }
        return known.isEmpty ? nil : known.reduce(0, +)
    }
    private static func total(_ list: [CLICleanOutput.Item]) -> Int64? { sum(list.map(\.bytes)) }

    /// Items by project, the largest project first; an item without one stands under its own title. Two
    /// projects with one name show their paths.
    private static func byProject(_ list: [CLICleanOutput.Item], home: String) -> [(name: String, items: [CLICleanOutput.Item])] {
        let groups = Dictionary(grouping: list) { $0.project ?? $0.title }
        let names = Dictionary(grouping: groups.keys) { ($0 as NSString).lastPathComponent }
        return groups.sorted { a, b in
            let x = total(a.value) ?? -1, y = total(b.value) ?? -1
            return x != y ? x > y : a.key < b.key
        }.map { path, items in
            let name = (path as NSString).lastPathComponent
            return (clean(names[name]?.count == 1 ? name : Fmt.abbreviate(path, home: home)), items)
        }
    }

    /// Rows shown per category; what is left is counted in one more line.
    static let shortRows = 5

    /// One line per item, or per project for sessions. Worktrees are all shown, with the files that go
    /// with them: they cannot be got back.
    private static func short(_ list: [CLICleanOutput.Item], category: Category, home: String) -> [String] {
        if category == .worktrees {
            var out: [String] = []
            for g in byProject(list, home: home) {
                out.append("  " + g.name)
                for i in g.items { out.append(row(i.bytes, clean(i.title) + shortLoose(i))) }
            }
            return out
        }
        var rows: [(bytes: Int64?, count: Int, text: String)] = []
        if category == .sessions {
            for g in byProject(list, home: home) {
                rows.append((bytes: total(g.items), count: g.items.count, text: g.name + "  (\(items(g.items.count)))"))
            }
        } else {
            for i in list { rows.append((bytes: i.bytes, count: 1, text: clean(i.title))) }
        }
        // Not worth a line that only says "1 more".
        guard rows.count > shortRows + 1 else { return rows.map { row($0.bytes, $0.text) } }
        let rest = rows.dropFirst(shortRows)
        let more = category == .sessions ? "\(rest.count) more projects  (\(items(rest.reduce(0) { $0 + $1.count })))" : "\(rest.count) more"
        return rows.prefix(shortRows).map { row($0.bytes, $0.text) } + [row(sum(rest.map(\.bytes)), "… and " + more)]
    }

    private static func fate(_ list: [CLICleanOutput.Item]) -> String {
        let trash = list.filter { $0.action == .trash }.count
        return trash == 0 ? "deleted for good" : trash == list.count ? "to Trash" : "deleted for good or to Trash"
    }

    /// Short by default, so that the summary and the question are on one screen; `all` shows every item
    /// with its paths. What is not shown is always counted.
    static func cleanList(_ o: CLICleanOutput, named: [Category], all: Bool, home: String) -> String {
        var out: [String] = []
        if o.items.isEmpty { out += ["Nothing to clean.", ""] }
        for (name, category) in CLIParser.categoryNames {
            let list = o.items.filter { $0.category == name }
            guard !list.isEmpty else { continue }
            out.append("\(name.uppercased()): \(items(list.count)), \(bytes(total(list))), \(fate(list))")
            out += all ? list.flatMap { full($0, home: home) } : short(list, category: category, home: home)
            out.append("")
        }
        if let left = o.leftOut {
            out.append("Left out, in use or could not be checked: \(items(left.count))")
            let shown = all || left.count <= shortRows + 1 ? left.count : shortRows
            for i in left.prefix(shown) { out.append("  " + clean(i.title) + " (" + clean(i.reason) + ")") }
            if shown < left.count { out.append("  … and \(left.count - shown) more") }
        }
        for (c, why) in (o.problems ?? [:]).sorted(by: { $0.key < $1.key }) { out.append("Incomplete: \(c): \(clean(why))") }
        if !named.contains(.worktrees) { out.append("Git worktrees are not included. See them with: agent-sweeper clean worktrees") }
        if !all, !o.items.isEmpty || o.leftOut != nil {
            out.append("See every item and its path: agent-sweeper clean" + named.map { " " + CLIParser.name($0) }.joined() + " --all")
        }
        guard !o.items.isEmpty else { return out.joined(separator: "\n") }
        if out.last != "" { out.append("") }
        out.append("SUMMARY")
        out += summary(o.items)
        if o.sizes != .complete { out.append("  Some sizes (?) could not be measured in time.") }
        out.append(o.dryRun == true ? "Dry run (development build): nothing will be deleted." : "Nothing has been deleted yet.")
        if let next = o.next {
            out.append("")
            out.append("To clean exactly this list, within 15 minutes:")
            out.append("  " + next)
        }
        return out.joined(separator: "\n")
    }

    static func question(_ o: CLICleanOutput) -> String {
        let what = o.summary.count == 1 ? "this item" : "these \(o.summary.count) items"
        return "Clean \(what) (\(bytes(total(o.items))))? [y/N] "
    }

    static func cleanResult(_ o: CLICleanOutput, home: String) -> String {
        let s = o.summary, done = o.items.filter { $0.result == .done }
        var out = [(o.dryRun == true ? "DRY RUN, nothing was deleted. Would clean: " : "CLEANED: ")
            + "\(items(s.count)), \(bytes(done.isEmpty ? 0 : total(done)))"]
        if s.count > 0, o.dryRun != true {
            out += summary(done)
            if s.trash.count > 0 { out.append("  Space in the Trash is free once you empty it.") }
        }
        for (result, title) in [(ExecutionResult.failed, "FAILED"), (ExecutionResult.skipped, "SKIPPED")] {
            let list = o.items.filter { $0.result == result }
            guard !list.isEmpty else { continue }
            out.append("")
            out.append("\(title): \(items(list.count))")
            // Failures are all shown; many skips are only counted.
            let shown = result == .failed || list.count <= shortRows + 1 ? list.count : shortRows
            for i in list.prefix(shown) {
                out.append(row(i.bytes, clean(i.title) + ": " + clean(i.detail ?? "")))
                if result == .failed { out.append("            " + clean(Fmt.abbreviate(i.path, home: home))) }
            }
            if shown < list.count { out.append("  … and \(list.count - shown) more. See them with: agent-sweeper history --all") }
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
            // A handler, not SIG_IGN: git and ps would inherit that and could no longer be stopped.
            signal(s) { _ in }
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
        let latest = deadline.map { $0.addingTimeInterval(15) }
        let checked = Parallel.map(CLICleanSelector.select(scan.items, categories: Set(cats))) { i -> (CleanItem, CLILooseFiles?, String?) in
            guard let action = i.action else { return (i, nil, "No action") }
            if let why = using.reason(for: CLICleanSelector.mustBeUnused(i, action)) { return (i, nil, why) }
            guard case .gitWorktreeRemove(_, let path, _) = action else { return (i, nil, nil) }
            if let latest, Date() > latest { return (i, nil, "Not checked in time") }
            let loose = CLILooseFiles.read(path, runner: runner)
            return (i, loose, loose == nil ? "Could not check the files that are not in git" : nil)
        }
        let left = checked.compactMap { i, _, why in
            why.map { CLICleanOutput.Item(category: CLIParser.name(i.category), title: i.title, path: i.path, action: i.action?.kind,
                                          bytes: i.bytes, lastUsed: i.lastUsed, reason: $0) }
        }
        let found = checked.compactMap { i, loose, why in why == nil ? CLICleanList.Item(i, loose: loose) : nil }
        let order = Dictionary(uniqueKeysWithValues: CLIParser.categoryNames.enumerated().map { ($1.category, $0) })
        let items = found.sorted { a, b in
            let x = order[a.category] ?? 0, y = order[b.category] ?? 0
            return x != y ? x < y : a.bytes != b.bytes ? (a.bytes ?? -1) > (b.bytes ?? -1) : a.path < b.path
        }
        let now = Date()
        let list = CLICleanList(code: lists.newCode(now: now), created: now, directory: directory, named: o.categories,
                                categories: cats, items: items)
        let asks = ask != nil && !o.json
        var saved = false, saveProblem: String?
        if items.isEmpty {
            lists.removeAll(madeIn: directory, named: o.categories, now: now)
        } else if !asks {
            // A full disk is when this is needed most: show the list even if it cannot be kept.
            do { try lists.save(list); saved = true } catch {
                saveProblem = "Could not be saved for --yes (\(error.localizedDescription)). Run clean in a terminal instead."
            }
        }
        var output = CLICleanOutput(list, leftOut: left, scan: scan, saved: saved, dryRun: environment.actionGate.isDryRun)
        if let saveProblem { output.problems = (output.problems ?? [:]).merging(["list": saveProblem]) { a, _ in a } }
        out(o.json ? try Self.json(output) : CLIText.cleanList(output, named: o.categories, all: o.all, home: environment.home))
        guard asks, let ask, !items.isEmpty else { return .ok }

        let answer = ask(CLIText.question(output))
        guard ["y", "Y"].contains(answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""), list.isValid(Date()) else {
            lists.removeAll(madeIn: directory, named: o.categories, now: Date())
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
        // Lets AppKit catch up on apps opened or closed while the question waited.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let scan = scanForClean(cats, sizes: false, deadline: timeLimit.map { Date().addingTimeInterval($0) }, stopped: { stop.isStopped })
        let current = Dictionary(CLICleanSelector.select(scan.items, categories: Set(cats)).map { ("\($0.category.rawValue)|\($0.id)", $0) },
                                 uniquingKeysWith: { a, _ in a })
        var ready: [CleanItem] = []
        var refused: [Int: String] = [:]
        for (n, listed) in list.items.enumerated() {
            if stop.isStopped { refused[n] = "Stopped before this item"; continue }
            guard var now = current["\(listed.category.rawValue)|\(listed.id)"] else {
                refused[n] = scan.problems[listed.category] ?? "No longer safe to clean, or already gone"
                continue
            }
            if let why = listed.difference(now) { refused[n] = why; continue }
            now.bytes = listed.bytes   // measured for the list; not measured again
            ready.append(now)
        }

        let digests = Dictionary(list.items.map { ($0.id, $0.looseDigest) }, uniquingKeysWith: { a, _ in a })
        // Right before each removal, not once for all: the items before it may take minutes.
        let executor = makeExecutor(categories: Set(cats)) { [runner] item in
            guard case .gitWorktreeRemove(_, let path, _)? = item.action else { return nil }
            guard let listed = digests[item.id] ?? nil, CLILooseFiles.read(path, runner: runner)?.digest == listed else {
                return "Files that are not in git changed since it was listed"
            }
            return nil
        }
        // One history line per item, those refused here too.
        for (n, why) in refused.sorted(by: { $0.key < $1.key }) {
            _ = executor.execute([list.items[n].skipped], trigger: .cli, skipAll: why)
        }
        var lastNote = Date()
        var done = executor.execute(ready, trigger: .cli, stop: { stop.isStopped ? "Stopped before this item" : nil }) { n, item, outcome in
            guard outcome == nil else { return }
            // An app opened during a long run must be seen too.
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            // A sign of life in a long run, not a line per item.
            guard Date().timeIntervalSince(lastNote) >= 5 else { return }
            lastNote = Date()
            progress("Cleaning \(n + 1) of \(ready.count): \(CLIText.clean(item.title))")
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

    private func scanForClean(_ cats: [Category], sizes: Bool, deadline: Date?, stopped: () -> Bool = { false }) -> CLIScanResult {
        var engine = ScanEngine(categories: Set(cats))
        engine.measureSizes = sizes
        engine.sizeQoS = .utility
        if sizes { engine.walks = walkCache }
        let make = scanContext(cats)
        let context: @Sendable () -> ScanContext = {
            var c = make()
            c.keepsWorktreesInUse = false   // `clean` checks every item itself and names those left out
            return c
        }
        var r = CLIScanner.collect(context, engine: engine, deadline: deadline, stopped: stopped)
        addFolderProblems(&r, cats)
        return r
    }

    private func makeExecutor(categories: Set<Category>, lastCheck: @escaping (CleanItem) -> String?) -> Executor {
        let rechecker = DefaultRechecker(idleDays: settings.worktreeIdleDays, mergedIdleDays: settings.worktreeMergedIdleDays, runner: runner)
        let make = scanContext(Array(categories))
        // One context for the run: building it walks the project folders.
        var shared: ScanContext?
        ScanEngine(categories: categories).installRechecks(on: rechecker) {
            var c = shared ?? make()
            shared = c
            c.now = Date()
            return c
        }
        return Executor(policy: ExecutorPolicy(home: environment.home, projectFolders: projectFolders,
                                               autoCleanCategories: [], cliCategories: categories),
                        rechecker: rechecker, runningApps: runningApps, history: environment.historyStore, runner: runner,
                        fileOps: fileOps, environment: environment, inUse: inUse, lastCheck: lastCheck)
    }
}
