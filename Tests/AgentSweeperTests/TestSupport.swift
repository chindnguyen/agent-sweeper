import XCTest

/// A throwaway sandbox under the system temp folder: `base/home` is the fake HOME (the only allowed
/// root besides /private/tmp), `base/outside` is outside every allowed root. Nothing a test does
/// touches anything outside `base`, except `TrashTests`, which moves one test-made file to the Trash.
final class TestEnv {
    let base: String
    let home: String
    let outside: String
    let historyDir: URL

    init() throws {
        let tmp = try XCTUnwrap(FS.realpath(NSTemporaryDirectory()))
        base = tmp + "/AgentSweeperTests-" + UUID().uuidString
        home = base + "/home"
        outside = base + "/outside"
        historyDir = URL(fileURLWithPath: base + "/history")
        for d in [home, outside] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
    }

    /// Removes the sandbox. Guarded so it can only ever delete inside the system temp folder.
    func cleanup() {
        guard let tmp = FS.realpath(NSTemporaryDirectory()), base.hasPrefix(tmp + "/AgentSweeperTests-") else { return }
        try? FileManager.default.removeItem(atPath: base)
    }

    @discardableResult
    func mkdir(_ path: String) throws -> String {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    @discardableResult
    func write(_ path: String, _ text: String = "x") throws -> String {
        try mkdir((path as NSString).deletingLastPathComponent)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    var history: HistoryStore { HistoryStore(directory: historyDir) }

    func executor(rechecker: Rechecking? = nil,
                  runningApps: RunningAppsChecking = FakeRunningApps(),
                  runner: CommandRunning = ProcessRunner(),
                  isRoot: @escaping () -> Bool = { false },
                  projectFolders: [String] = [],
                  autoCleanCategories: Set<Category> = [.caches, .build],
                  deleteMergedBranches: Bool = false,
                  idleDays: Int = 0,
                  fileOps: FileOperating = SystemFileOps(),
                  environment: AppEnvironment = .current,
                  inUse: InUseChecking? = ProcessInUseChecker()) -> Executor {
        Executor(policy: ExecutorPolicy(home: home, projectFolders: projectFolders,
                                        autoCleanCategories: autoCleanCategories,
                                        deleteMergedBranches: deleteMergedBranches),
                 rechecker: rechecker ?? DefaultRechecker(idleDays: idleDays, runner: runner),
                 runningApps: runningApps, history: history, runner: runner, fileOps: fileOps, isRoot: isRoot,
                 environment: environment, inUse: inUse)
    }

    /// Starts `sleep` in `folder`, not as a child of the tests (those do not count as use). Kill it when done.
    func sleeper(in folder: String) throws -> Int32 {
        let r = ProcessRunner().run("/bin/sh", ["-c", "cd \"$0\" && { /bin/sleep 60 >/dev/null 2>&1 </dev/null & echo $!; }", folder],
                                    environment: ProcessInfo.processInfo.environment)
        return try XCTUnwrap(Int32(r.out.trimmingCharacters(in: .whitespacesAndNewlines)), r.err)
    }

    /// A path item as a scanner would produce it (lastUsed = newest mtime now).
    func pathItem(_ path: String, category: Category = .caches, safety: Safety = .safe, trash: Bool = false,
                  owners: [String] = []) -> CleanItem {
        CleanItem(id: path, category: category, title: (path as NSString).lastPathComponent, path: path,
                  repoPath: nil, safety: safety, reason: "test", bytes: 1,
                  lastUsed: FS.newestMtime(path), action: trash ? .trash([path]) : .delete([path]),
                  ownerBundleIDs: owners)
    }
}

/// Records file operations and never performs them. Used by every test that expects a refusal, so a
/// bug in the Executor could not delete anything even by accident.
final class RecordingFileOps: FileOperating {
    private(set) var trashed: [String] = []
    private(set) var removed: [String] = []
    func trash(_ path: String) throws -> String? { trashed.append(path); return nil }
    func remove(_ path: String) throws { removed.append(path) }
    func removeEmptyDirectory(_ path: String) throws { removed.append(path) }
    var touched: [String] { trashed + removed }
}

/// Uses the given paths; `why` answers for every path.
final class FakeInUse: InUseChecking {
    var paths: Set<String>
    var why: String?
    private(set) var reads = 0
    init(_ paths: Set<String> = [], why: String? = nil) { self.paths = paths; self.why = why }
    func reason(for asked: [String]) -> String? { why ?? (paths.isDisjoint(with: asked) ? nil : "In use by claude") }
    func snapshot() -> InUseChecking { reads += 1; return self }
}

struct FakeRunningApps: RunningAppsChecking {
    var running: Set<String> = []
    func isRunning(_ bundleID: String) -> Bool { running.contains(bundleID) }
}

/// Returns the item exactly as scanned: simulates a change that lands after the re-check.
struct PassThroughRechecker: Rechecking {
    func recheck(_ item: CleanItem) -> RecheckResult { .current(item) }
}

/// Records every command; runs it for real unless `fake` answers it.
final class RecordingRunner: CommandRunning {
    struct Call { let executable: String; let args: [String]; let environment: [String: String] }
    private(set) var calls: [Call] = []
    var fake: (([String]) -> ShellResult?)?
    private let lock = NSLock()

    func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
        lock.lock(); calls.append(Call(executable: executable, args: args, environment: environment)); lock.unlock()
        if let r = fake?(args) { return r }
        return ProcessRunner().run(executable, args, environment: environment)
    }

    /// Git calls without the leading `-c …` safety config and `-C <dir>`.
    var gitArgs: [[String]] {
        calls.filter { $0.executable == Shell.gitPath }.map { Array($0.args.dropFirst(Shell.safeGitConfig.count + 2)) }
    }
}

/// Builds real git repos inside a TestEnv. Fixture setup runs git directly (not through `Shell`) with
/// the user's global config switched off, so hooks or signing settings cannot interfere.
struct GitFixture {
    let env: TestEnv
    /// When its commits and checkouts say they were made; nil = now.
    var daysAgo: Double? = nil

