import Foundation

/// SPEC §5.5. Session history of Claude Code (`~/.claude/projects/*`), of Codex (`CodexSessions`) and of Cursor / VS Code /
/// Windsurf (`workspaceStorage/*`). Every item uses `trash` (recoverable).
struct SessionScanner: Scanner {
    let category = Category.sessions

    static func claudeProjectsDir(_ ctx: ScanContext) -> String { ctx.path(".claude/projects") }

    static func workspaceStorageDirs(_ ctx: ScanContext) -> [(dir: String, app: KnownApp)] {
        CacheScanner.editorApps.map { (ctx.path("Library/Application Support/\($0.folder)/User/workspaceStorage"), $0.app) }
    }

    func scan(_ ctx: ScanContext) async -> [CleanItem] {
        await offMain {
            let projects = Self.claudeProjectsDir(ctx)
            // Read once per scan, and only when a folder would be listed.
            lazy var desktop = DesktopSessionListReader.shared(home: ctx.home).read()
            var items = ScanUtil.list(projects).compactMap { Self.claudeItem(projects + "/" + $0, ctx, desktop: { desktop }) }
            for (dir, app) in Self.workspaceStorageDirs(ctx) {
                items += ScanUtil.list(dir).compactMap { Self.workspaceItem(dir + "/" + $0, app: app, ctx) }
            }
            return items + CodexSessions.scan(ctx)
        }
    }

    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        if item.id.hasPrefix(CodexSessions.idPrefix) { return CodexSessions.recheck(item, ctx) }
        let result = ScanUtil.recheckPath(item) { path in
            if path.hasPrefix(Self.claudeProjectsDir(ctx) + "/") {
                return Self.claudeItem(path, ctx, desktop: { DesktopSessionListReader.shared(home: ctx.home).read() })
            }
            for (dir, app) in Self.workspaceStorageDirs(ctx) where path.hasPrefix(dir + "/") {
                return Self.workspaceItem(path, app: app, ctx)
            }
            return nil
        }
        // Picked as safe and no longer so (archived meanwhile, Claude Desktop's list unreadable): ask again.
        if case .current(let current) = result, item.safety == .safe, current.safety == .review {
            return .unverifiable(L("State changed since the scan: \(current.reason)"))
        }
        return result
    }

    // MARK: Claude Code

    /// Newest `*.jsonl` directly in a project folder.
    static func newestTranscript(_ dir: String) -> String? {
        transcripts(dir).first
    }

    /// First `"cwd":"…"` value in the first 512 KB of a transcript. The folder name encodes `/` and `.`
    /// as `-`, so it cannot be decoded back; the transcript is the only reliable source.
    static func cwd(fromTranscript path: String, maxBytes: Int = 512 * 1024) -> String? {
        // `cwd` is on one of the first lines: try 64 KB, read further only when it is not there.
        autoreleasepool {
            if maxBytes > 64 * 1024, let c = cwdIn(path, bytes: 64 * 1024) { return c }
            return cwdIn(path, bytes: maxBytes)
        }
    }

    private static func cwdIn(_ path: String, bytes maxBytes: Int) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        // Not `readData(ofLength:)`: it raises an Objective-C exception when the read fails (a folder with a
        // transcript's name, a disk error), which Swift cannot catch, so the app would quit.
        guard let data = try? h.read(upToCount: maxBytes), let r = data.range(of: cwdKey) else { return nil }
        return cwdValue(data, at: r.upperBound)
    }

    private static let cwdKey = Data(#""cwd":""#.utf8)

    /// The JSON string whose first character is at `start`, when it is a whole absolute path.
    private static func cwdValue(_ data: Data, at start: Data.Index) -> String? {
        var i = start
        var escaped = false
        while i < data.endIndex {
            let b = data[i]
            if escaped { escaped = false } else if b == UInt8(ascii: "\\") { escaped = true } else if b == UInt8(ascii: "\"") { break }
            i += 1
        }
        guard i < data.endIndex else { return nil }
        let literal = Data([UInt8(ascii: "\"")]) + data[start..<i] + Data([UInt8(ascii: "\"")])
        guard let s = try? JSONSerialization.jsonObject(with: literal, options: [.fragmentsAllowed]) as? String,
              s.hasPrefix("/") else { return nil }
        return s
    }

    /// Every working folder in the last part of a transcript, latest first. They differ from the first one
    /// when the session moved: Claude Desktop reopens a session whose worktree was removed in a new
    /// worktree, and the transcript goes on there with the old folder still on its first lines.
    /// Looks at the last 1 MB, or the last 8 MB when that holds none. [] = the transcript names no folder;
    /// nil = cannot tell (unreadable, or none in the last 8 MB of a larger file).
    static func recentCwds(fromTranscript path: String) -> [String]? {
        var once = 1
        return recentCwds(fromTranscript: path, longReads: &once)
    }

    /// `longReads`: how many more times the last 8 MB may be read. With none left the answer is nil.
    static func recentCwds(fromTranscript path: String, longReads: inout Int) -> [String]? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return nil }
        let windows: [UInt64] = [1024 * 1024, 8 * 1024 * 1024]
        for window in windows {
            if window > windows[0] {
                guard longReads > 0 else { return nil }
                longReads -= 1
            }
            let found: [String]? = autoreleasepool {
                do {
                    try h.seek(toOffset: size > window ? size - window : 0)
                    let data = try h.readToEnd() ?? Data()
                    var out: [String] = []
                    var end = data.endIndex
                    while let r = data.range(of: cwdKey, options: .backwards, in: data.startIndex..<end) {
                        if let c = cwdValue(data, at: r.upperBound), !out.contains(c) { out.append(c) }
                        end = r.lowerBound
                    }
                    return out
                } catch { return nil }
            }
            guard let found else { return nil }
            if !found.isEmpty || window >= size { return found }
        }
        return nil
    }

    /// Transcripts directly in a project folder, newest first.
    static func transcripts(_ dir: String) -> [String] {
        ScanUtil.list(dir).filter { $0.hasSuffix(".jsonl") }.map { name -> (path: String, modified: Date) in
            let path = dir + "/" + name
            return (path, FS.mtime(path) ?? .distantPast)
        }.sorted { $0.modified > $1.modified }.map(\.path)
    }

    /// How many transcripts of one folder are read; with more, the folder is never `safe`.
    static let maxTranscripts = 200
    /// How many of them may take a long read (8 MB). Rarely any does; hundreds that do would be gigabytes on
    /// every scan. With more, the folder is never `safe`.
    static let maxLongReads = 8

    /// `cwd`, and the folder above it the project folder `name` stands for: a session may last have worked
    /// in a subfolder that is gone while its worktree is still there.
    static func withProjectFolder(_ cwd: String, name: String) -> [String] {
        var p = cwd
        while p.count > 1 {
            if p != cwd, DesktopSessionList.folderName(p) == name { return [cwd, p] }
            p = (p as NSString).deletingLastPathComponent
        }
        return [cwd]
    }

    /// Ids of the sessions a project folder holds: `<id>.jsonl`, and the `<id>` folders next to them.
    static func sessionIDs(_ dir: String) -> Set<String> {
        Set(ScanUtil.list(dir).map { $0.hasSuffix(".jsonl") ? String($0.dropLast(6)) : $0 }.filter { UUID(uuidString: $0) != nil })
    }

    static func isAgentWorktreePath(_ p: String) -> Bool {
        p.contains("/.claude/worktrees/") || p.contains("/worktrees/") || p.contains("/workspaces/")
    }

    /// `desktop`: Claude Desktop's session list, asked for only when the folder would be listed.
    static func claudeItem(_ dir: String, _ ctx: ScanContext, desktop: () -> DesktopSessionList) -> CleanItem? {
        guard FS.isDirectory(dir) else { return nil }
        let name = (dir as NSString).lastPathComponent
        let lastUsed = FS.newestMtime(dir, maxDepth: 3)
        guard let transcript = newestTranscript(dir), let firstCwd = Self.cwd(fromTranscript: transcript) else {
            // No readable transcript: we cannot tell what it belongs to (SPEC unclear) → keep.
            return CleanItem(id: dir, category: .sessions, title: name, path: dir, repoPath: nil, safety: .keep,
                             reason: L("No working folder recorded"),
                             bytes: nil, lastUsed: lastUsed, action: nil)
        }
        var cwd = firstCwd
        // The folder name maps `/` and `.` to `-`, so two projects (`foo.bar`, `foo-bar`) can share one
        // folder: the working folders of all its transcripts count.
        let all = transcripts(dir)
        let checked = all.prefix(maxTranscripts)
        var cwds = [firstCwd] + checked.compactMap { Self.cwd(fromTranscript: $0) }
        var uncertain = all.count > checked.count
        var presences = Set(cwds.map(FS.presence))
        if !presences.contains(.present) {
            // The sessions may have moved to another folder since their first lines.
            var later: [String] = []
            var longReads = maxLongReads
            for t in checked {
                guard let c = recentCwds(fromTranscript: t, longReads: &longReads) else { uncertain = true; continue }
                later += c
            }
            later = (later + cwds).flatMap { withProjectFolder($0, name: name) }
            presences.formUnion(later.map(FS.presence))
            if let current = later.first(where: { FS.presence($0) == .present }) { cwd = current }
            cwds += later
        }
        let repo = RepoIndex.repoRoot(for: cwd)
        let title = (cwd as NSString).lastPathComponent
        // Auto-memory lives next to the transcripts: never something to clean without a look.
        let hasMemory = FS.isDirectory(dir + "/memory")
        var safety: Safety
        var reason: String
        if presences.contains(.unknown) && !presences.contains(.present) {
            // Working folder on a drive that is not connected (or unreadable): it may still exist.
            return CleanItem(id: dir, category: .sessions, title: title, path: dir, repoPath: repo, safety: .keep,
                             reason: L("Drive not connected") + " · " + cwd, bytes: nil, lastUsed: lastUsed, action: nil)
        } else if presences == [.gone] {
            safety = hasMemory || uncertain ? .review : .safe
            reason = (isAgentWorktreePath(cwd) ? L("Worktree deleted") : L("Folder no longer exists"))
                + (hasMemory ? " · " + L("has saved memory") : "")
                + (uncertain ? " · " + L("some transcripts could not be checked") : "")
        } else if presences.contains(.unknown) {
            return nil   // one of its folders still exists, another cannot be checked: leave it
        } else if ctx.isStale(lastUsed, days: ctx.staleDays) {
            safety = .review
            reason = L("Not used for \(ctx.staleDays)+ days")
        } else {
            return nil   // in use: not listed (SPEC §5.5)
        }
        // A session in Claude Desktop's list can be reopened, its worktree included: Desktop makes a new
        // one. Without its transcript it opens empty.
        switch desktop().status(folder: name, cwds: cwds, sessionIDs: sessionIDs(dir)) {
        case .listed:
            return CleanItem(id: dir, category: .sessions, title: title, path: dir, repoPath: repo, safety: .keep,
                             reason: L("In Claude Desktop's session list") + " · " + cwd, bytes: nil, lastUsed: lastUsed, action: nil)
        case .archived:
            safety = .review
            reason += " · " + L("archived in Claude Desktop")
        case .unknown:
            safety = .review
            reason += " · " + L("Claude Desktop's session list could not be read")
        case .unlisted:
            break
        }
        return CleanItem(id: dir, category: .sessions, title: title, path: dir, repoPath: repo, safety: safety,
                         reason: reason + " · " + cwd, bytes: nil, lastUsed: lastUsed, action: .trash([dir]),
                         tag: presences == [.gone] ? L("Deleted") : nil)
    }

    // MARK: Cursor / VS Code / Windsurf

    /// `folder` (or `workspace`) of a `workspace.json`, as a local path. nil for remote workspaces.
    static func workspaceFolder(_ dir: String) -> String? {
        guard let j = ScanUtil.json(dir + "/workspace.json") as? [String: Any],
              let s = (j["folder"] as? String) ?? (j["workspace"] as? String),
              let url = URL(string: s), url.isFileURL else { return nil }
        return url.path
    }

    static func workspaceItem(_ dir: String, app: KnownApp, _ ctx: ScanContext) -> CleanItem? {
        guard FS.isDirectory(dir), let folder = workspaceFolder(dir), FS.presence(folder) == .gone else { return nil }
        let owners = [app.bundleID]
        let open = ctx.runningOwner(owners) != nil
        let safety: Safety = open ? .keep : .safe
        let reason = open ? L("\(app.displayName) is open")
                          : L("Folder no longer exists")
        return CleanItem(id: dir, category: .sessions, title: "\(app.displayName) · " + (folder as NSString).lastPathComponent,
                         path: dir, repoPath: RepoIndex.repoRoot(for: folder), safety: safety,
                         reason: reason + " · " + folder, bytes: nil, lastUsed: FS.newestMtime(dir, maxDepth: 3),
                         action: open ? nil : .trash([dir]), ownerBundleIDs: owners)
    }
}
