import Foundation

/// SPEC §5.5. Session history of Claude Code (`~/.claude/projects/*`) and of Cursor / VS Code /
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
            var items = ScanUtil.list(projects).compactMap { Self.claudeItem(projects + "/" + $0, ctx) }
            for (dir, app) in Self.workspaceStorageDirs(ctx) {
                items += ScanUtil.list(dir).compactMap { Self.workspaceItem(dir + "/" + $0, app: app, ctx) }
            }
            return items
        }
    }

    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        ScanUtil.recheckPath(item) { path in
            if path.hasPrefix(Self.claudeProjectsDir(ctx) + "/") { return Self.claudeItem(path, ctx) }
            for (dir, app) in Self.workspaceStorageDirs(ctx) where path.hasPrefix(dir + "/") {
                return Self.workspaceItem(path, app: app, ctx)
            }
            return nil
        }
    }

    // MARK: Claude Code

    /// Newest `*.jsonl` directly in a project folder.
    static func newestTranscript(_ dir: String) -> String? {
        ScanUtil.list(dir).filter { $0.hasSuffix(".jsonl") }.map { dir + "/" + $0 }
            .max { (FS.mtime($0) ?? .distantPast) < (FS.mtime($1) ?? .distantPast) }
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
        let data = h.readData(ofLength: maxBytes)
        let key = Data(#""cwd":""#.utf8)
        guard let r = data.range(of: key) else { return nil }
        var i = r.upperBound
        var escaped = false
        while i < data.endIndex {
            let b = data[i]
            if escaped { escaped = false } else if b == UInt8(ascii: "\\") { escaped = true } else if b == UInt8(ascii: "\"") { break }
            i += 1
        }
        guard i < data.endIndex else { return nil }
        let literal = Data([UInt8(ascii: "\"")]) + data[r.upperBound..<i] + Data([UInt8(ascii: "\"")])
        guard let s = try? JSONSerialization.jsonObject(with: literal, options: [.fragmentsAllowed]) as? String,
              s.hasPrefix("/") else { return nil }
        return s
    }

    /// Working folders of every transcript in a project folder. The folder name maps `/` and `.` to
    /// `-`, so two projects (`foo.bar`, `foo-bar`) can share one folder: all of them count.
    static func allCwds(_ dir: String, limit: Int = 200) -> [String] {
        let files = ScanUtil.list(dir).filter { $0.hasSuffix(".jsonl") }.prefix(limit)
        return Array(Set(files.compactMap { cwd(fromTranscript: dir + "/" + $0) })).sorted()
    }

    static func isAgentWorktreePath(_ p: String) -> Bool {
        p.contains("/.claude/worktrees/") || p.contains("/worktrees/") || p.contains("/workspaces/")
    }

    static func claudeItem(_ dir: String, _ ctx: ScanContext) -> CleanItem? {
        guard FS.isDirectory(dir) else { return nil }
        let name = (dir as NSString).lastPathComponent
        let lastUsed = FS.newestMtime(dir, maxDepth: 3)
        guard let transcript = newestTranscript(dir), let cwd = cwd(fromTranscript: transcript) else {
            // No readable transcript: we cannot tell what it belongs to (SPEC unclear) → keep.
            return CleanItem(id: dir, category: .sessions, title: name, path: dir, repoPath: nil, safety: .keep,
                             reason: L("No working folder recorded"),
                             bytes: nil, lastUsed: lastUsed, action: nil)
        }
        let repo = RepoIndex.repoRoot(for: cwd)
        let title = (cwd as NSString).lastPathComponent
        let presences = Set(allCwds(dir).map(FS.presence)).union([FS.presence(cwd)])
        // Auto-memory lives next to the transcripts: never something to clean without a look.
        let hasMemory = FS.isDirectory(dir + "/memory")
        let safety: Safety
        let reason: String
        if presences.contains(.unknown) && !presences.contains(.present) {
            // Working folder on a drive that is not connected (or unreadable): it may still exist.
            return CleanItem(id: dir, category: .sessions, title: title, path: dir, repoPath: repo, safety: .keep,
                             reason: L("Drive not connected") + " · " + cwd, bytes: nil, lastUsed: lastUsed, action: nil)
        } else if presences == [.gone] {
            safety = hasMemory ? .review : .safe
            reason = (isAgentWorktreePath(cwd) ? L("Worktree deleted") : L("Folder no longer exists"))
                + (hasMemory ? " · " + L("has saved memory") : "")
        } else if presences.contains(.unknown) {
            return nil   // one of its folders still exists, another cannot be checked: leave it
        } else if ctx.isStale(lastUsed, days: ctx.staleDays) {
            safety = .review
            reason = L("Not used for \(ctx.staleDays)+ days")
        } else {
            return nil   // in use: not listed (SPEC §5.5)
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
