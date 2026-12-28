import Darwin
import Foundation

// Temporary files that Claude Code and Xcode leave behind until macOS clears them. They have no category
// of their own: `AgentDataScanner` lists the first and `DerivedDataScanner` the second.

enum TempFolders {
    /// Where Claude Code keeps each session's temporary files: `/private/tmp/claude-<uid>`. Only for the real
    /// home: a fake HOME must never show, or touch, what belongs to this Mac.
    static func claude(home: String) -> String? {
        home == NSHomeDirectory() ? "/private/tmp/claude-\(getuid())" : nil
    }

    /// The user's own temporary folder (`/private/var/folders/<x>/<y>/T`), asked of macOS and not of `$TMPDIR`.
    static func user(home: String) -> String? {
        guard home == NSHomeDirectory() else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard n > 0, n <= buffer.count, let path = FS.realpath(String(cString: buffer)),
              path.hasPrefix("/private/var/folders/") else { return nil }
        return path
    }

    /// A real folder (not a link) owned by the current user.
    static func isOwnFolder(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid()
    }
}

/// What uses a temporary folder right now, from one read of the user's processes: `ProcessInUseChecker` (working
/// folder, program, command line) plus every open file, because a child of a session often only writes there.
struct TempFolderUse {
    let table: ProcessTable
    private let inUse: InUseChecking
    private let open: [(name: String, path: String)]
    /// False when the processes could not be read: then everything counts as in use.
    private let isKnown: Bool

    /// `root`: only open files below it are noted.
    init(_ ctx: ScanContext, root: String) {
        inUse = ProcessInUseChecker(runner: ctx.runner, details: ctx.processDetails).snapshot()
        table = ProcessTable.read(runner: ctx.runner)
        isKnown = table.entries[getpid()] != nil
        let table = self.table, me = getpid()
        open = table.entries.values.filter { $0.pid != me && !table.isDescendant($0.pid, of: [me]) }.flatMap { e in
            ctx.processDetails.openFiles(e.pid).filter { $0.hasPrefix(root + "/") }
                .map { (ProcessInUseChecker.name(table.chain(from: e.pid)), $0) }
        }
    }

    func reason(for paths: [String]) -> String? {
        guard isKnown else { return L("Could not check what is running") }
        if let why = inUse.reason(for: paths) { return why }
        let user = open.first { o in paths.contains { o.path == $0 || o.path.hasPrefix($0 + "/") } }
        return user.map { L("In use by \($0.name)") }
    }
}

// MARK: - Claude Code

/// SPEC §5.6. What Claude Code sessions leave in `/private/tmp/claude-<uid>`: scratchpads and the output of
/// background tasks. Always `review`, because it may hold results nobody copied out, and `trash`.
enum ClaudeTempFiles {
    /// Folders nothing was written to for this long are worth looking at. macOS seems to clear `/tmp` at a
    /// restart, so the 30 days used elsewhere would rarely be reached.
    static let idleDays = 3
    /// Smaller folders are not listed: there is one for every session.
    static let minBytes: Int64 = 1_000_000

    /// The two layouts Claude Code uses. Everything else in there (`bash-edit-diff`…) is left alone.
    enum Folder: Equatable {
        /// `<root>/<working folder as dashes>/<session id>`
        case session(id: String, project: String)
        /// `<root>/s/<digits>`: only the transcript of its session tells which one that is.
        case numbered(String)
    }

    static func folder(_ path: String) -> Folder? {
        guard let c = FS.components(path), c.count >= 4 else { return nil }
        let top = c[c.count - 3], parent = c[c.count - 2], name = c[c.count - 1]
        guard top.hasPrefix("claude-"), top.count > 7, isDigits(top.dropFirst(7)) else { return nil }
        if parent == "s" { return name.count >= 8 && isDigits(name) ? .numbered(name) : nil }
        return UUID(uuidString: name) != nil ? .session(id: name.lowercased(), project: parent) : nil
    }

