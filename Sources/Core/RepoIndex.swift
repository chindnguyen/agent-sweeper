import Foundation

/// Finds the git repos inside the user's project folders and maps any path back to its repo.
struct RepoIndex {
    let repos: [RepoInfo]
    private let byPath: [String: RepoInfo]

    init(repos: [RepoInfo]) {
        self.repos = repos
        byPath = Dictionary(repos.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Scans `projectFolders` (the folder itself and one level below, as in 1.0) and reads each repo's
    /// remote, branch and bundle ids. Read-only.
    static func build(projectFolders: [String], runner: CommandRunning = ProcessRunner()) -> RepoIndex {
        let paths = findRepos(roots: projectFolders)
        let infos = Parallel.map(paths) { p -> RepoInfo in
            let remote = Shell.git(["config", "--get", "remote.origin.url"], in: p, runner: runner)
            let branch = Shell.git(["symbolic-ref", "--short", "-q", "HEAD"], in: p, runner: runner)
            return RepoInfo(path: p,
                            remote: remote.code == 0 && !remote.out.isEmpty ? remote.out : nil,
                            branch: branch.code == 0 && !branch.out.isEmpty ? branch.out : nil,
                            bundleIDs: bundleIDs(inRepo: p))
        }
        return RepoIndex(repos: infos)
    }

    func repo(atRoot path: String) -> RepoInfo? { byPath[FS.resolvedOrSelf(path)] }

    /// The repo that contains `path` (a worktree, a subfolder, or a path that no longer exists).
    func repo(for path: String) -> RepoInfo? {
        guard let root = Self.repoRoot(for: path) else { return nil }
        return byPath[root]
    }

    // MARK: Discovery

    /// Follows symlinks, as 1.0 did, so a symlinked project folder is still found.
    private static func isDir(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }
    static func isRepoRoot(_ p: String) -> Bool { isDir(p + "/.git") }   // linked worktrees have a .git file

    /// `root` itself when it is a repo (never the home folder, which some keep in git for their dotfiles),
    /// and the repos at `root/<x>` and `root/<x>/<y>`, hidden folders skipped.
    static func findRepos(root: String) -> [String] {
        let fm = FileManager.default
        guard let lvl1 = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var repos: [String] = []
        if isRepoRoot(root), FS.resolvedOrSelf(root) != FS.resolvedOrSelf(NSHomeDirectory()) { repos.append(root) }
        for n in lvl1 where !n.hasPrefix(".") {
            let d = root + "/" + n
            guard isDir(d) else { continue }
            if isRepoRoot(d) { repos.append(d); continue }
            for m in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where !m.hasPrefix(".") {
                let d2 = d + "/" + m
                if isRepoRoot(d2) { repos.append(d2) }
            }
        }
        return repos.sorted()
    }

    /// Repos across several folders; a repo reachable from two folders is counted once (SPEC §7).
    static func findRepos(roots: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for r in roots {
            for p in findRepos(root: r) {
                let key = FS.resolvedOrSelf(p)
                if seen.insert(key).inserted { out.append(key) }
            }
        }
        return out.sorted()
    }

    /// Walks up from `path` to the root checkout. Handles `<repo>/.claude/worktrees/<name>/…`, linked
    /// worktrees (a `.git` file with `gitdir:` pointing into the main repo) and paths that are gone.
    static func repoRoot(for path: String) -> String? {
        var p = path
        if let r = p.range(of: "/.claude/worktrees/") { p = String(p[..<r.lowerBound]) }
        var comps = FS.components(p) ?? []
        while !comps.isEmpty {
            let dir = "/" + comps.joined(separator: "/")
            let dotGit = dir + "/.git"
            switch FS.kind(dotGit) {
            case .directory:
                return FS.resolvedOrSelf(dir)
            case .file:
                if let main = mainRepo(fromGitFile: dotGit) { return main }
                return FS.resolvedOrSelf(dir)
            default:
                comps.removeLast()
            }
        }
        return nil
    }

    /// `.git` file → `gitdir: <main>/.git/worktrees/<name>` → `<main>`.
    static func mainRepo(fromGitFile file: String) -> String? {
        guard let s = try? String(contentsOfFile: file, encoding: .utf8),
              let line = s.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        var gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitdir.hasPrefix("/") { gitdir = ((file as NSString).deletingLastPathComponent as NSString).appendingPathComponent(gitdir) }
        guard let r = gitdir.range(of: "/.git/worktrees/") else { return nil }
        let main = String(gitdir[..<r.lowerBound])
        return FS.isDirectory(main + "/.git") ? FS.resolvedOrSelf(main) : nil
    }

    // MARK: Remote

    /// `git@github.com:o/r.git` / `https://github.com/o/r.git` / `ssh://git@host/o/r` → `github.com/o/r`.
    static func normalizeRemote(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let at = s.firstIndex(of: "@"), s[..<at].contains(where: { $0 == "/" }) == false { s = String(s[s.index(after: at)...]) }
        if let colon = s.firstIndex(of: ":"), !s[..<colon].contains("/") {
            let after = s[s.index(after: colon)...]
            // host:port/… keeps the host only; host:owner/repo (scp syntax) becomes host/owner/repo
            if let slash = after.firstIndex(of: "/"), after[..<slash].allSatisfy(\.isNumber), !after[..<slash].isEmpty {
                s = String(s[..<colon]) + String(after[slash...])
            } else {
                s = String(s[..<colon]) + "/" + after
            }
        }
        if s.hasSuffix(".git") { s.removeLast(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    // MARK: Bundle ids

    /// Literal bundle ids declared in the repo's Xcode project, xcconfig files and XcodeGen `project.yml`
    /// (top level and one folder down): `PRODUCT_BUNDLE_IDENTIFIER` and any build setting whose name
    /// contains `BUNDLE_ID` (e.g. `APP_BUNDLE_ID = vn.example.app` in an xcconfig that
    /// `PRODUCT_BUNDLE_IDENTIFIER = $(APP_BUNDLE_ID)` refers to). Build-setting references are dropped.
    static func bundleIDs(inRepo repo: String) -> [String] {
        let fm = FileManager.default
        var files: [String] = []
        func collect(_ dir: String) {
            for n in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !n.hasPrefix(".") {
                let p = dir + "/" + n
                if n.hasSuffix(".xcodeproj") { files.append(p + "/project.pbxproj") }
                else if n.hasSuffix(".xcconfig") || n == "project.yml" { files.append(p) }
            }
        }
        collect(repo)
        for n in (try? fm.contentsOfDirectory(atPath: repo)) ?? [] where !n.hasPrefix(".") && n != "node_modules" {
            if FS.isDirectory(repo + "/" + n), !n.hasSuffix(".xcodeproj") { collect(repo + "/" + n) }
        }
        var ids = Set<String>()
        let pattern = try! NSRegularExpression(pattern: #"\b[A-Z0-9_]*BUNDLE_ID[A-Z0-9_]*\s*[:=]\s*"?([A-Za-z0-9.\-]+)"?"#)
        for f in files {
            guard FS.kind(f) == .file, let s = try? String(contentsOfFile: f, encoding: .utf8) else { continue }
            let ns = s as NSString
            for m in pattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                let id = ns.substring(with: m.range(at: 1))
                if id.contains("."), !id.hasPrefix("$") { ids.insert(id) }
            }
        }
        return ids.sorted()
    }
}
