import XCTest

/// Worktree actions against real git repos in a temp folder (SPEC §4, §5.1).
final class GitWorktreeTests: XCTestCase {
    var env: TestEnv!
    var git: GitFixture!

    override func setUpWithError() throws {
        env = try TestEnv()
        git = GitFixture(env: env)
    }
    override func tearDown() { env.cleanup() }

    private func scanItem(repo: String, wt: String, idleDays: Int = 0) throws -> CleanItem {
        let info = try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: wt))
        return info.cleanItem(idleDays: idleDays)
    }

    /// The full scan reads commit times and "merged into a remote ref" once per repo; every worktree
    /// must come out exactly as the per-worktree inspection (the Executor's re-check) sees it.
    func testBatchedScanMatchesPerWorktreeInspection() throws {
        let (repo, merged) = try git.repoWithWorktree()
        let wip = env.home + "/worktrees/wip"
        try git.git(repo, "worktree", "add", "-q", "-b", "wip", wip)
        try env.write(wip + "/new.txt", "x\n")
        try git.git(wip, "add", "new.txt")
        try git.git(wip, "commit", "-q", "-m", "unpushed")
        let dirty = env.home + "/worktrees/dirty"
        try git.git(repo, "worktree", "add", "-q", "-b", "dirty", dirty)
        try env.write(dirty + "/scratch.txt", "y\n")
        let detached = env.home + "/worktrees/detached"
        try git.git(repo, "worktree", "add", "-q", "--detach", detached)

        let runner = RecordingRunner()
        let batched = WorktreeInspector(runner: runner).scan(repos: [repo])
        XCTAssertEqual(Set(batched.map(\.path)), [merged, wip, dirty, detached])
        for info in batched {
            let one = try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: info.path))
            XCTAssertEqual(info, one, info.path)
        }
        let byPath = Dictionary(uniqueKeysWithValues: batched.map { ($0.path, $0) })
        XCTAssertEqual(byPath[wip]?.unpushed, 1)
        XCTAssertEqual(byPath[wip]?.merged, false)
        XCTAssertEqual(byPath[merged]?.merged, true)
        XCTAssertEqual(byPath[merged]?.unpushed, 0)
        XCTAssertEqual(byPath[dirty]?.untracked, 1)
        // Per worktree: status + merge-base (+ rev-list only when not merged), no log / rev-parse.
        XCTAssertFalse(runner.gitArgs.contains { $0.starts(with: ["log", "-1"]) })
        XCTAssertFalse(runner.gitArgs.contains { $0 == ["rev-parse", "--absolute-git-dir"] })
        XCTAssertEqual(runner.gitArgs.filter { $0.first == "rev-list" }.count, 1, "only the unmerged one")
    }

    func testCleanMergedWorktreeIsSafeAndRemovedWithoutForce() throws {
        let (repo, wt) = try git.repoWithWorktree()
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe, item.reason)
        XCTAssertEqual(item.action?.kind, .gitWorktreeRemove)

        let runner = RecordingRunner()
        let out = env.executor(runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(wt))
        let removes = runner.gitArgs.filter { $0.starts(with: ["worktree", "remove"]) }
        XCTAssertEqual(removes, [["worktree", "remove", wt]])
        XCTAssertFalse(runner.gitArgs.joined().contains("--force"))
        XCTAssertFalse(runner.gitArgs.joined().contains("-f"))
        // The branch is kept unless the user opted in.
        XCTAssertNoThrow(try git.git(repo, "rev-parse", "--verify", "feature"))
    }

    /// Claude Code writes `.claude/settings.local.json` and `launch.json` into every worktree it opens:
    /// not work. The worktree is safe and removed (those files first, never --force); a real
    /// untracked file next to them keeps it, and then nothing is touched.
    func testAgentSettingsAreNotWork() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.mkdir(wt + "/.claude")
        try env.write(wt + "/.claude/settings.local.json", "{}")
        try env.write(wt + "/.claude/launch.json", "{}")
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe, item.reason)
        XCTAssertEqual(item.reason, L("Clean, merged · only agent settings untracked"))

        let runner = RecordingRunner()
        let out = env.executor(runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(wt))
        XCTAssertFalse(runner.calls.flatMap(\.args).contains("--force"))

        let repo2 = repo, wt2 = env.home + "/worktrees/second"
        try git.git(repo, "worktree", "add", "-q", "-b", "second", wt2, "main")
        try env.mkdir(wt2 + "/.claude")
        try env.write(wt2 + "/.claude/settings.local.json", "{}")
        try env.write(wt2 + "/.claude/notes.md", "mine")
        XCTAssertEqual(try scanItem(repo: repo2, wt: wt2).safety, .keep)
        // Even if acted on (re-check bypassed), the agent file stays: git refuses first.
        var forced = try scanItem(repo: repo2, wt: wt2)
        forced.action = .gitWorktreeRemove(repo: repo2, path: wt2, branch: nil)
        _ = env.executor(rechecker: PassThroughRechecker(), runner: RecordingRunner()).execute([forced], trigger: .manual)
        XCTAssertTrue(FS.exists(wt2 + "/.claude/settings.local.json"))
        XCTAssertTrue(FS.exists(wt2 + "/.claude/notes.md"))
    }

    /// With `core.untrackedCache` on, git keeps listing a folder emptied of its agent files
    /// (`?? .claude/`) and `git worktree remove` refuses it. The emptied folder is removed too, and
    /// an empty agent folder left from an earlier attempt does not block the next one.
    func testEmptiedAgentFolderDoesNotBlockRemoval() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try git.git(wt, "config", "core.untrackedCache", "true")
        try env.mkdir(wt + "/.claude")
        try env.write(wt + "/.claude/settings.local.json", "{}")
        // Folders changed in the same second as the index are re-read by git: age them first so the
        // cache is really used.
        try backdate([wt, wt + "/.claude"])
        _ = try git.git(wt, "status", "--porcelain")   // fills the untracked cache
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe, item.reason)
        let out = env.executor(runner: RecordingRunner()).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(wt))

        // A worktree whose `.claude/` is already empty (left by a failed attempt).
        let wt2 = env.home + "/worktrees/left"
        try git.git(repo, "worktree", "add", "-q", "-b", "left", wt2, "main")
        try git.git(wt2, "config", "core.untrackedCache", "true")
        try env.mkdir(wt2 + "/.claude/sub")
        try env.write(wt2 + "/.claude/sub/settings.local.json", "{}")
        try backdate([wt2, wt2 + "/.claude", wt2 + "/.claude/sub"])
        _ = try git.git(wt2, "status", "--porcelain")
        try FileManager.default.removeItem(atPath: wt2 + "/.claude/sub/settings.local.json")
        let item2 = try scanItem(repo: repo, wt: wt2)
        XCTAssertEqual(item2.safety, .safe, item2.reason)
        let out2 = env.executor(runner: RecordingRunner()).execute([item2], trigger: .manual)
        XCTAssertEqual(out2.first?.result, .done, out2.first?.reason ?? "")
        XCTAssertFalse(FS.exists(wt2))
    }

    private func backdate(_ paths: [String]) throws {
        for p in paths {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30)], ofItemAtPath: p)
        }
    }

    /// Candidate folders: parents of agent files, `.claude`, untracked folders that are not the user's.
    func testAgentNoiseFoldersSkipTheUsersFolders() {
        let rels = Executor.agentNoiseFolders(untracked: [".claude/", "notes/", "empty/"], real: ["notes/"],
                                              noise: [".claude/settings.local.json", ".claude/a/launch.json"])
        XCTAssertEqual(rels, [".claude", ".claude/a", "empty"])
        XCTAssertEqual(Executor.agentNoiseFolders(untracked: [".claude/"], real: [".claude/"], noise: []), [])
    }

    /// The tree walk returns folders deepest first and never follows a symlink.
    func testAgentNoiseFolderTreeIsDeepestFirst() throws {
        let wt = try env.mkdir(env.base + "/tree")
        try env.mkdir(wt + "/.claude/a/b")
        try env.mkdir(env.base + "/elsewhere/inner")
        try FileManager.default.createSymbolicLink(atPath: wt + "/.claude/link", withDestinationPath: env.base + "/elsewhere")
        XCTAssertEqual(Executor.agentNoiseFolderTree([".claude", "missing"], in: wt),
                       [wt + "/.claude/a/b", wt + "/.claude/a", wt + "/.claude"])
    }

    /// Removing a worktree deletes its whole folder: one that holds another worktree is kept, also when
    /// that one was made after the scan.
    func testWorktreeWithAnotherInsideIsKept() throws {
        let (repo, wt) = try git.repoWithWorktree()
        let exclude = repo + "/.git/info/exclude"
        try env.write(exclude, ".claude/\n")
        let listed = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(listed.safety, .safe)
        let inner = wt + "/.claude/worktrees/inner"
        try git.git(repo, "worktree", "add", "-q", "-b", "inner", inner)
        try env.write(inner + "/draft.txt", "not committed")

        let now = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(now.safety, .keep)
        XCTAssertNil(now.action)
        XCTAssertTrue(now.reason.contains("inner"), now.reason)
        let out = env.executor().execute([listed], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped, out.first?.reason ?? "")
        XCTAssertTrue(FS.exists(inner + "/draft.txt"))
    }

    /// After `git worktree move` of the outer one, git still lists the inner one at its old path.
    func testMovedWorktreeWithAnotherInsideIsKept() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(repo + "/.git/info/exclude", ".claude/\n")
        try git.git(repo, "worktree", "add", "-q", "-b", "inner", wt + "/.claude/worktrees/inner")
        let moved = wt + "-moved"
        try git.git(repo, "worktree", "move", wt, moved)
        let item = try scanItem(repo: repo, wt: moved)
        XCTAssertEqual(item.safety, .keep, item.reason)
        XCTAssertTrue(item.reason.contains("inner"), item.reason)
    }

    /// The dry run records an emptied folder instead of removing it.
    func testDryRunOnlyRecordsEmptiedAgentFolder() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.mkdir(wt + "/.claude")
        try env.write(wt + "/.claude/settings.local.json", "{}")
        let item = try scanItem(repo: repo, wt: wt)
        let ops = RecordingFileOps()
        let fake = RecordingRunner()
        fake.fake = { $0.contains("remove") ? ShellResult(out: "", err: "", code: 0) : nil }
        _ = env.executor(runner: fake, fileOps: ops).execute([item], trigger: .manual)
        XCTAssertEqual(ops.removed, [wt + "/.claude/settings.local.json", wt + "/.claude"])
        XCTAssertTrue(FS.exists(wt + "/.claude/settings.local.json"))
    }

    func testDirtyWorktreeFailsAndIsNotRetriedWithForce() throws {
        let (repo, wt) = try git.repoWithWorktree()
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe)
        // The worktree gets dirty after the re-check (PassThroughRechecker) → git must refuse.
        try env.write(wt + "/README.md", "changed after the re-check\n")

        let runner = RecordingRunner()
        let out = env.executor(rechecker: PassThroughRechecker(), runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .failed)
        XCTAssertEqual(env.history.load().last?.result, .failed)
        XCTAssertEqual(runner.gitArgs.filter { $0.starts(with: ["worktree", "remove"]) }.count, 1, "no retry")
        XCTAssertFalse(runner.calls.flatMap(\.args).contains("--force"))
        XCTAssertFalse(runner.calls.flatMap(\.args).contains("-f"))
        XCTAssertEqual(try String(contentsOfFile: wt + "/README.md", encoding: .utf8), "changed after the re-check\n")
    }

    func testDirtyWorktreeIsKeptByScan() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(wt + "/new.txt")
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .keep)
        XCTAssertNil(item.action)
        XCTAssertFalse(item.isSelectable)
    }

    func testWorktreeIdleBelowThresholdIsKeptAsInUse() throws {
        let (repo, wt) = try git.repoWithWorktree()
        let item = try scanItem(repo: repo, wt: wt, idleDays: 7)
        XCTAssertEqual(item.safety, .keep)
        let out = env.executor().execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(FS.exists(wt))
    }

    func testBranchDeletionUsesLowercaseD() throws {
        let (repo, wt) = try git.repoWithWorktree()
        let item = try scanItem(repo: repo, wt: wt)
        let runner = RecordingRunner()
        let out = env.executor(runner: runner, deleteMergedBranches: true).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertTrue(runner.gitArgs.contains(["branch", "-d", "feature"]))
        XCTAssertFalse(runner.gitArgs.contains { $0.contains("-D") })
        XCTAssertThrowsError(try git.git(repo, "rev-parse", "--verify", "--quiet", "refs/heads/feature"))
    }

    func testMissingWorktreeIsPruned() throws {
        let (repo, wt) = try git.repoWithWorktree()
        // Simulate a worktree folder deleted by hand (inside the temp sandbox).
        try FileManager.default.removeItem(atPath: wt)
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe)
        XCTAssertEqual(item.action?.kind, .gitWorktreePrune)
        let runner = RecordingRunner()
        let out = env.executor(runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertTrue(runner.gitArgs.contains(["worktree", "prune"]))
        XCTAssertTrue(WorktreeInspector().listWorktrees(repo: repo).isEmpty)
    }

    /// `git worktree prune` acts on the whole repo: it is refused when it would also take a worktree
    /// we would not prune on its own (here a detached one whose commits only its HEAD knows).
    func testPruneRefusedWhenItWouldTakeAnUnsafeSibling() throws {
        let (repo, wt) = try git.repoWithWorktree()
        let detached = env.home + "/worktrees/detached"
        try git.git(repo, "worktree", "add", "--detach", detached)
        try FileManager.default.removeItem(atPath: wt)
        try FileManager.default.removeItem(atPath: detached)
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe)
        XCTAssertEqual(try scanItem(repo: repo, wt: detached).safety, .review)
        let runner = RecordingRunner()
        let out = env.executor(runner: runner).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped, out.first?.reason ?? "")
        XCTAssertFalse(runner.gitArgs.contains(["worktree", "prune"]))
        XCTAssertEqual(WorktreeInspector().listWorktrees(repo: repo).count, 2, "nothing pruned")
    }

    func testMainCheckoutIsNeverRemoved() throws {
        let (repo, _) = try git.repoWithWorktree()
        var item = try scanItem(repo: repo, wt: env.home + "/worktrees/feature")
        item.action = .gitWorktreeRemove(repo: repo, path: repo, branch: nil)
        let out = env.executor(rechecker: PassThroughRechecker()).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(FS.exists(repo + "/README.md"))
    }

    func testWorktreeOutsideAllowlistIsRefused() throws {
        let (repo, _) = try git.repoWithWorktree()
        let outsideWT = env.outside + "/wt2"
        try git.git(repo, "worktree", "add", "-q", "-b", "other", outsideWT)
        let item = try scanItem(repo: repo, wt: outsideWT)
        XCTAssertEqual(item.safety, .safe)
        let out = env.executor().execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(FS.exists(outsideWT))
    }
}