    private static func isDigits<S: StringProtocol>(_ s: S) -> Bool { !s.isEmpty && s.utf8.allSatisfy { (48...57).contains($0) } }

    /// Any process that may be a Claude Code session, more widely than `RunningClassifier.agentCLI`: the native
    /// install runs `~/.local/share/claude/versions/<version>`, and the Agent SDK brings its own copy. One too many
    /// only keeps files longer.
    static func isClaudeCode(args: String, program: String?) -> Bool {
        if RunningClassifier.agentCLI(args) == "Claude Code" { return true }
        let text = (args + " " + (program ?? "")).lowercased()
        return ["/claude/versions/", "claude-agent-sdk", "claude-code/"].contains { text.contains($0) }
    }

    /// Claude Code cuts long folder names at 200 characters and adds a hash: only the first 200 are compared.
    static func projectKey(_ name: String) -> String { String(name.lowercased().prefix(200)) }

    /// An accent can be one character or two on disk, and then gives one dash or a letter and a dash.
    static func projectNames(_ folder: String) -> Set<String> {
        Set([folder, folder.precomposedStringWithCanonicalMapping, folder.decomposedStringWithCanonicalMapping]
            .map { projectKey(DesktopSessionList.folderName($0)) })
    }

    /// The session a folder belongs to, as far as its transcripts tell.
    struct Owner {
        var ids: Set<String> = []
        /// The names its working folders can have in here. Transcripts of one project share a folder with such a name.
        var projects: Set<String> = []
        /// False when a transcript could not be read far enough to tell, too.
        var isKnown: Bool { !ids.isEmpty && !isUncertain }
        private var isUncertain: Bool

        /// `cwds`: every working folder its transcripts name; nil = could not tell them all.
        init(_ folder: Folder, transcripts: [String], cwds: [String]?) {
            isUncertain = cwds == nil
            if case .session(let id, let project) = folder { ids = [id]; projects = [ClaudeTempFiles.projectKey(project)] }
            for t in transcripts {
                ids.insert(((t as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased())
                projects.insert(ClaudeTempFiles.projectKey(((t as NSString).deletingLastPathComponent as NSString).lastPathComponent))
            }
            for c in cwds ?? [] { projects.formUnion(ClaudeTempFiles.projectNames(c)) }
        }
    }

    /// What is running now, from one read.
    struct Usage {
        /// `projects`: the names its working folder can have in here; nil when that folder is unknown.
        struct Session { var id: String?; var start: Date?; var projects: Set<String>? }
        var sessions: [Session]
        var use: TempFolderUse

        init(_ ctx: ScanContext, root: String) {
            use = TempFolderUse(ctx, root: root)
            sessions = use.table.entries.values.filter {
                ClaudeTempFiles.isClaudeCode(args: $0.args, program: ctx.processDetails.executablePath($0.pid))
            }.map { e in
                Session(id: RunningClassifier.resumeID(e.args), start: ctx.processDetails.startTime(e.pid),
                        projects: ctx.processDetails.workingDirectory(e.pid).map(ClaudeTempFiles.projectNames))
            }
        }

        /// Why the folder must stay, or nil. Claude Code itself holds no file open in it and seldom names its
        /// session on the command line, so a running session that could be this one counts as this one.
        func reason(path: String, owner: Owner, lastUsed: Date?) -> String? {
            if let why = use.reason(for: [path]) { return why }
            let mayUse = sessions.contains { s in
                // Written to since that process started: it may be its session, also when the command line names
                // another (`/clear` starts a new one).
                guard let start = s.start, let lastUsed, lastUsed < start else { return true }
                // Nothing written since: a session reopened a moment ago. Its command line may still name the one
                // it started with (`/resume`), so any session of the project counts.
                return s.id.map(owner.ids.contains) == true || s.projects.map { !$0.isDisjoint(with: owner.projects) } ?? true
            }
            if mayUse { return L("A running Claude Code session may be using it") }
            return owner.isKnown || sessions.isEmpty ? nil : L("Could not tell which Claude Code session it belongs to")
        }
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        guard let root = ctx.claudeTempDir, TempFolders.isOwnFolder(root) else { return [] }
        let paths = ScanUtil.list(root).filter { TempFolders.isOwnFolder(root + "/" + $0) }
            .flatMap { p in ScanUtil.list(root + "/" + p).map { root + "/" + p + "/" + $0 } }
            .filter { folder($0) != nil }
        guard !paths.isEmpty else { return [] }
        let usage = Usage(ctx, root: root), transcripts = ClaudeTranscripts(ctx, root: root, for: paths)
        return paths.compactMap { item($0, ctx, usage: usage, transcripts: transcripts) }
    }

    static func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        guard let root = ctx.claudeTempDir else { return .gone }
        return ScanUtil.recheckPath(item) {
            Self.item($0, ctx, usage: Usage(ctx, root: root), transcripts: ClaudeTranscripts(ctx, root: root, for: [$0]))
        }
    }

