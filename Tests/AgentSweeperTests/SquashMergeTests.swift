import XCTest

/// Worktrees whose branch was squash merged into origin/main (SPEC §5.1): safe only when main has
/// everything the branch has. Real git repos in a temp folder.
final class SquashMergeTests: XCTestCase {
    var env: TestEnv!
    var git: GitFixture!
    var repo = "", wt = ""

    /// origin/main has a 30-line file; the `feature` worktree edits it and adds a file in two local commits.
    override func setUpWithError() throws {
        env = try TestEnv()
        git = GitFixture(env: env)
        (repo, wt) = try git.repoWithWorktree()
        try commit(repo, ["list.txt": Self.list()], "list")
        try git.git(repo, "push", "-q", "origin", "main")
        try git.git(wt, "merge", "-q", "--ff-only", "main")
        try commit(wt, ["list.txt": Self.list([3: "three"])], "one")
        try commit(wt, ["new file.txt": "new\n"], "two")
    }
    override func tearDown() { env.cleanup() }

    private static func list(_ edits: [Int: String] = [:]) -> String {
        (1...30).map { edits[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    private func commit(_ dir: String, _ files: [String: String], _ message: String) throws {
        for (name, text) in files { try env.write(dir + "/" + name, text) }
        try git.git(dir, "add", "-A")
        try git.git(dir, "commit", "-q", "-m", message)
    }

    /// Main moves on (another part of the same file), then takes the branch as one commit.
    private func squash(edit: [String: String] = [:], push: Bool = true) throws {
        try commit(repo, ["list.txt": Self.list([25: "other work"])], "other")
        try git.git(repo, "merge", "-q", "--squash", "feature")
        try commit(repo, edit, "squash")
        if push { try git.git(repo, "push", "-q", "origin", "main") }
    }

    private func info(_ path: String? = nil) throws -> WorktreeInfo {
        try XCTUnwrap(WorktreeInspector().inspectOne(repo: repo, path: path ?? wt))
    }

    private func assertKept(_ path: String? = nil, _ message: String = "", line: UInt = #line) throws {
        let i = try info(path)
        XCTAssertFalse(i.merged, message, line: line)
        XCTAssertFalse(i.squashMerged, message, line: line)
        let item = i.cleanItem(idleDays: 0)
        XCTAssertEqual(item.safety, .keep, message + item.reason, line: line)
        XCTAssertNil(item.action, line: line)
    }

    private func objectCount() -> Int {
        (FileManager.default.enumerator(atPath: repo + "/.git/objects")?.allObjects as? [String] ?? [])
            .filter { FS.kind(repo + "/.git/objects/" + $0) == .file }.count
    }

    func testSquashMergedIsSafeAndRemovedWithItsBranchKept() throws {
        try assertKept(nil, "before the merge: ")
        try squash()
        // Main changes the same lines again later: the squash commit is still there.
        try commit(repo, ["list.txt": Self.list([3: "changed again", 25: "other work"])], "later")
        try git.git(repo, "push", "-q", "origin", "main")

        let before = objectCount()
        let one = try info()
        XCTAssertEqual(objectCount(), before, "a scan writes nothing into the repo")
        XCTAssertTrue(one.squashMerged)
        XCTAssertEqual(one.unpushed, 0)
        XCTAssertTrue(one.isDone)
        XCTAssertEqual(WorktreeInspector().scan(repos: [repo]), [one], "full scan = re-check")
        let item = one.cleanItem(idleDays: 0)
        XCTAssertEqual(item.safety, .safe, item.reason)
        XCTAssertEqual(item.reason, L("Clean, squash merged"))
        XCTAssertEqual(item.action, .gitWorktreeRemove(repo: repo, path: one.path, branch: nil), "its branch never goes with it")

        let tip = try git.git(wt, "rev-parse", "HEAD")
        let out = env.executor(deleteMergedBranches: true).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(wt))
        XCTAssertEqual(try git.git(repo, "rev-parse", "feature"), tip, "main lacks its commits: they stay")
    }

    /// `git branch -d` accepts a branch that is on its own remote branch, though main lacks its commits.
    func testPushedBranchIsKeptToo() throws {
        try git.git(wt, "push", "-q", "-u", "origin", "feature")
        try squash()
        let runner = RecordingRunner()
        let out = env.executor(runner: runner, deleteMergedBranches: true)
            .execute([try info().cleanItem(idleDays: 0)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(runner.gitArgs.contains { $0.first == "branch" })
        XCTAssertNoThrow(try git.git(repo, "rev-parse", "--verify", "refs/heads/feature"))
    }

    /// The Executor checks for itself, whatever the action names.
    func testExecutorKeepsABranchMainLacks() throws {
        try git.git(wt, "push", "-q", "-u", "origin", "feature")
        try squash()
        var item = try info().cleanItem(idleDays: 0)
        item.action = .gitWorktreeRemove(repo: repo, path: item.path, branch: "feature")
        let runner = RecordingRunner()
        let out = env.executor(runner: runner, deleteMergedBranches: true).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(runner.gitArgs.contains { $0.first == "branch" })
        XCTAssertNoThrow(try git.git(repo, "rev-parse", "--verify", "refs/heads/feature"))
    }

    func testCommitAfterTheSquashIsKept() throws {
        try squash()
        let listed = try info().cleanItem(idleDays: 0)
        XCTAssertEqual(listed.safety, .safe, listed.reason)
        try commit(wt, ["list.txt": Self.list([3: "three", 4: "four"])], "more, in a file main has")
        try assertKept()
        let out = env.executor().execute([listed], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped, out.first?.reason ?? "")
        XCTAssertTrue(FS.exists(wt))
    }

    func testUncommittedFilesKeepASquashMergedWorktree() throws {
        try squash()
        try env.write(wt + "/draft.txt", "draft")
        try assertKept()
        try FileManager.default.removeItem(atPath: wt + "/draft.txt")
        try env.write(wt + "/new file.txt", "edited\n")
        try assertKept()
    }

    func testEditedSquashIsKept() throws {
        // Same files, but main got another version of one (only the indentation differs).
        try squash(edit: ["new file.txt": "  new\n"])
        try assertKept()
    }

    func testOnlyPartOfTheBranchInMainIsKept() throws {
        try commit(repo, ["list.txt": Self.list([3: "three"])], "first half only")
        try git.git(repo, "push", "-q", "origin", "main")
        try assertKept()
    }

    func testSquashNotOnTheRemoteIsKept() throws {
        try squash(push: false)
        try assertKept(nil, "only the local main has it: ")
        try git.git(repo, "remote", "remove", "origin")
        try assertKept(nil, "no remote: ")
    }

    func testBranchWithNoNetChangeIsKept() throws {
        let other = env.home + "/worktrees/undone"
        try git.git(repo, "worktree", "add", "-q", "-b", "undone", other)
        try commit(other, ["idea.txt": "idea\n"], "idea")
        try git.git(other, "rm", "-q", "idea.txt")
        try git.git(other, "commit", "-q", "-m", "undo")
        try assertKept(other)
    }

    /// Nothing but its HEAD knows the commits of a detached worktree, unless a remote has them.
    func testDetachedNeedsItsCommitsOnARemote() throws {
        try squash()
        let detached = env.home + "/worktrees/detached"
        try git.git(repo, "worktree", "add", "-q", "--detach", detached, "feature")
        try assertKept(detached)
        try git.git(repo, "push", "-q", "origin", "feature")
        XCTAssertTrue(try info(detached).squashMerged)
        // A count that fails says nothing about what is pushed.
        let runner = RecordingRunner()
        runner.fake = { $0.contains("rev-list") ? ShellResult(out: "", err: "fatal: bad object", code: 128) : nil }
        let i = try XCTUnwrap(WorktreeInspector(runner: runner).inspectOne(repo: repo, path: detached))
        XCTAssertFalse(i.merged)
    }

    func testOutOfTimeMeansNotMerged() throws {
        try squash()
        XCTAssertTrue(WorktreeInspector().isSquashMerged(wt, into: "origin/main"))
        var inspector = WorktreeInspector()
        inspector.squashTime = 0
        XCTAssertFalse(inspector.isSquashMerged(wt, into: "origin/main"))
    }

    func testCustomMergeDriverIsNotTrustedOrRun() throws {
        try squash()
        let ran = env.base + "/driver-ran"
        try git.git(repo, "config", "merge.mine.driver", "touch '\(ran)'")
        try env.write(repo + "/.git/info/attributes", "* merge=mine\n")
        try assertKept()
        XCTAssertFalse(FS.exists(ran))
    }

    /// `union` keeps both sides, so a line the branch deleted may still be in main.
    func testUnionMergeIsNotTrusted() throws {
        try squash()
        try env.write(repo + "/.git/info/attributes", "*.txt merge=union\n")
        try assertKept()
        try env.write(repo + "/.git/info/attributes", "")
        XCTAssertTrue(try info().squashMerged)
        try git.git(repo, "config", "merge.default", "union")
        try assertKept()
    }

    /// More changed files than one command takes: this used to quit the app during a scan. Each part is
    /// checked, also the last one.
    func testThousandsOfChangedFiles() throws {
        let names = (1...4200).map { String(format: "many/%04d.txt", $0) }
        try commit(wt, Dictionary(uniqueKeysWithValues: names.map { ($0, "x\n") }), "many")
        try assertKept(nil, "before the merge: ")
        try squash()
        XCTAssertTrue(try info().squashMerged)
        try env.write(repo + "/.git/info/attributes", "many/4200.txt merge=union\n")
        try assertKept()
    }

    /// git before 2.38 has no `merge-tree --write-tree`.
    func testOldGitKeepsIt() throws {
        try squash()
        let runner = RecordingRunner()
        runner.fake = { $0.contains("merge-tree") ? ShellResult(out: "", err: "usage: git merge-tree", code: 129) : nil }
        let i = try XCTUnwrap(WorktreeInspector(runner: runner).inspectOne(repo: repo, path: wt))
        XCTAssertFalse(i.merged)
        XCTAssertTrue(runner.gitArgs.contains { $0.first == "merge-tree" })
    }
}
