import XCTest

/// `agent-sweeper clean` from end to end, really deleting, only inside a throwaway fake HOME.
final class CLICleanCommandTests: XCTestCase {
    private var env: TestEnv!
    private var suite = ""
    private var defaults: UserDefaults!
    private var npm = "", uv = ""

    override func setUpWithError() throws {
        env = try TestEnv()
        suite = "AgentSweeperTests.cliclean." + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        L10n.override = .en
        npm = env.home + "/.npm/_cacache"
        uv = env.home + "/.cache/uv"
        for p in [npm, uv] {
            try env.write(p + "/content", String(repeating: "x", count: 50_000))
            try age(p)
        }
    }

    override func tearDown() {
        L10n.override = nil
        defaults.removePersistentDomain(forName: suite)
        env.cleanup()
    }

    /// Two days old: anything touched within the hour is kept.
    private func age(_ path: String) throws {
        let fm = FileManager.default
        let old: [FileAttributeKey: Any] = [.modificationDate: Date().addingTimeInterval(-2 * 86_400)]
        for f in try fm.subpathsOfDirectory(atPath: path) { try fm.setAttributes(old, ofItemAtPath: path + "/" + f) }
        try fm.setAttributes(old, ofItemAtPath: path)
    }

    private struct FakeInUse: InUseChecking {
        var used: String?
        func reason(for paths: [String]) -> String? { used.map(paths.contains) == true ? "In use by node" : nil }
    }

    private var support: URL { URL(fileURLWithPath: env.base + "/support") }

    private func run(_ args: [String], real: Bool = true, directory: String = "/work", used: String? = nil,
                     ask: ((String) -> String?)? = nil) -> (code: Int32, out: String, err: String) {
        var out = "", err = ""
        var vars = [AppEnvironment.homeKey: env.home]
        if real { vars[AppEnvironment.allowRealActionsKey] = "1" }
        let app = AppEnvironment(bundleID: "app.chind.AgentSweeper.dev", info: [:], environment: vars,
                                 realHome: env.base + "/real", applicationSupport: support)
        let cli = CLI(environment: app, settings: AppSettings(defaults: defaults), hasBundle: true, version: "1",
                      runningApps: FakeRunningApps(), inUse: FakeInUse(used: used), directory: directory, ask: ask,
                      out: { out += $0 + "\n" }, err: { err += $0 + "\n" })
        return (cli.run(args), out, err)
    }

