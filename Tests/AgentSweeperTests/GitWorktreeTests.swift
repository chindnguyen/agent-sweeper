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

    /// `git status` out of time says nothing: that is not a worktree with nothing changed.
    func testAStatusWithNoAnswerKeepsTheWorktree() throws {
        let (repo, wt) = try git.repoWithWorktree()
        let runner = RecordingRunner()
        runner.fake = { args in
            args.contains("status") && !args.contains("--ignored=traditional")
                ? ShellResult(out: "", err: "timed out after 120 s", code: -2) : nil
        }
        let info = try XCTUnwrap(WorktreeInspector(runner: runner).inspectOne(repo: repo, path: wt))
        XCTAssertEqual(info.cleanItem(idleDays: 0).safety, .keep)
    }

    /// Merged into a local main only, and the unpushed count gives no answer: not "nothing unpushed".
    func testAnUnpushedCountWithNoAnswerKeepsTheWorktree() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try git.git(repo, "remote", "remove", "origin")
        let runner = RecordingRunner()
        runner.fake = { $0.contains("rev-list") ? ShellResult(out: "", err: "timed out after 120 s", code: -2) : nil }
        let info = try XCTUnwrap(WorktreeInspector(runner: runner).inspectOne(repo: repo, path: wt))
        XCTAssertTrue(info.merged)
        XCTAssertEqual(info.cleanItem(idleDays: 0).safety, .keep)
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

    /// A clean, merged worktree whose `.gitignore`d folders are `ignored`, and another repo to put inside it.
    private func worktreeAndOtherRepo(ignored: String) throws -> (repo: String, wt: String, other: String) {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(repo + "/.git/info/exclude", ignored)
        let other = try env.mkdir(env.home + "/projects/other")
        try git.git(other, "init", "-q", "-b", "main")
        try env.write(other + "/a.txt", "a\n")
        try git.git(other, "add", "a.txt")
        try git.git(other, "commit", "-q", "-m", "a")
        return (repo, wt, other)
    }

    /// Git in the outer repo knows nothing about a worktree of another repo in an ignored folder, and
    /// removes it with the outer one.
    func testWorktreeWithAnotherReposWorktreeInAnIgnoredFolderIsKept() throws {
        let (repo, wt, other) = try worktreeAndOtherRepo(ignored: ".wt/\n")
        let listed = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(listed.safety, .safe, listed.reason)
        let inner = wt + "/.wt/deep/er/other"
        try git.git(other, "worktree", "add", "-q", "-b", "inner", inner)
        try env.write(inner + "/draft.txt", "not committed")

        let now = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(now.safety, .keep)
        XCTAssertNil(now.action)
        XCTAssertEqual(now.reason, L("contains git checkout \(".wt/deep/er/other")"))
        XCTAssertEqual(WorktreeInspector().scan(repos: [repo]).first?.inner, .found(".wt/deep/er/other"))
        for trigger in [Trigger.manual, .auto] {   // made after the scan: the re-check stops it
            let out = env.executor(autoCleanCategories: [.worktrees]).execute([listed], trigger: trigger)
            XCTAssertEqual(out.first?.result, .skipped)
            XCTAssertEqual(out.first?.reason, L("State changed since the scan: \(now.reason)"))
        }
        XCTAssertTrue(FS.exists(inner + "/draft.txt"))
    }

    func testWorktreeWithACloneInAnIgnoredFolderIsKept() throws {
        let (repo, wt, other) = try worktreeAndOtherRepo(ignored: "tmp/\n")
        let listed = try scanItem(repo: repo, wt: wt)
        try env.mkdir(wt + "/tmp")
        try git.git(other, "clone", "-q", other, wt + "/tmp/clone")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .keep, "a clone the user made, even without changes")
        XCTAssertEqual(env.executor().execute([listed], trigger: .manual).first?.result, .skipped)
        XCTAssertTrue(FS.exists(wt + "/tmp/clone/a.txt"))
        // Not a valid repo: still not ours to judge.
        try FileManager.default.removeItem(atPath: wt + "/tmp/clone")
        try env.mkdir(wt + "/tmp/odd/.git")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .keep)
    }

    func testAFolderThatCannotBeReadKeepsTheWorktree() throws {
        let (repo, wt, _) = try worktreeAndOtherRepo(ignored: "tmp/\n")
        let closed = try env.mkdir(wt + "/tmp/closed")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .safe)
        chmod(closed, 0)
        defer { chmod(closed, 0o755) }
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .keep)
        XCTAssertEqual(item.reason, L("could not look inside \("tmp/closed")"))
    }

    /// A link to a repo elsewhere: removing the worktree only removes the link.
    func testALinkToARepoDoesNotKeepTheWorktree() throws {
        let (repo, wt, other) = try worktreeAndOtherRepo(ignored: "tmp/\n")
        try env.mkdir(wt + "/tmp")
        try FileManager.default.createSymbolicLink(atPath: wt + "/tmp/link", withDestinationPath: other)
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe, item.reason)
        XCTAssertEqual(env.executor().execute([item], trigger: .manual).first?.result, .done)
        XCTAssertTrue(FS.exists(other + "/a.txt"))
    }

    /// SwiftPM and others clone dependencies with a real `.git`: ignored only while nothing in them is the user's.
    func testDependencyClonesCountOnlyWhenTouched() throws {
        let (repo, wt, other) = try worktreeAndOtherRepo(ignored: ".build/\n")
        let dep = wt + "/.build/checkouts/other"
        func reset() throws {
            try? FileManager.default.removeItem(atPath: wt + "/.build")
            try env.mkdir(wt + "/.build/checkouts")
            try git.git(other, "clone", "-q", other, dep)
        }
        func safety() throws -> Safety { try scanItem(repo: repo, wt: wt).safety }

        try reset()
        XCTAssertEqual(try safety(), .safe)

        try env.write(dep + "/a.txt", "edited\n")
        XCTAssertEqual(try safety(), .keep, "changed file")
        try git.git(dep, "stash", "-q")
        XCTAssertEqual(try safety(), .keep, "stash")

        try reset()
        try env.write(dep + "/new.txt")
        XCTAssertEqual(try safety(), .keep, "untracked file")
        try env.write(dep + "/.git/info/exclude", "new.txt\n")
        XCTAssertEqual(try safety(), .keep, "ignored file")

        try reset()
        try git.git(dep, "checkout", "-q", "-b", "mine")
        try git.git(dep, "commit", "-q", "--allow-empty", "-m", "mine")
        try git.git(dep, "checkout", "-q", "main")
        XCTAssertEqual(try safety(), .keep, "commit on another branch")

        try reset()
        try git.git(dep, "checkout", "-q", "--detach")
        XCTAssertEqual(try safety(), .safe, "how SwiftPM leaves it")
        try git.git(dep, "commit", "-q", "--allow-empty", "-m", "mine")
        try git.git(dep, "tag", "mine")
        XCTAssertEqual(try safety(), .keep, "commit that only a local tag has")
        try git.git(dep, "tag", "-d", "mine")
        try git.git(dep, "checkout", "-q", "main")
        XCTAssertEqual(try safety(), .keep, "commit that only the reflog has")

        try reset()
        try git.git(dep, "tag", "v1")
        try git.git(dep, "remote", "remove", "origin")
        XCTAssertEqual(try safety(), .keep, "no remote")

        try reset()
        try git.git(dep, "update-index", "--assume-unchanged", "a.txt")
        try env.write(dep + "/a.txt", "edited\n")
        XCTAssertEqual(try safety(), .keep, "edit hidden from status")

        try reset()
        try git.git(dep, "worktree", "add", "-q", "--detach", env.home + "/worktrees/of-dep")
        XCTAssertEqual(try safety(), .keep, "has a worktree elsewhere")

        try reset()
        try FileManager.default.removeItem(atPath: dep + "/.git/HEAD")
        XCTAssertEqual(try safety(), .keep, "broken: git would answer for the worktree around it")

        try reset()
        try git.git(other, "worktree", "add", "-q", "--detach", wt + "/.build/checkouts/linked")
        XCTAssertEqual(try safety(), .keep, "a worktree is never a dependency")
    }

    /// A dependency's own submodules have a `.git` file.
    func testDependencySubmodules() throws {
        let (repo, wt, other) = try worktreeAndOtherRepo(ignored: ".build/\n")
        let lib = try env.mkdir(env.home + "/projects/lib")
        try git.git(lib, "init", "-q", "-b", "main")
        try git.git(lib, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", other, "sub")
        try git.git(lib, "commit", "-q", "-m", "sub")
        try env.mkdir(wt + "/.build/checkouts")
        let dep = wt + "/.build/checkouts/lib"
        try git.git(lib, "-c", "protocol.file.allow=always", "clone", "-q", "--recurse-submodules", lib, dep)
        XCTAssertEqual(FS.kind(dep + "/sub/.git"), .file)
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .safe, item.reason)
        // On a branch the parent does not see.
        try git.git(dep + "/sub", "checkout", "-q", "-b", "mine")
        try git.git(dep + "/sub", "commit", "-q", "--allow-empty", "-m", "mine")
        try git.git(dep + "/sub", "checkout", "-q", "main")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .keep)
        // Its commit stays in `.git/modules` when the submodule is no longer checked out.
        try git.git(dep, "submodule", "--quiet", "deinit", "-f", "sub")
        XCTAssertFalse(FS.exists(dep + "/sub/.git"))
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .keep)
    }

    /// A bare repo has no `.git`; SwiftPM's own mirrors are the exception.
    func testBareRepoInAnIgnoredFolderKeepsTheWorktree() throws {
        let (repo, wt, other) = try worktreeAndOtherRepo(ignored: "tmp/\n.build/\n")
        try env.mkdir(wt + "/.build/repositories")
        try git.git(other, "clone", "-q", "--mirror", other, wt + "/.build/repositories/other-1a2b")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .safe)
        try env.mkdir(wt + "/tmp")
        try git.git(other, "clone", "-q", "--bare", other, wt + "/tmp/b.git")
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .keep)
        XCTAssertEqual(item.reason, L("contains git checkout \("tmp/b.git")"))
    }

    func testDependencyFolders() {
        for yes in [".build/checkouts/a", "sub/.build/checkouts/a", "build/SourcePackages/checkouts/a", ".terraform/modules/a",
                    "node_modules/a", "node_modules/@s/a", "node_modules/.pnpm/a@1/node_modules/a"] {
            XCTAssertTrue(WorktreeInspector.isDependencyFolder(yes), yes)
        }
        for no in ["a", "checkouts/a", ".build/a", ".build/checkouts/a/b", "node_modules/a/b", "node_modules/.wt/a", "vendor/a", "node_modules"] {
            XCTAssertFalse(WorktreeInspector.isDependencyFolder(no), no)
        }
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

    /// Ignored files go with the worktree without a word from git: one that exists nowhere else makes it "to
    /// review", with its name; build output and copies of the main checkout's files do not.
    func testIgnoredFilesFoundNowhereElseNeedReview() throws {
        L10n.override = .en
        defer { L10n.override = nil }
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(repo + "/.git/info/exclude", ".env*\nnode_modules/\nbuild/\ndata/\n*.log\n")
        for f in ["node_modules/a/.env", "node_modules/a/index.js", "build/app.js", "npm-debug.log"] { try env.write(wt + "/" + f) }
        try env.write(repo + "/.env", "KEY=1")
        try env.write(wt + "/.env", "KEY=1")
        let safe = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(safe.safety, .safe, safe.reason)

        // Edited here, a local database, an archive in the build folder.
        try env.write(wt + "/.env", "KEY=2")
        try env.write(wt + "/data/deep/dev.sqlite")
        try env.write(wt + "/build/out/App.xcarchive/Info.plist")
        let now = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(now.safety, .review)
        XCTAssertEqual(now.reason, "Only in this worktree, not in git: .env, build/out/App.xcarchive/, data/deep/dev.sqlite")
        XCTAssertEqual(now.action?.kind, .gitWorktreeRemove)
        XCTAssertTrue(AutoCleanSelector.select([now], categories: [.worktrees]).isEmpty)

        // Picked before the files were there, or before one more: nothing is removed.
        for trigger in [Trigger.manual, .auto] {
            let out = env.executor(autoCleanCategories: [.worktrees]).execute([safe], trigger: trigger)
            XCTAssertEqual(out.first?.result, .skipped, "\(trigger)")
        }
        try env.write(wt + "/.env.local", "KEY=3")
        XCTAssertEqual(env.executor().execute([now], trigger: .manual).first?.result, .skipped)
        XCTAssertTrue(FS.exists(wt + "/data/deep/dev.sqlite"))

        // Agreed to with every name shown.
        let last = try scanItem(repo: repo, wt: wt)
        XCTAssertTrue(last.reason.hasSuffix("+1 more"), last.reason)
        let out = env.executor(inUse: FakeInUse()).execute([last], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(wt))
    }

    /// Main links a folder to the one in the worktree: the same file seen twice is not a copy.
    func testACopyBehindALinkInTheMainCheckoutDoesNotCount() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(repo + "/.git/info/exclude", "data\n")
        try env.write(wt + "/data/deep/dev.sqlite", "rows")
        try FileManager.default.createSymbolicLink(atPath: repo + "/data", withDestinationPath: wt + "/data")
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: wt + "/data/deep/dev.sqlite", andPath: repo + "/data/deep/dev.sqlite"))
        XCTAssertEqual(WorktreeInspector().localFiles(in: wt, repo: repo).names, ["data/deep/dev.sqlite"])
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .review)

        // A copy of its own, in a real folder.
        try FileManager.default.removeItem(atPath: repo + "/data")
        try env.write(repo + "/data/deep/dev.sqlite", "rows")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .safe)
    }

    func testIgnoredFolderTooLargeToReadIsNamedAsAWhole() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(repo + "/.git/info/exclude", "data/\nlinked\n")
        for n in 0..<5 { try env.write(wt + "/data/\(n).txt") }
        try FileManager.default.createSymbolicLink(atPath: wt + "/linked", withDestinationPath: env.outside)
        XCTAssertEqual(WorktreeInspector().localFiles(in: wt, repo: repo, limit: 3).names, ["data/"])
        XCTAssertEqual(WorktreeInspector().localFiles(in: wt, repo: repo).names.count, 5)
        XCTAssertTrue(WorktreeInspector().localFiles(in: env.outside, repo: repo).isUnknown)
    }

    /// A huge build folder must not hide a database next to it.
    func testBuildOutputDoesNotUseUpTheLook() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(repo + "/.git/info/exclude", "data/\n")
        for n in 0..<80 { try env.write(wt + "/data/build/\(n).o") }
        try env.write(wt + "/data/db/pg/dev.sqlite")
        XCTAssertEqual(WorktreeInspector().localFiles(in: wt, repo: repo, limit: 4).names, ["data/db/pg/dev.sqlite"])
        // Nor what another build folder made to ship.
        try env.write(wt + "/data/z/build/App.ipa")
        XCTAssertEqual(WorktreeInspector().localFiles(in: wt, repo: repo, limit: 6).names, ["data/db/pg/dev.sqlite", "data/z/build/App.ipa"])
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .review)
        let sheet = ConfirmModel(items: [item])
        XCTAssertTrue(try XCTUnwrap(sheet.localFilesWarning).contains("data/db/pg/dev.sqlite"), "said before it is deleted")
    }

    func testSymbolsKeptOutsideBuildOutputAreNamed() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(repo + "/.git/info/exclude", "symbols/\nbuild/\n")
        try env.write(wt + "/build/Release/App.app.dSYM/Contents/Info.plist")
        XCTAssertTrue(WorktreeInspector().localFiles(in: wt, repo: repo).isEmpty, "every build writes one")
        try env.write(wt + "/symbols/App.app.dSYM/Contents/Info.plist")
        XCTAssertEqual(WorktreeInspector().localFiles(in: wt, repo: repo).names, ["symbols/App.app.dSYM/"])
    }

    func testDirtyWorktreeIsKeptByScan() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try env.write(wt + "/new.txt")
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .keep)
        XCTAssertNil(item.action)
        XCTAssertFalse(item.isSelectable)
    }

    /// `status` is silent about edits to files marked skip-worktree or assume-unchanged, and
    /// `git worktree remove` deletes them.
    func testFilesGitWasToldToIgnoreKeepTheWorktree() throws {
        let (repo, _) = try git.repoWithWorktree()
        for flag in ["skip-worktree", "assume-unchanged"] {
            let wt = env.home + "/worktrees/" + flag
            try git.git(repo, "worktree", "add", "-q", "-b", flag, wt)
            let safe = try scanItem(repo: repo, wt: wt)
            XCTAssertEqual(safe.safety, .safe, safe.reason)
            let file = "README.md"
            try git.git(wt, "update-index", "--" + flag, file)
            try env.write(wt + "/" + file, "my local settings\n")
            XCTAssertEqual(try git.git(wt, "status", "--porcelain"), "", "git says nothing")

            XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .keep, flag)
            // Listed as safe before the edit: checked again right before removal.
            XCTAssertNotEqual(env.executor().execute([safe], trigger: .manual).first?.result, .done, flag)
            XCTAssertEqual(try String(contentsOfFile: wt + "/" + file, encoding: .utf8), "my local settings\n")

            // Not on disk, as in a sparse checkout: nothing to lose.
            if flag == "skip-worktree" {
                try FileManager.default.removeItem(atPath: wt + "/" + file)
                XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .safe)
            }
        }
    }

    func testHiddenFilesAreParsed() {
        XCTAssertEqual(WorktreeInspector.parseHidden("H a.txt\0S b c.txt\0h d.txt\0s e.txt\0"), ["b c.txt", "d.txt", "e.txt"])
        XCTAssertEqual(WorktreeInspector.parseHidden(""), [])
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

    /// A list git could not give is not "no other worktrees": nothing is pruned.
    func testPruneRefusedWhenGitCannotListTheWorktrees() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try FileManager.default.removeItem(atPath: wt)
        let runner = RecordingRunner()
        runner.fake = { $0.contains("list") ? ShellResult(out: "", err: "timed out after 120 s", code: -2) : nil }
        XCTAssertNotNil(Executor.unsafePruneSibling(repo: repo, except: wt, runner: runner))
        XCTAssertNil(Executor.unsafePruneSibling(repo: repo, except: wt, runner: ProcessRunner()))
    }

    /// `git worktree remove` stopped halfway: `.git` is gone, the rest is not. Never "folder is gone".
    func testFolderLeftByAStoppedRemovalGoesToTheTrash() throws {
        let (repo, wt) = try git.repoWithWorktree()
        try FileManager.default.removeItem(atPath: wt + "/.git")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt, idleDays: 7).safety, .keep, "used just now")
        let item = try scanItem(repo: repo, wt: wt)
        XCTAssertEqual(item.safety, .review)
        XCTAssertEqual(item.action, .trash([wt]))
        let info = try XCTUnwrap(WorktreeInspector().scan(repos: [repo]).first)
        XCTAssertTrue(info.isLeftover)
        XCTAssertEqual(info.threshold(idleDays: 7, mergedIdleDays: 3), 7, "nobody knows its work is done")

        let ops = RecordingFileOps()
        XCTAssertEqual(env.executor(rechecker: PassThroughRechecker(), fileOps: ops, inUse: FakeInUse([wt]))
            .execute([item], trigger: .manual).first?.result, .skipped, "something runs in it")
        XCTAssertEqual(env.executor(fileOps: ops, inUse: FakeInUse()).execute([item], trigger: .auto).first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertEqual(env.executor(rechecker: PassThroughRechecker(), fileOps: ops, inUse: FakeInUse())
            .execute([item], trigger: .manual).first?.result, .done)
        XCTAssertEqual(ops.trashed, [wt])

        // Someone's repo inside: left alone.
        try env.mkdir(wt + "/clone/.git")
        XCTAssertEqual(try scanItem(repo: repo, wt: wt).safety, .keep)
    }

    /// A project folder that is a repo: its worktrees can be removed, the folder itself never.
    func testAProjectFolderMayBeTheRepo() throws {
        let (repo, wt) = try git.repoWithWorktree()
        XCTAssertEqual(RepoIndex.findRepos(root: repo), [repo])
        let item = try scanItem(repo: repo, wt: wt)
        // Temporary folders are never project roots, so the check is made with one that may be.
        let allowed = PathAllowlist(home: env.home, projectFolders: ["/Users/Shared"])
        XCTAssertNil(allowed.refusal(.gitWorktreePrune(repo: "/Users/Shared", path: "/Users/Shared/x")))
        XCTAssertNotNil(allowed.refusal(.delete(["/Users/Shared"])))
        XCTAssertNotNil(allowed.refusal(.gitWorktreePrune(repo: env.home, path: wt)))
        XCTAssertNil(allowed.refusal(try XCTUnwrap(item.action)))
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