    static func item(_ path: String, _ ctx: ScanContext, usage: Usage, transcripts all: ClaudeTranscripts) -> CleanItem? {
        guard let root = ctx.claudeTempDir, path.hasPrefix(root + "/"), let folder = Self.folder(path),
              TempFolders.isOwnFolder(root), TempFolders.isOwnFolder((path as NSString).deletingLastPathComponent),
              TempFolders.isOwnFolder(path), !ScanUtil.isNearlyEmpty(path, limit: minBytes) else { return nil }
        let name = (path as NSString).lastPathComponent
        let transcripts = all.of(folder)
        let lastUsed = ([FS.newestMtimeInTree(path)] + transcripts.map(FS.mtime)).compactMap { $0 }.max()
        let cwd = transcripts.lazy.compactMap { SessionScanner.cwd(fromTranscript: $0) }.first
        let project = cwd.map { ($0 as NSString).lastPathComponent }
        let title: String
        switch folder {
        case .session(_, let dashes): title = (project ?? dashes) + " · " + String(name.prefix(8))
        case .numbered: title = project.map { $0 + " · " + name } ?? L("Scratchpad \(name)")
        }
        var item = CleanItem(id: path, category: .agentData, title: title, path: path,
                             repoPath: cwd.flatMap(RepoIndex.repoRoot(for:)),
                             safety: .keep, reason: "", bytes: nil, lastUsed: lastUsed, action: nil)
        var cwds: [String]? = cwd.map { [$0] } ?? []
        if !usage.sessions.isEmpty {
            // Claude Desktop goes on with a session in a new worktree when the first one was removed.
            for t in transcripts { cwds = SessionScanner.recentCwds(fromTranscript: t).flatMap { c in cwds.map { $0 + c } } }
            if case .numbered = folder, !all.allRead { cwds = nil }
        }
        if let why = usage.reason(path: path, owner: Owner(folder, transcripts: transcripts, cwds: cwds), lastUsed: lastUsed) {
            item.reason = why
        } else if !ctx.isStale(lastUsed, days: idleDays) {
            item.reason = L("Used in the last \(idleDays) days")
        } else {
            switch outsideGitLink(in: path) {
            case .found(let rel): item.reason = L("A git worktree links to \(rel), so it cannot be moved")
            case .unreadable(let rel): item.reason = L("Could not read \(rel)")
            case .none:
                item.safety = .review
                item.action = .trash([path])
                item.reason = ([L("Claude Code files not changed for \(idleDays)+ days; may hold results you still need")]
                               + contents(path)).joined(separator: " · ")
            }
        }
        return item
    }

    /// The first names in the scratchpad: what the user has to go by when deciding.
    private static func contents(_ path: String) -> [String] {
        let names = ScanUtil.list(path + "/scratchpad").filter { !$0.hasPrefix(".") }
        guard !names.isEmpty else { return [] }
        return [names.prefix(3).joined(separator: ", ") + (names.count > 3 ? ", +\(names.count - 3)" : "")]
    }