    static var gitEnv: [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["GIT_CONFIG_NOSYSTEM"] = "1"
        e["GIT_CONFIG_GLOBAL"] = "/dev/null"
        e["GIT_AUTHOR_NAME"] = "Test"; e["GIT_AUTHOR_EMAIL"] = "test@example.invalid"
        e["GIT_COMMITTER_NAME"] = "Test"; e["GIT_COMMITTER_EMAIL"] = "test@example.invalid"
        e["GIT_TERMINAL_PROMPT"] = "0"
        return e
    }

    @discardableResult
    func git(_ dir: String, _ args: String...) throws -> String {
        var vars = Self.gitEnv
        if let daysAgo {
            let date = "@\(Int(Date().timeIntervalSince1970 - daysAgo * 86_400)) +0000"
            vars["GIT_AUTHOR_DATE"] = date; vars["GIT_COMMITTER_DATE"] = date
        }
        let r = ProcessRunner().run(Shell.gitPath, ["-C", dir] + args, environment: vars)
        guard r.code == 0 else { throw NSError(domain: "git", code: Int(r.code), userInfo: [NSLocalizedDescriptionKey: "git \(args): \(r.err)"]) }
        return r.out
    }

    /// `home/projects/app` (pushed to a bare origin) with a clean, merged linked worktree on branch `feature`.
    func repoWithWorktree() throws -> (repo: String, worktree: String) {
        let origin = try env.mkdir(env.base + "/origin.git")
        try git(origin, "init", "--bare", "-q", "-b", "main")
        let repo = try env.mkdir(env.home + "/projects/app")
        try git(repo, "init", "-q", "-b", "main")
        try env.write(repo + "/README.md", "hello\n")
        try git(repo, "add", "README.md")
        try git(repo, "commit", "-q", "-m", "init")
        try git(repo, "remote", "add", "origin", origin)
        try git(repo, "push", "-q", "-u", "origin", "main")
        let wt = env.home + "/worktrees/feature"
        try git(repo, "worktree", "add", "-q", "-b", "feature", wt)
        return (repo, wt)
    }
}
