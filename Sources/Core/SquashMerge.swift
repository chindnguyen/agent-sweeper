import Foundation

/// Recognizes a branch that went into main as one squash commit (SPEC §5.1). Its own commits are not in
/// main's history, so `git merge-base --is-ancestor` says "not merged" forever.
///
/// "Yes" means that a commit of main is exactly what squash merging HEAD onto that commit's parent gives:
/// same tree, to the byte. One more commit on the branch, a squash edited by hand, a conflict, a git too
/// old for `merge-tree --write-tree` (before 2.38) or any command that fails means "no", so it is kept.
extension WorktreeInspector {
    /// Most commits of main tried for one worktree. Few get this far: they must change the same files.
    static let maxSquashCandidates = 20

    func isSquashMerged(_ wt: String, into main: String) -> Bool {
        // A merge driver from the config could drop the branch's side of a file, and is a program to run.
        guard git(["config", "--get-regexp", #"^merge\..*\.driver$"#], wt).code == 1 else { return false }
        let base = git(["merge-base", "HEAD", main], wt)
        guard base.code == 0, !base.out.isEmpty else { return false }
        let diff = git(["diff", "--name-only", "-z"] + Self.plainDiff + [base.out, "HEAD"], wt)
        let files = Set(Self.nulFields(diff.out))
        // No net change: nothing shows that its commits were merged rather than undone.
        guard diff.code == 0, let anyFile = files.min() else { return false }

        // The squash commit changes the same files, so it is among the commits that change any one of them.
        // Fields: \u{1}<commit> <tree> <parent>, then its files.
        let log = git(["log", "--no-merges", "--no-follow", "--no-show-signature", "--full-diff", "--name-only", "-z",
                       "--format=%x01%H %T %P"] + Self.plainDiff + ["\(base.out)..\(main)", "--", ":(top,literal)\(anyFile)"], wt)
        guard log.code == 0 else { return false }
        var candidates: [(tree: String, parent: String)] = []
        for record in log.out.split(separator: "\u{1}") {
            let fields = Self.nulFields(String(record))
            let ids = (fields.first ?? "").split(separator: " ").map(String.init)
            guard ids.count == 3, Set(fields.dropFirst()) == files else { continue }
            candidates.append((ids[1], ids[2]))
        }
        guard !candidates.isEmpty else { return false }

        // `merge-tree` writes the merged files as git objects: into a temporary folder, not the repo.
        let objects = git(["rev-parse", "--path-format=absolute", "--git-path", "objects"], wt)
        guard objects.code == 0, objects.out.hasPrefix("/") else { return false }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("agent-sweeper-merge-" + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil else { return false }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let env = ["GIT_OBJECT_DIRECTORY": scratch.path, "GIT_ALTERNATE_OBJECT_DIRECTORIES": objects.out,
                   "GIT_NO_LAZY_FETCH": "1"]   // a partial clone must not go to the network
        return candidates.prefix(Self.maxSquashCandidates).contains { c in
            let r = Shell.git(["merge-tree", "--write-tree", "--no-messages", c.parent, "HEAD"], in: wt, runner: runner,
                              extraEnvironment: env)
            return r.code == 0 && r.out == c.tree
        }
    }

    /// The user's diff settings must not change which files are listed.
    private static let plainDiff = ["--no-renames", "--no-relative", "--no-ext-diff", "--ignore-submodules=none"]

    private static func nulFields(_ s: String) -> [String] {
        s.split(separator: "\0").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
    }
}