    /// Agents make worktrees and clones in their scratchpad. A clone can be moved to the Trash and back, but a
    /// worktree of a repo elsewhere (or a repo here with a worktree elsewhere) breaks when its folder moves:
    /// that one belongs to the Git worktrees page.
    static func outsideGitLink(in root: String) -> InnerCheckout {
        let real = FS.resolvedOrSelf(root) + "/"
        func isInside(_ p: String) -> Bool { FS.resolvedOrSelf(p).hasPrefix(real) }
        /// Every worktree this repo knows is inside too, or gone.
        func isSelfContained(_ gitDir: String) -> Bool {
            let dir = gitDir + "/worktrees"
            guard FS.exists(dir) else { return true }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return false }
            return names.filter { FS.isDirectory(dir + "/" + $0) }.allSatisfy { n in
                guard let text = try? String(contentsOfFile: dir + "/" + n + "/gitdir", encoding: .utf8) else { return false }
                var p = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !p.isEmpty else { return false }
                if !p.hasPrefix("/") { p = ((dir + "/" + n + "/" + p) as NSString).standardizingPath }
                return FS.presence(p) == .gone || isInside(p)
            }
        }
        var queue = [""]
        while let rel = queue.popLast() {
            let dir = rel.isEmpty ? root : root + "/" + rel
            let shown = rel.isEmpty ? "." : rel
            guard let entries = FS.subfolders(dir) else { return .unreadable(shown) }
            if entries.isGitDir, !isSelfContained(dir) { return .found(shown) }
            if entries.hasGit {
                let git = dir + "/.git"
                switch FS.kind(git) {
                case .directory: if !isSelfContained(git) { return .found(shown) }
                case .file:
                    // A worktree or submodule. A target that is gone counts as outside: it may be on another drive.
                    guard let target = WorktreeInspector.gitDir(ofWorktree: dir), isInside(target) else { return .found(shown) }
                default: return .found(shown)
                }
            }
            for f in entries.folders { queue.append(rel.isEmpty ? f : rel + "/" + f) }
        }
        return .none
    }
}

/// Finds the transcripts of the session a temporary folder belongs to.
final class ClaudeTranscripts {
    private let folders: [String]
    private let root: String
    /// A transcript last written before the oldest `s/<digits>` folder was made cannot name any of them.
    private let since: Date
    /// Number → transcripts that declare it; `allRead` is false when one could not be read.
    private lazy var declared: (transcripts: [String: [String]], allRead: Bool) = {
        var out: [String: [String]] = [:], allRead = true
        for t in folders.flatMap(SessionScanner.transcripts) {
            guard let modified = FS.mtime(t), modified >= since else { continue }
            guard let numbers = Self.numbers(in: t, root: root) else { allRead = false; continue }
            for n in numbers { out[n, default: []].append(t) }
        }
        return (out, allRead)
    }()
    var allRead: Bool { declared.allRead }

    init(_ ctx: ScanContext, root: String, for paths: [String]) {
        let dir = SessionScanner.claudeProjectsDir(ctx)
        folders = ScanUtil.list(dir).map { dir + "/" + $0 }
        self.root = root
        let made: [Date] = paths.compactMap { p in
            var st = stat()
            guard case .numbered? = ClaudeTempFiles.folder(p), lstat(p, &st) == 0 else { return nil }
            return Date(timeIntervalSince1970: Double(min(st.st_birthtimespec.tv_sec, st.st_mtimespec.tv_sec)))
        }
        since = (made.min() ?? .distantPast).addingTimeInterval(-86_400)   // a day of margin
    }

