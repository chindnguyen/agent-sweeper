import Foundation

/// Recognizes a branch that went into main as one squash commit (SPEC §5.1). Its own commits are not in
/// main's history, so `git merge-base --is-ancestor` says "not merged" forever.
///
/// "Yes" means that a commit of main is exactly what squash merging HEAD onto that commit's parent gives:
/// same tree, to the byte. One more commit on the branch, a squash edited by hand, a conflict, a git too
/// old for `merge-tree --write-tree` (before 2.38), any command that fails or no answer within `squashTime`
/// means "no", so it is kept.
extension WorktreeInspector {
    /// Most commits of main tried for one worktree. Few get this far: they must change the same files.
    static let maxSquashCandidates = 20
    /// Few enough for `ProcessRunner.maxArguments` and, with long paths, for the system's limit on their size.
    static let filesPerCommand = 500

    func isSquashMerged(_ wt: String, into main: String) -> Bool {
        // A partial clone must not go to the network for objects it does not have.
        let noFetch = ["GIT_NO_LAZY_FETCH": "1"]
        // Not a limit for each command: there can be dozens, each slow in a very large repo.
        let end = DispatchTime.now() + squashTime
        func git(_ args: [String], _ extra: [String: String] = [:]) -> ShellResult {
            let now = DispatchTime.now()
            guard now < end else { return ShellResult(out: "", err: "out of time", code: -2) }
            var runner = runner
            if var real = runner as? ProcessRunner {
                real.timeout = min(real.timeout, Double(end.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000_000)
                runner = real
            }
            return Shell.git(args, in: wt, runner: runner, extraEnvironment: noFetch.merging(extra) { $1 })
        }
        // A merge driver from the config could drop the branch's side of a file, and is a program to run.
        guard git(["config", "--get-regexp", #"^merge\.(default|.*\.driver)$"#]).code == 1 else { return false }
        let base = git(["merge-base", "HEAD", main])
        guard base.code == 0, !base.out.isEmpty else { return false }
        let diff = git(["diff", "--name-only", "-z"] + Self.plainDiff + [base.out, "HEAD"])
        let files = Set(Self.nulFields(diff.out))
        // No net change: nothing shows that its commits were merged rather than undone.
        guard diff.code == 0, let anyFile = files.min() else { return false }
        // The squash commit changes the same files, so it is among the commits that change any one of them.
        // Fields: \u{1}<commit> <tree> <parent>, then its files.
        let log = git(["log", "--no-merges", "--no-follow", "--no-show-signature", "--full-diff", "--name-only", "-z",
                       "--format=%x01%H %T %P"] + Self.plainDiff + ["\(base.out)..\(main)", "--", ":(top,literal)\(anyFile)"])
        guard log.code == 0 else { return false }
        var candidates: [(tree: String, parent: String)] = []
        for record in log.out.split(separator: "\u{1}") {
            let fields = Self.nulFields(String(record))
            let ids = (fields.first ?? "").split(separator: " ").map(String.init)
            guard ids.count == 3, Set(fields.dropFirst()) == files else { continue }
            candidates.append((ids[1], ids[2]))
        }
        guard !candidates.isEmpty else { return false }

        // The built-in `union` keeps lines the branch deleted, so equal trees would prove less.
        // A branch can change thousands of files, more than one command takes: a part at a time.
        let names = files.sorted()
        for start in stride(from: 0, to: names.count, by: Self.filesPerCommand) {
            let part = names[start..<min(start + Self.filesPerCommand, names.count)]
            let attributes = git(["check-attr", "-z", "merge", "--"] + part)
            guard attributes.code == 0, !Self.nulFields(attributes.out).contains("union") else { return false }
        }

        // `merge-tree` writes the merged files as git objects: into a temporary folder, not the repo.
        let objects = git(["rev-parse", "--path-format=absolute", "--git-path", "objects"])
        guard objects.code == 0, objects.out.hasPrefix("/") else { return false }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("agent-sweeper-merge-" + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil else { return false }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let env = ["GIT_OBJECT_DIRECTORY": scratch.path, "GIT_ALTERNATE_OBJECT_DIRECTORIES": objects.out]
        return candidates.prefix(Self.maxSquashCandidates).contains { c in
            let r = git(["merge-tree", "--write-tree", "--no-messages", c.parent, "HEAD"], env)
            return r.code == 0 && r.out == c.tree
        }
    }

    /// The user's diff settings must not change which files are listed.
    private static let plainDiff = ["--no-renames", "--no-relative", "--no-ext-diff", "--ignore-submodules=none"]

    private static func nulFields(_ s: String) -> [String] {
        s.split(separator: "\0").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
    }
}
