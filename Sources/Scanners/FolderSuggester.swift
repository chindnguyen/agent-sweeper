import Foundation

/// SPEC §7. Suggests project folders from agent history, without TCC prompts: it only reads
/// `~/.claude/projects` and the editors' `workspaceStorage`, then looks at the parent folder of each
/// repo found there. Never scans the whole `$HOME`.
struct FolderSuggester {
    enum Tool: String, Codable, CaseIterable { case claudeCode, cursor, vscode, windsurf
        var displayName: String {
            switch self {
            case .claudeCode: return "Claude Code"
            case .cursor: return "Cursor"
            case .vscode: return "VS Code"
            case .windsurf: return "Windsurf"
            }
        }
    }

    struct Suggestion: Codable, Equatable {
        var path: String
        var repoCount: Int
        /// Sessions per tool (Claude Code transcripts, editor workspaces).
        var sessions: [String: Int]
        var totalSessions: Int
        var recommended: Bool
        /// The folder is not reachable (external drive not mounted…): kept, never scanned.
        var accessible: Bool
    }

    struct Result: Codable, Equatable {
        var suggestions: [Suggestion]
        /// Fallback folders that exist but were not suggested, with why ("~/Sites has no git repo").
        var skipped: [String: String]
    }

    static let fallbackFolders = ["Developer", "Projects", "Code", "src", "dev", "repos", "GitHub", "workspace", "Sites"]

    var home: String
    /// Parents never suggested: temp and system folders.
    var blockedPrefixes: [String] = FolderSuggester.defaultBlocked
    static let defaultBlocked = ["/private/tmp", "/tmp", "/private/var", "/var"] + PathAllowlist.systemPrefixes

    func suggest() -> Result {
        var counts: [String: [Tool: Int]] = [:]
        func add(_ path: String, _ tool: Tool) {
            guard let parent = Self.parentFolder(of: path, home: home, blocked: blockedPrefixes) else { return }
            counts[parent, default: [:]][tool, default: 0] += 1
        }
        for (path, tool) in historyPaths() { add(path, tool) }

        var out: [Suggestion] = counts.map { folder, byTool in
            let accessible = FS.isDirectory(folder)
            return Suggestion(path: folder, repoCount: accessible ? RepoIndex.findRepos(root: folder).count : 0,
                              sessions: Dictionary(uniqueKeysWithValues: byTool.map { ($0.key.displayName, $0.value) }),
                              totalSessions: byTool.values.reduce(0, +), recommended: false, accessible: accessible)
        }
        out.sort { ($0.totalSessions, $1.path) > ($1.totalSessions, $0.path) }

        var skipped: [String: String] = [:]
        if out.isEmpty {
            for name in Self.fallbackFolders {
                let p = home + "/" + name
                guard FS.isDirectory(p) else { continue }
                let n = RepoIndex.findRepos(root: p).count
                if n > 0 {
                    out.append(Suggestion(path: p, repoCount: n, sessions: [:], totalSessions: 0, recommended: false, accessible: true))
                } else {
                    skipped[p] = L("~/\(name) exists but holds no git repo")
                }
            }
        }
        if let i = out.firstIndex(where: \.accessible) { out[i].recommended = true }
        return Result(suggestions: out, skipped: skipped)
    }

    /// Every working folder recorded by an agent, with the tool that recorded it.
    func historyPaths() -> [(String, Tool)] {
        var out: [(String, Tool)] = []
        let projects = home + "/.claude/projects"
        for d in ScanUtil.list(projects) {
            let dir = projects + "/" + d
            for f in ScanUtil.list(dir) where f.hasSuffix(".jsonl") {
                if let cwd = SessionScanner.cwd(fromTranscript: dir + "/" + f, maxBytes: 128 * 1024) {
                    out.append((cwd, .claudeCode))
                }
            }
        }
        let tools: [String: Tool] = ["Cursor": .cursor, "Code": .vscode, "Windsurf": .windsurf]
        for (folder, tool) in tools {
            let ws = home + "/Library/Application Support/\(folder)/User/workspaceStorage"
            for h in ScanUtil.list(ws) {
                if let f = SessionScanner.workspaceFolder(ws + "/" + h) { out.append((f, tool)) }
            }
        }
        return out
    }

    /// Repo root of `path`, then its parent; the repo itself when it lies directly in $HOME, which is never
    /// suggested. nil when the path is in no repo, or in a place we never suggest (`/`, temp folders,
    /// system folders).
    static func parentFolder(of path: String, home: String, blocked: [String] = defaultBlocked) -> String? {
        guard let repo = RepoIndex.repoRoot(for: path) else { return nil }
        let parent = (repo as NSString).deletingLastPathComponent
        let h = FS.resolvedOrSelf(home)
        if parent == h || parent == home {
            return PathAllowlist.protectedHomeChildren.contains((repo as NSString).lastPathComponent) ? nil : repo
        }
        guard let comps = FS.components(parent), comps.count >= 2, repo != h, repo != home else { return nil }
        if blocked.contains(where: { parent == $0 || parent.hasPrefix($0 + "/") }) { return nil }
        return parent
    }
}
