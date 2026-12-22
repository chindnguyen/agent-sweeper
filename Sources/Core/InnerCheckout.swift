import Darwin
import Foundation

// `git worktree remove` deletes the whole folder and only looks at its own repo: a checkout of another
// repo in a git-ignored folder goes with it, with its uncommitted files. So the folder is searched first.

/// What a worktree's folder holds besides its own files. Paths are relative to the worktree.
enum InnerCheckout: Hashable {
    case none
    /// A clone, or a worktree of any repo.
    case found(String)
    /// This folder could not be read, so nobody knows.
    case unreadable(String)
}

extension FS {
    /// The real folders directly in `path` (never symlinks, `.git` left out) and whether it has a `.git` of
    /// any kind. nil when it cannot be read to the end. Reads names only, no `lstat` per file: it runs over
    /// whole `node_modules` trees.
    static func subfolders(_ path: String) -> (folders: [String], hasGit: Bool)? {
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }
        let nameOffset = MemoryLayout<dirent>.offset(of: \dirent.d_name)!
        var folders: [String] = [], hasGit = false
        while true {
            errno = 0
            guard let entry = readdir(dir) else { return errno == 0 ? (folders, hasGit) : nil }
            let name = UnsafeRawPointer(entry).advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
            // The disk ignores case, and so does git's own lookup on it.
            if entry.pointee.d_namlen == 4, strcasecmp(name, ".git") == 0 { hasGit = true; continue }
            let type = Int32(entry.pointee.d_type)
            guard type == Int32(DT_DIR) || type == Int32(DT_UNKNOWN) else { continue }
            let s = String(cString: name)
            if s == "." || s == ".." { continue }
            // Some file systems do not say what an entry is.
            if type == Int32(DT_UNKNOWN), kind(path + "/" + s) != .directory { continue }
            folders.append(s)
        }
    }
}

extension WorktreeInspector {
    /// Searches all of `wt` for another checkout. Clones made by a package manager do not count while they
    /// hold nothing of the user's (`isUntouched`), or most Swift worktrees could never be cleaned.
    func innerCheckout(in wt: String) -> InnerCheckout {
        var queue = [""]
        var dependencies: [String] = []
        while let rel = queue.popLast() {
            let dir = rel.isEmpty ? wt : wt + "/" + rel
            guard let entries = FS.subfolders(dir) else { return .unreadable(rel.isEmpty ? "." : rel) }
            if entries.hasGit, !rel.isEmpty {
                let git = dir + "/.git"
                if FS.isDirectory(git) {
                    guard Self.isDependencyFolder(rel), isUntouched(dir, gitDir: git) else { return .found(rel) }
                    dependencies.append(rel)
                } else {
                    // A dependency's own submodule. Any other `.git` file is a worktree or someone's submodule.
                    guard let owner = dependencies.first(where: { rel.hasPrefix($0 + "/") }), FS.kind(git) == .file,
                          let gitDir = Self.gitDir(ofWorktree: dir),
                          FS.resolvedOrSelf(gitDir).hasPrefix(FS.resolvedOrSelf(wt + "/" + owner + "/.git") + "/modules/"),
                          isUntouched(dir, gitDir: gitDir) else { return .found(rel) }
                }
            }
            for f in entries.folders { queue.append(rel.isEmpty ? f : rel + "/" + f) }
        }
        return .none
    }

    /// Where package managers put clones: npm and pnpm, SwiftPM, Xcode, Terraform.
    static func isDependencyFolder(_ rel: String) -> Bool {
        let parents = rel.split(separator: "/").map(String.init).dropLast()
        guard let parent = parents.last else { return false }
        let above = parents.dropLast().last
        switch (above, parent) {
        case (_, "node_modules"), (".build", "checkouts"), ("SourcePackages", "checkouts"), (".terraform", "modules"): return true
        case ("node_modules", _): return parent.hasPrefix("@")
        default: return false
        }
    }

    /// Everything in the clone can be downloaded again: no changed, untracked or ignored file, no stash, no
    /// commit missing from its remote's branches and tags, no worktree of its own. Any doubt is a no.
    private func isUntouched(_ dir: String, gitDir: String) -> Bool {
        func run(_ args: [String]) -> ShellResult { Shell.git(args, in: dir, runner: runner) }
        // With a broken `.git`, git goes on to the folder above and would answer for the worktree itself.
        let found = run(["rev-parse", "--absolute-git-dir"])
        guard found.code == 0, FS.resolvedOrSelf(found.out) == FS.resolvedOrSelf(gitDir) else { return false }
        let worktrees = gitDir + "/worktrees"
        if FS.exists(worktrees), (try? FileManager.default.contentsOfDirectory(atPath: worktrees))?.isEmpty != true { return false }
        let status = run(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignored=traditional", "--ignore-submodules=none"])
        guard status.code == 0, status.out.isEmpty else { return false }
        // `--all` has HEAD, every branch and the stash.
        let local = run(["rev-list", "--count", "--all", "--not", "--remotes", "--tags"])
        return local.code == 0 && local.out == "0"
    }
}