    /// Any project's folder may hold it: a session can move to another worktree.
    func of(_ folder: ClaudeTempFiles.Folder) -> [String] {
        switch folder {
        case .session(let id, _): return folders.map { $0 + "/" + id + ".jsonl" }.filter { FS.kind($0) == .file }
        case .numbered(let n): return declared.transcripts[n] ?? []
        }
    }

    // MARK: Reading

    private struct Known { var modified: Date; var size: UInt64; var inode: UInt64; var root: String; var numbers: Set<String> }
    private static var known: [String: Known] = [:]
    private static let lock = NSLock()

    /// The scratchpads a transcript declares: Claude Code writes `Scratchpad directory: <path>` into it when a session
    /// starts and again later on, so the whole file counts. Only that line does: a session may well mention the
    /// scratchpad of another. Remembered, because the check before a clean asks again for every item; of a file
    /// that has grown only the new part is read. nil = could not read it.
    static func numbers(in path: String, root: String) -> Set<String>? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return [] }
        let size = UInt64(max(0, st.st_size)), inode = UInt64(st.st_ino)
        let modified = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        lock.lock()
        let earlier = known[path]
        lock.unlock()
        var found: Set<String> = [], start: UInt64 = 0
        if let k = earlier, k.root == root, k.inode == inode {
            if k.modified == modified, k.size == size { return k.numbers }
            if size > k.size {
                found = k.numbers
                start = k.size - min(k.size, UInt64(Self.overlap(root)))   // the last line may have been half written
            }
        }
        guard let new = read(path, root: root, from: start) else { return nil }
        found.formUnion(new)
        lock.lock()
        known[path] = Known(modified: modified, size: size, inode: inode, root: root, numbers: found)
        lock.unlock()
        return found
    }

    /// Longer than any declaration, so one that is cut at the end of a part is whole in the next.
    private static func overlap(_ root: String) -> Int { label.count + root.utf8.count + 64 }
    private static let label = Data("Scratchpad directory: ".utf8)

    /// `chunk` is a parameter only for the tests.
    static func read(_ path: String, root: String, from start: UInt64 = 0, chunk: Int = 4 * 1024 * 1024) -> Set<String>? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        if start > 0 { do { try h.seek(toOffset: start) } catch { return nil } }
        // `/tmp` is a link to `/private/tmp`: both spellings occur.
        let roots = ([root] + (root.hasPrefix("/private/") ? [String(root.dropFirst(8))] : [])).map { Data(($0 + "/s/").utf8) }
        let end = Data("/scratchpad".utf8)
        let overlap = Self.overlap(root)
        var found: Set<String> = [], rest = Data(), atEnd = false
        while !atEnd {
            let ok: Bool = autoreleasepool {
                guard let more = try? h.read(upToCount: chunk) ?? Data() else { return false }
                atEnd = more.isEmpty
                let data = rest + more
                var from = data.startIndex
                while let r = data.range(of: label, in: from..<data.endIndex) {
                    from = r.upperBound
                    guard let prefix = roots.first(where: { data[from...].starts(with: $0) }) else { continue }
                    let digits = data[(from + prefix.count)...].prefix(32).prefix { (48...57).contains($0) }
                    if !digits.isEmpty, data[digits.endIndex...].starts(with: end) { found.insert(String(decoding: digits, as: UTF8.self)) }
                }
                rest = Data(data.suffix(overlap))
                return true
            }
            if !ok { return nil }
        }
        return found
    }
}

// MARK: - Xcode

/// SPEC §5.4. `XcodeDistPipeline.~~~<6 characters>` in the user's temporary folder: the working copies Xcode and `xcodebuild
/// -exportArchive` make while exporting an app, one folder per export, not always removed at the end.
/// One item for all of them, `review` and `delete`.
enum XcodeExportFiles {
    static let itemID = "build:xcodeExports"
    static let folderPrefix = "XcodeDistPipeline.~~~"
    static let idleDays = 1

    static func isExportFolder(_ path: String, in temp: String) -> Bool {
        hasExportName(path, in: temp) && TempFolders.isOwnFolder(path)
    }