    private func object(_ s: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any], s)
    }

    private func code(_ args: [String] = ["clean", "caches", "--json"], directory: String = "/work") throws -> String {
        try XCTUnwrap(try object(run(args, directory: directory).out)["code"] as? String)
    }

    func testListsThenCleansExactlyThatList() throws {
        let first = run(["clean", "caches"])
        XCTAssertEqual(first.code, 0, first.err)
        XCTAssertTrue(FS.exists(npm) && FS.exists(uv), "listing deletes nothing")
        for s in ["npm cache", "uv cache", "SUMMARY", "Deleted for good", "2 items", "Nothing has been deleted yet", "agent-sweeper clean --yes "] {
            XCTAssertTrue(first.out.contains(s), "\(s) in\n\(first.out)")
        }
        // Appears after the list: not on it, so not touched.
        let late = env.home + "/Library/Caches/pip"
        try env.write(late + "/x")
        try age(late)

        let r = run(["clean", "--yes"])
        XCTAssertEqual(r.code, 0, r.out + r.err)
        XCTAssertTrue(r.out.hasPrefix("CLEANED: 2 items"), r.out)
        XCTAssertFalse(FS.exists(npm) || FS.exists(uv))
        XCTAssertTrue(FS.exists(late))
        XCTAssertEqual(run(["clean", "--yes"]).code, 4, "a list is used once")
        let history = HistoryStore(directory: support.appendingPathComponent("app.chind.AgentSweeper.dev")).load()
        XCTAssertEqual(history.map(\.trigger), [.cli, .cli])
    }

    func testJSONSteps() throws {
        let list = try object(run(["clean", "caches", "--json"]).out)
        XCTAssertEqual(list["applied"] as? Bool, false)
        let code = try XCTUnwrap(list["code"] as? String)
        XCTAssertEqual(list["next"] as? String, "agent-sweeper clean --yes \(code)")
        XCTAssertEqual((list["summary"] as? [String: Any])?["count"] as? Int, 2)
        let done = try object(run(["clean", "--yes", code, "--json"], directory: "/elsewhere").out)
        XCTAssertEqual(done["applied"] as? Bool, true)
        XCTAssertEqual((done["items"] as? [[String: Any]])?.map { $0["result"] as? String }, ["done", "done"])
        XCTAssertFalse(FS.exists(npm))
    }

    func testOnlyYCleansWhenAsked() {
        for no in ["", "n", "N", "yes", "Yes", "yy", "1", nil] as [String?] {
            var asked = ""
            let r = run(["clean", "caches"], ask: { asked = $0; return no })
            XCTAssertEqual(r.code, 0)
            XCTAssertTrue(asked.hasPrefix("Clean these 2 items ("), asked)
            XCTAssertTrue(asked.hasSuffix("[y/N] "))
            XCTAssertTrue(r.out.contains("Nothing was deleted."), r.out)
            XCTAssertTrue(FS.exists(npm) && FS.exists(uv), "\(no ?? "nil")")
        }
        XCTAssertEqual(run(["clean", "--yes"]).code, 4, "a list that was asked about is never left waiting")
        XCTAssertEqual(run(["clean", "caches"], ask: { _ in "Y" }).code, 0)
        XCTAssertFalse(FS.exists(npm) || FS.exists(uv))
    }

    func testBareYesNeverCleansAListFromElsewhere() throws {
        XCTAssertEqual(run(["clean", "--yes"]).code, 4)
        let other = try code(directory: "/other")
        XCTAssertEqual(run(["clean", "--yes"]).code, 4, "made in another folder")
        XCTAssertEqual(run(["clean", "--yes", "build"], directory: "/other").code, 4, "other categories")
        _ = try code(["clean", "--json"], directory: "/other")
        let several = run(["clean", "--yes"], directory: "/other")
        XCTAssertEqual(several.code, 4)
        XCTAssertTrue(several.err.contains(other), several.err)
        XCTAssertTrue(FS.exists(npm))
        XCTAssertEqual(run(["clean", "caches", "--yes"], directory: "/other").code, 0)
        XCTAssertFalse(FS.exists(npm))
    }

    /// Another agent's list for the same folder, with other items: neither is guessed.
    func testAListWithOtherItemsDoesNotTakeOverABareYes() throws {
        _ = try code()
        let late = env.home + "/Library/Caches/pip"
        try env.write(late + "/x")
        try age(late)
        _ = try code()
        XCTAssertEqual(run(["clean", "--yes"]).code, 4)
        XCTAssertTrue(FS.exists(npm) && FS.exists(late))
        _ = run(["clean", "caches"], ask: { _ in "n" })
        XCTAssertTrue(run(["clean", "--yes"]).err.contains("no list"), "a no clears what was listed here")
    }

    /// No room for the list file: the list is still shown, without a command to run.
    func testAListThatCannotBeSavedIsStillShown() throws {
        try env.write(support.path + "/app.chind.AgentSweeper.dev/cli-lists", "in the way")
        let o = try object(run(["clean", "caches", "--json"]).out)
        XCTAssertEqual((o["items"] as? [Any])?.count, 2)
        XCTAssertNil(o["code"])
        XCTAssertNil(o["next"])
        XCTAssertNotNil((o["problems"] as? [String: Any])?["list"])
    }

    func testEveryFolderOfAnItemIsShown() throws {
        for d in ["registry/cache", "registry/src", "git/db"] {
            try env.write(env.home + "/.cargo/" + d + "/x")
            try age(env.home + "/.cargo/" + d)
        }
        let r = run(["clean", "caches", "--all"])
        for d in ["registry/cache", "registry/src", "git/db"] { XCTAssertTrue(r.out.contains("~/.cargo/" + d), r.out) }
    }

    private func listed(_ items: [CleanItem]) -> CLICleanOutput {
        let list = CLICleanList(code: "7f3a", created: Date(), directory: "/work", named: [], categories: [.caches, .sessions, .worktrees],
                                items: items.compactMap { CLICleanList.Item($0, loose: $0.category == .worktrees ? CLILooseFiles(names: [".env", "a/build/", "node_modules/"], digest: "") : nil) })
        return CLICleanOutput(list, leftOut: [], scan: CLIScanResult(), saved: true, dryRun: false)
    }

    /// Hundreds of items fit on one screen, and those not shown are still counted.
    func testTheListIsShortAndCountsWhatItDoesNotShow() {
        let sessions = (0..<300).map { n in
            CleanItem(id: "s\(n)", category: .sessions, title: "session-\(n)", path: "/h/s\(n)", repoPath: "/code/app\(n % 10)",
                      safety: .safe, reason: "Worktree deleted · /h/gone/\(n)", bytes: 1_000_000, lastUsed: nil, action: .trash(["/h/s\(n)"]))
        }
        let caches = (0..<20).map { n in
            CleanItem(id: "c\(n)", category: .caches, title: "cache-\(n)", path: "/h/c\(n)", safety: .safe, reason: "r",
                      bytes: 1_000_000, lastUsed: nil, action: .delete(["/h/c\(n)"]))
        }
        let o = listed(caches + sessions)
        let text = CLIText.cleanList(o, named: [], all: false, home: "/h")
        XCTAssertLessThanOrEqual(text.components(separatedBy: "\n").count, 30, text)
        XCTAssertTrue(text.contains("SESSIONS: 300 items"), text)
        XCTAssertTrue(text.contains("app0  (30 items)"), text)
        XCTAssertTrue(text.contains("… and 5 more projects  (150 items)"), text)
        XCTAssertTrue(text.contains("… and 15 more"), text)
        XCTAssertTrue(text.contains("agent-sweeper clean --all"), text)
        XCTAssertFalse(text.contains("/h/s0"), text)
        XCTAssertEqual(o.summary.count, 320)
        XCTAssertEqual(o.items.count, 320, "JSON has every item")
        let all = CLIText.cleanList(o, named: [], all: true, home: "/h")
        for n in 0..<300 { XCTAssertTrue(all.contains("~/s\(n)\n") && all.contains("Worktree deleted · ~/gone/\(n)\n"), "s\(n)") }
    }

    func testEveryWorktreeIsShownWithItsLooseFiles() {
        let items = (0..<30).map { n in
            CleanItem(id: "w\(n)", category: .worktrees, title: "tree-\(n).", path: "/w/\(n)", repoPath: n < 15 ? "/a/app" : "/b/app",
                      safety: .safe, reason: "r", bytes: 1, lastUsed: nil, action: .gitWorktreeRemove(repo: "/a/app", path: "/w/\(n)", branch: nil))
        }
        let text = CLIText.cleanList(listed(items), named: [.worktrees], all: false, home: "/h")
        for n in 0..<30 { XCTAssertTrue(text.contains("tree-\(n).  (not in git: .env, + 2 build folders)"), text) }
        XCTAssertTrue(CLIText.cleanList(listed(items), named: [.worktrees], all: true, home: "/h").contains(".env, a/build/, node_modules/"))
        XCTAssertFalse(text.contains("Moved to Trash"), text)
        XCTAssertTrue(text.contains("/a/app") && text.contains("/b/app"), "two projects with one name: \(text)")
        XCTAssertTrue(text.contains("agent-sweeper clean worktrees --all"), text)
    }

    /// Sizes that could not be measured are "?", never "0 MB"; without a project the title stands in.
    func testUnknownSizesAndProjects() {
        let items = (0..<2).map { n in
            CleanItem(id: "s\(n)", category: .sessions, title: "gone-\(n)", path: "/h/s\(n)", safety: .safe, reason: "r",
                      bytes: nil, lastUsed: nil, action: .trash(["/h/s\(n)"]))
        }
        let o = listed(items), text = CLIText.cleanList(o, named: [], all: false, home: "/h")
        XCTAssertFalse(text.contains("0 MB"), text)
        XCTAssertEqual(CLIText.question(o), "Clean these 2 items (?)? [y/N] ")
        XCTAssertTrue(text.contains("?  gone-0  (1 item)") && text.contains("?  gone-1  (1 item)"), text)
        XCTAssertTrue(text.contains("SESSIONS: 2 items, ?"), text)
    }

    func testAllOnlyShowsAndIsRefusedWithYes() throws {
        XCTAssertEqual(run(["clean", "--yes", "--all"]).code, 2)
        XCTAssertTrue(run(["clean", "caches", "--all"], ask: { _ in "n" }).out.contains("Nothing was deleted."))
        XCTAssertTrue(FS.exists(npm))
    }

    func testANewListReplacesTheOldOneAndOldListsExpire() throws {
        let first = try code(), second = try code()
        XCTAssertEqual(run(["clean", "--yes", first]).code, 4)
        let store = CLIListStore(folder: support.appendingPathComponent("app.chind.AgentSweeper.dev/cli-lists"))
        XCTAssertEqual(store.load(now: Date()).map(\.code), [second])
        XCTAssertEqual(store.load(now: Date().addingTimeInterval(16 * 60)), [])
        XCTAssertEqual(run(["clean", "--yes", second]).code, 4, "expired lists are removed")
        XCTAssertTrue(FS.exists(npm))
    }

    /// Looking at other categories does not throw away a list somebody is still reading.
    func testAnEmptyLookElsewhereKeepsTheList() throws {
        let list = try code()
        XCTAssertEqual(run(["clean", "build", "--json"]).code, 0)
        XCTAssertEqual(run(["clean", "build"], ask: { _ in "n" }).code, 0)
        XCTAssertEqual(run(["clean", "--yes", list]).code, 0)
        XCTAssertFalse(FS.exists(npm))
    }

    /// A fake HOME never shows the projects chosen in Settings that lie outside it.
    func testFakeHomeIgnoresRealProjectFolders() throws {
        let settings = AppSettings(defaults: defaults)
        settings.projectFolders = [ProjectFolder(path: env.base + "/real-projects", source: .manual)]
        try env.mkdir(env.base + "/real-projects")
        XCTAssertTrue(run(["scan", "worktrees"]).out.contains("No project folder is set"))
        try env.mkdir(env.home + "/Developer")
        XCTAssertFalse(run(["scan", "worktrees"]).out.contains("real-projects"))
        settings.projectFolders = []
    }

    func testAnItemUsedSinceTheListIsSkipped() throws {
        let list = try code()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: npm + "/content")
        let r = run(["clean", "--yes", list])
        XCTAssertEqual(r.code, 0, "a skip is not a failure")
        XCTAssertTrue(r.out.contains("SKIPPED: 1 item"), r.out)
        XCTAssertTrue(FS.exists(npm))
        XCTAssertFalse(FS.exists(uv))
    }

    func testWhatIsInUseIsLeftOutAndCheckedAgain() throws {
        let list = run(["clean", "caches"], used: npm)
        XCTAssertTrue(list.out.contains("npm cache (In use by node)"), list.out)
        XCTAssertTrue(list.out.contains("1 item"))
        let code = try code()
        XCTAssertTrue(run(["clean", "--yes", code], used: npm).out.contains("In use by node"))
        XCTAssertTrue(FS.exists(npm))
        XCTAssertFalse(FS.exists(uv))
    }

    func testWorktreeInUseIsKeptByScanAndNamedByClean() throws {
        let (_, worktree) = try GitFixture(env: env, daysAgo: 30).repoWithWorktree()
        AppSettings(defaults: defaults).projectFolders = [ProjectFolder(path: env.home + "/projects", source: .manual)]
        XCTAssertTrue(run(["scan", "worktrees", "--all"], used: worktree).out.contains("In use by node"))
        XCTAssertFalse(run(["scan", "worktrees", "--all"]).out.contains("In use by node"))
        let busy = run(["clean", "worktrees"], used: worktree).out
        XCTAssertTrue(busy.contains("Left out, in use") && busy.contains("feature (In use by node)"), busy)
        // Listed while free, in use by the time it is cleaned.
        let list = try code(["clean", "worktrees", "--json"])
        let r = run(["clean", "--yes", list], used: worktree)
        XCTAssertTrue(r.out.contains("In use by node"), r.out)
        XCTAssertTrue(FS.exists(worktree))
        let free = run(["clean", "--yes", try code(["clean", "worktrees", "--json"])])
        XCTAssertFalse(FS.exists(worktree), free.out)
    }

    func testBusyKeepsTheList() throws {
        let list = try code()
        let lock = support.appendingPathComponent(ProcessLock.autoCleanURL.lastPathComponent)
        try ProcessLock.runExclusively(at: lock) {
            XCTAssertEqual(run(["clean", "--yes", list]).code, 5)
        }
        XCTAssertTrue(FS.exists(npm))
        XCTAssertEqual(run(["clean", "--yes", list]).code, 0)
        XCTAssertFalse(FS.exists(npm))
    }

    func testDryRunNeverSaysCleaned() throws {
        let list = run(["clean", "caches"], real: false)
        XCTAssertTrue(list.out.contains("Dry run"), list.out)
        let r = run(["clean", "--yes"], real: false)
        XCTAssertFalse(r.out.contains("Deleted for good"), r.out)
        XCTAssertTrue(r.out.hasPrefix("DRY RUN, nothing was deleted."), r.out)
        XCTAssertFalse(r.out.contains("CLEANED"))
        XCTAssertTrue(FS.exists(npm))
    }

    func testCategoriesThatAreOffOrNeverCleanedHere() {
        for c in ["simulators", "agent-data", "installers", "screenshots"] { XCTAssertEqual(run(["clean", c]).code, 3, c) }
        defaults.set(["build"], forKey: SettingsKey.enabledCategories)
        XCTAssertEqual(run(["clean", "caches"]).code, 3)
        XCTAssertTrue(run(["clean"]).out.contains("Nothing to clean."))
    }

    /// The caller's environment must not turn a folder of its choice into a cache.
    func testCacheVariablesOfTheCallerAreIgnored() throws {
        let mine = env.home + "/work-files"
        try env.write(mine + "/thesis.txt")
        try age(mine)
        setenv("HOMEBREW_CACHE", mine, 1)
        defer { unsetenv("HOMEBREW_CACHE") }
        let r = run(["clean", "caches", "--json"])
        XCTAssertFalse(r.out.contains("work-files"), r.out)
    }

    func testFilesOutsideGitAreShownAndWatched() throws {
        let git = GitFixture(env: env)
        let (_, worktree) = try git.repoWithWorktree()
        let exclude = try git.git(worktree, "rev-parse", "--git-path", "info/exclude")
        try env.write(exclude.hasPrefix("/") ? exclude : worktree + "/" + exclude, ".env\nnode_modules/\n")
        try env.write(worktree + "/.env", "A=1")
        try env.write(worktree + "/node_modules/a/index.js")
        let before = try XCTUnwrap(CLILooseFiles.read(worktree, runner: ProcessRunner()))
        XCTAssertEqual(before.names, [".env", "node_modules/"])
        try env.write(worktree + "/.env", "A=1\nB=2")
        let edited = try XCTUnwrap(CLILooseFiles.read(worktree, runner: ProcessRunner()))
        XCTAssertNotEqual(edited.digest, before.digest)
        // Written in place, deep inside: the ignored folder's own date does not change.
        let h = try XCTUnwrap(FileHandle(forWritingAtPath: worktree + "/node_modules/a/index.js"))
        try h.write(contentsOf: Data("changed".utf8))
        try h.close()
        XCTAssertNotEqual(CLILooseFiles.read(worktree, runner: ProcessRunner())?.digest, edited.digest)
        XCTAssertNil(CLILooseFiles.read(worktree, runner: ProcessRunner(), limit: 2), "too much to compare: left alone")
        XCTAssertNil(CLILooseFiles.read(env.outside, runner: ProcessRunner()), "not a repo: unknown, so not cleaned")
    }

    func testStopKeepsTheRest() throws {
        var asked = 0
        let ops = RecordingFileOps()
        let ex = Executor(policy: ExecutorPolicy(home: env.home, cliCategories: [.caches]), rechecker: DefaultRechecker(idleDays: 0),
                          runningApps: FakeRunningApps(), history: env.history, fileOps: ops, isRoot: { false }, inUse: FakeInUse())
        let out = ex.execute([env.pathItem(npm), env.pathItem(uv)], trigger: .cli, stop: { asked += 1; return asked > 1 ? "Stopped" : nil })
        XCTAssertEqual(out.map(\.result), [.done, .skipped])
        XCTAssertEqual(ops.removed, [npm])
    }
}
