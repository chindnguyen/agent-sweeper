import Foundation

// `git worktree remove` deletes git-ignored files without a word. Most are build output, but a `.env`, a
// local database or a release archive may exist nowhere else: a worktree that holds one is not "safe".

/// Git-ignored files of a worktree that nothing makes again and that the main checkout does not have.
/// Paths are relative to the worktree; a folder ends in "/".
struct WorktreeLocalFiles: Hashable {
    var names: [String] = []
    /// git could not say, so nobody knows.
    var isUnknown = false

    static let unknown = WorktreeLocalFiles(isUnknown: true)
    var isEmpty: Bool { names.isEmpty && !isUnknown }

    /// The first names and how many more.
    var list: String {
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? shown + ", " + L("+\(names.count - 3) more") : shown
    }
}

extension WorktreeInspector {
    /// Folders a build, an install or a test run makes again.
    static let rebuiltFolders: Set<String> = [
        "node_modules", "bower_components", ".pnpm-store", ".yarn", ".next", ".nuxt", ".output", ".svelte-kit", ".astro", ".turbo",
        ".parcel-cache", ".vite", ".angular", ".expo", ".docusaurus", "storybook-static", ".sass-cache",
        ".build", ".swiftpm", "DerivedData", "Pods", "Carthage", "xcuserdata",
        ".gradle", ".kotlin", ".cxx", "target", "obj", "bin", ".dart_tool", "vendor", ".bundle", "_build", "elm-stuff", ".terraform",
        ".venv", "venv", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".nox", ".eggs", ".ipynb_checkpoints",
        ".cache", "coverage", ".nyc_output", "htmlcov", "playwright-report", "test-results",
        "build", "dist", "out", "log", "logs",
    ]
    /// Those that may also hold what someone built to ship.
    static let outputFolders: Set<String> = ["build", "dist", "out", "DerivedData", ".build", "target", "bin"]
    static let shippedExtensions: Set<String> = ["xcarchive", "ipa", "dmg", "pkg"]
    /// Every build and test run writes these too: they count only outside build output.
    static let keptExtensions: Set<String> = ["dsym", "xcresult"]
    /// Projects and bundles a generator or a build writes.
    static let rebuiltFolderExtensions: Set<String> = ["xcodeproj", "xcworkspace", "egg-info", "app", "framework", "xcframework", "dsym"]
    static let rebuiltFiles: Set<String> = [".DS_Store", "Thumbs.db", ".eslintcache", ".stylelintcache", "next-env.d.ts", ".coverage"]
    static let rebuiltFileExtensions: Set<String> = ["log", "pyc", "pyo", "tsbuildinfo", "o", "class", "swp", "pid"]

    /// Looks at what git ignores in `wt`. A file that is the same in the main checkout (tools copy `.env`
    /// into every worktree they make) loses nothing. `limit`: entries looked at in one folder (ten times as many in build output).
    func localFiles(in wt: String, repo: String, limit: Int = 2000) -> WorktreeLocalFiles {
        let r = Shell.git(["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignored=traditional"], in: wt, runner: runner)
        guard r.code == 0 else { return .unknown }
        var out: [String] = []
        for entry in r.out.split(separator: "\0") where entry.hasPrefix("!! ") {
            let name = String(entry.dropFirst(3))
            if name.hasSuffix("/") {
                out += Self.localFiles(inFolder: String(name.dropLast()), of: wt, repo: repo, limit: limit)
            } else if Self.isLocal(name, in: wt, repo: repo) {
                out.append(name)
            }
        }
        return WorktreeLocalFiles(names: Array(Set(out)).sorted())
    }

    private static func ext(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    private static func isRebuilt(folder path: String, name: String) -> Bool {
        rebuiltFolders.contains(name) || rebuiltFolderExtensions.contains(ext(name))
            // A cache by its own mark, a Python environment, DerivedData under any name.
            || FS.exists(path + "/CACHEDIR.TAG") || FS.exists(path + "/pyvenv.cfg")
            || (FS.isDirectory(path + "/Build") && FS.exists(path + "/info.plist"))
    }

    private static func localFiles(inFolder top: String, of wt: String, repo: String, limit: Int) -> [String] {
        var out: [String] = []
        // Build output waits, each build folder with its own limit: it must never use up the look at anything
        // else. In it, only what is meant to be shipped counts. Nearest first: an archive lies near the top.
        var queue = [top], output: [(rel: String, root: String)] = []
        var seen = 0, seenOutput: [String: Int] = [:]
        while !queue.isEmpty || !output.isEmpty {
            var built = queue.isEmpty
            let (rel, buildRoot) = built ? output.removeFirst() : (rel: queue[0], root: queue[0])
            if built, seenOutput[buildRoot, default: 0] > limit * 10 { continue }
            if !built { queue.removeFirst() }
            let path = wt + "/" + rel, name = (rel as NSString).lastPathComponent
            guard FS.isDirectory(path) else { continue }   // a link: what it points to stays
            if shippedExtensions.contains(ext(name)) { out.append(rel + "/"); continue }
            // Kept somewhere on purpose: the symbols of a build someone shipped, the results of a test run.
            if !built, keptExtensions.contains(ext(name)) { out.append(rel + "/"); continue }
            if !built, isRebuilt(folder: path, name: name) {
                guard outputFolders.contains(name) || FS.isDirectory(path + "/Build") else { continue }
                built = true
            }
            for n in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
                let child = rel + "/" + n
                // Too much to look at. Build output is what it is; anything else is named as a whole.
                if built {
                    seenOutput[buildRoot, default: 0] += 1
                    if seenOutput[buildRoot, default: 0] > limit * 10 { break }
                } else {
                    seen += 1
                    if seen > limit { return out.filter { !$0.hasPrefix(top + "/") } + [top + "/"] }
                }
                switch FS.kind(wt + "/" + child) {
                case .directory:
                    // Products and dependencies: their own files are never the user's.
                    if built, rebuiltFolderExtensions.contains(ext(n)) || ["node_modules", "SourcePackages", "checkouts"].contains(n) { continue }
                    if built { output.append((child, buildRoot)) } else { queue.append(child) }
                case .file:
                    if built ? shippedExtensions.contains(ext(n)) : isLocal(child, in: wt, repo: repo) { out.append(child) }
                default: break
                }
            }
        }
        return out
    }

    /// A regular file that nothing makes again and that the main checkout does not have as it is.
    private static func isLocal(_ rel: String, in wt: String, repo: String) -> Bool {
        let path = wt + "/" + rel, name = (rel as NSString).lastPathComponent
        guard FS.kind(path) == .file, !agentNoise.contains(rel), !rebuiltFiles.contains(name),
              !rebuiltFileExtensions.contains(ext(name)) else { return false }
        return !(isOwn(rel, of: repo) && isSame(path, repo + "/" + rel))
    }

    /// `rel` lies in `repo` itself, with no link on the way: a folder of the main checkout that links into the
    /// worktree shows the worktree's own file, which goes with it.
    private static func isOwn(_ rel: String, of repo: String) -> Bool {
        guard let root = FS.realpath(repo), let real = FS.realpath(repo + "/" + rel) else { return false }
        return real == root + "/" + rel
    }

    private static func isSame(_ a: String, _ b: String) -> Bool {
        guard FS.kind(b) == .file, let x = fileSize(a), let y = fileSize(b), x == y, x <= 100_000_000 else { return false }
        return FileManager.default.contentsEqual(atPath: a, andPath: b)
    }

    private static func fileSize(_ path: String) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
    }
}