    static func hasExportName(_ path: String, in temp: String) -> Bool {
        let name = (path as NSString).lastPathComponent, end = name.dropFirst(folderPrefix.count)
        return (path as NSString).deletingLastPathComponent == temp && name.hasPrefix(folderPrefix)
            && end.count == 6 && end.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func lastUsed(_ path: String) -> Date? { FS.newestMtimeInTree(path) }

    static func scan(_ ctx: ScanContext) -> CleanItem? {
        guard let temp = ctx.userTempDir else { return nil }
        let idle = ScanUtil.list(temp).map { temp + "/" + $0 }
            .filter { isExportFolder($0, in: temp) && ctx.isStale(lastUsed($0), days: idleDays) }
        return item(idle, ctx)
    }

    static func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        guard let temp = ctx.userTempDir, case .delete(let paths)? = item.action else { return .gone }
        let still = paths.filter(FS.exists)
        // One folder in use again changes the whole item: skip it.
        guard still.allSatisfy({ isExportFolder($0, in: temp) && ctx.isStale(lastUsed($0), days: idleDays) }) else {
            var cur = item; cur.safety = .keep; cur.reason = L("Folders changed"); cur.action = nil
            return .current(cur)
        }
        guard var cur = Self.item(still, ctx) else { return .gone }
        // Same list as at the scan: one that is gone since is nothing to delete, and no reason to skip the rest.
        if cur.action != nil { cur.action = item.action }
        return .current(cur)
    }

    /// Why an export may be going on right now, or nil.
    static func running(_ paths: [String], _ ctx: ScanContext) -> String? {
        if ctx.runningOwner([KnownApp.xcode.bundleID]) != nil { return L("Xcode is open") }
        let use = TempFolderUse(ctx, root: ctx.userTempDir ?? "")
        if let why = use.reason(for: paths) { return why }
        let tool = "xcodebuild"
        return use.table.entries.values.contains { ProcessTable.executableName($0.args) == tool } ? L("\(tool) is running") : nil
    }

    static func item(_ paths: [String], _ ctx: ScanContext) -> CleanItem? {
        guard let first = paths.first else { return nil }
        let why = running(paths, ctx)
        return CleanItem(id: itemID, category: .build, title: L("Xcode export leftovers") + " (\(paths.count))", path: first,
                         repoPath: nil, safety: why == nil ? .review : .keep,
                         reason: why ?? L("Working copies of finished app exports; archives and exported apps are not in here"),
                         // The engine adds up the folders of an action; without one it would size only the first.
                         bytes: why == nil ? nil : paths.reduce(Int64(0)) { $0 + FS.allocatedSize($1) },
                         lastUsed: paths.compactMap(lastUsed).max(),
                         action: why == nil ? .delete(paths) : nil, ownerBundleIDs: [KnownApp.xcode.bundleID])
    }
}

// MARK: - Growth watching

extension LedgerData {
    /// Two categories list more since this version: temporary files, and DerivedData inside checkouts
    /// (`CheckoutDerivedData`). Their first measurement since then must not report old files as growth: the
    /// items are not new, and the category is taken to have held them all along.
    static func isNewlyListed(_ id: String, _ c: Category) -> Bool {
        switch c {
        case .build: return id == XcodeExportFiles.itemID || id.hasPrefix("/") && !id.contains("/Library/Developer/Xcode/DerivedData/")
        case .agentData: return ClaudeTempFiles.folder(id) != nil
        default: return false
        }
    }

    /// Bytes to add to the earlier totals of `c`, once per category; nil when it was done before.
    mutating func takeBaseline(_ c: Category, sizes: [String: Int64]) -> Int64? {
        guard c == .build || c == .agentData, baselines?.contains(c.rawValue) != true else { return nil }
        baselines = (baselines ?? []) + [c.rawValue]
        return sizes.filter { Self.isNewlyListed($0.key, c) }.values.reduce(0, +)
    }
}
