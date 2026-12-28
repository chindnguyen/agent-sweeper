import XCTest

/// DerivedData inside a checkout: real git repos in the sandbox, folders shaped like Xcode's.
final class CheckoutDerivedDataTests: ScannerTestCase {
    private var repo = "", wt = ""

    override func setUpWithError() throws {
        try super.setUpWithError()
        L10n.override = .en
        let git = GitFixture(env: env)
        let made = try git.repoWithWorktree()
        (repo, wt) = (FS.resolvedOrSelf(made.repo), FS.resolvedOrSelf(made.worktree))
        for c in [repo, wt] { try env.mkdir(c + "/App.xcodeproj") }
        // Shared by the repo's worktrees.
        try env.write(repo + "/.git/info/exclude", "build/\n")
    }

    override func tearDown() {
        L10n.override = nil
        super.tearDown()
    }

    /// Unfinished work, so that the worktree itself is not offered.
    private func keepWorktree() throws { try env.write(wt + "/new.txt") }

    @discardableResult
    private func derived(_ checkout: String, _ rel: String, days: Double, workspace: String? = nil) throws -> String {
        let p = checkout + "/" + rel
        for f in ["Build/Products/Debug/App.app/x", "Logs/Build/x", "ModuleCache.noindex/x", "SourcePackages/x"] { try env.write(p + "/" + f) }
        let plist: [String: Any] = ["WorkspacePath": workspace ?? checkout + "/App.xcodeproj",
                                    "LastAccessedDate": Date().addingTimeInterval(-days * 86400)]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: p + "/info.plist"))
        try age(p, days: days)
        return p
    }

    private func context(_ using: InUseChecking = FakeInUse()) -> ScanContext {
        var c = ctx(folders: [env.home + "/projects"])
        c.inUse = using
        return c
    }

    private func found(_ c: ScanContext) async -> [CleanItem] { await scan(DerivedDataScanner(), c) }

    func testTiersByAgeAndCheckout() async throws {
        try keepWorktree()
        try derived(wt, "build/old", days: 8)
        try derived(wt, "build/some", days: 4)
        try derived(wt, "build/new", days: 1)
        try derived(repo, "build/dd", days: 8)
        try derived(repo, "ios/build/dd", days: 31)
        let items = await found(context())
        XCTAssertEqual(items.count, 5)
        let old = try item(items, "feature/build/old")
        XCTAssertEqual(old.safety, .safe)
        XCTAssertEqual(old.reason, "Not built for 7+ days")
        XCTAssertEqual(old.repoPath, repo)
        XCTAssertEqual(old.action, .delete([wt + "/build/old"]))
        let some = try item(items, "feature/build/some")
        XCTAssertEqual(some.safety, .review)
        XCTAssertEqual(some.reason, "Built 4 days ago; the next build starts from scratch")
        XCTAssertEqual(try item(items, "feature/build/new").safety, .keep)
        XCTAssertNil(try item(items, "feature/build/new").action)
        XCTAssertEqual(try item(items, "app/build/dd").safety, .review, "the main checkout waits for staleDays")
        XCTAssertEqual(try item(items, "app/ios/build/dd").safety, .safe)
    }

    func testListsOnlyIgnoredBuildsOfThisCheckout() async throws {
        try derived(repo, "out/dd", days: 40)                                  // not ignored
        try derived(repo, "build/foreign", days: 40, workspace: env.home + "/elsewhere/App.xcodeproj")
        try env.write(repo + "/build/plain/Build/x")                           // no info.plist
        let clone = repo + "/build/clone"
        try derived(clone, "build/dd", days: 40)                               // another checkout inside
        try env.mkdir(clone + "/.git")
        let real = try derived(repo, "build/real", days: 40)
        try FileManager.default.createSymbolicLink(atPath: repo + "/build/link", withDestinationPath: real)
        var items = await found(context())
        XCTAssertEqual(items.map(\.path), [real])

        // A file inside that git tracks is the user's.
        try GitFixture(env: env).git(repo, "add", "-f", "build/real/Logs/Build/x")
        items = await found(context())
        XCTAssertTrue(items.isEmpty)
    }

    func testOnlyWhatXcodeWroteIsDeleted() async throws {
        let dd = try derived(repo, "build/dd", days: 40)
        for f in ["build/App.xcarchive/Info.plist", "build/dd/TestResults/r.xcresult/x", "build/dd/run.log", "build/dd/.DS_Store"] {
            try env.write(repo + "/" + f)
        }
        try age(dd, days: 40)
        let c = context()
        let one = try item(await found(c), "app/build/dd")
        XCTAssertEqual(one.action, .delete(["Logs", "SourcePackages", "ModuleCache.noindex", "Build", "info.plist"].map { dd + "/" + $0 }))
        let out = run([one], c)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(dd + "/Build"))
        for kept in ["build/App.xcarchive/Info.plist", "build/dd/TestResults/r.xcresult/x", "build/dd/run.log"] {
            XCTAssertTrue(FS.exists(repo + "/" + kept), kept)
        }
        let after = await found(c)
        XCTAssertTrue(after.isEmpty)
    }

    func testArchivesKeepIt() async throws {
        for (n, place) in ["Build/Products/App.xcarchive/Info.plist", "Build/Archives/1.2.2/App.xcarchive/Info.plist", "Logs/App.ipa",
                                    "Build/Results/Run.xcresult/Info.plist"].enumerated() {
            let dd = try derived(repo, "build/dd\(n)", days: 40)
            try env.write(dd + "/" + place)
            try age(dd, days: 40)
        }
        let deep = try derived(repo, "build/deep", days: 40)
        try env.write(deep + "/Build/a/b/c/d/e/f/App.xcarchive/Info.plist")
        try derived(repo, "build/package", days: 40)
        try env.write(repo + "/build/package/SourcePackages/checkouts/kit/Tests/fixture.dmg")
        try age(repo + "/build", days: 40)
        let c = context()
        let items = await found(c)
        for n in 0..<4 {
            XCTAssertEqual(try item(items, "app/build/dd\(n)").reason, "Holds an Xcode archive, an exported app or test results", "\(n)")
        }
        XCTAssertEqual(try item(items, "app/build/package").safety, .safe, "a dependency's test file")
        // Too deep for the scan; the check before deleting looks everywhere.
        XCTAssertEqual(run([try item(items, "app/build/deep")], c).first?.result, .skipped)
        XCTAssertTrue(FS.exists(deep + "/Build"))
    }

    func testLogsWithTestResultsStay() async throws {
        let dd = try derived(repo, "build/dd", days: 40)
        for f in ["Test/nightly/Run.xcresult/Info.plist", "App.xcarchive/Info.plist"] { try env.write(dd + "/Logs/" + f) }
        try age(dd, days: 40)
        let c = context()
        let one = try item(await found(c), "app/build/dd")
        XCTAssertEqual(one.action, .delete(["SourcePackages", "ModuleCache.noindex", "Build", "info.plist"].map { dd + "/" + $0 }))
        XCTAssertEqual(run([one], c).first?.result, .done)
        for f in ["Test/nightly/Run.xcresult/Info.plist", "App.xcarchive/Info.plist", "Build/x"] { XCTAssertTrue(FS.exists(dd + "/Logs/" + f), f) }
        XCTAssertFalse(FS.exists(dd + "/Build"))
    }

    func testLinksInsideAreNotFollowed() async throws {
        let dd = try derived(repo, "build/dd", days: 40)
        let mine = env.home + "/test-logs"
        for f in ["Test/Run.xcresult/x", "notes/x"] { try env.write(mine + "/" + f) }
        try FileManager.default.removeItem(atPath: dd + "/Logs")   // test-made folder in the temp sandbox
        try FileManager.default.createSymbolicLink(atPath: dd + "/Logs", withDestinationPath: mine)
        // The link's own date counts too.
        XCTAssertEqual(ProcessRunner().run("/usr/bin/touch", ["-h", "-t", "202001010000", dd + "/Logs"], environment: [:]).code, 0)
        try age(dd, days: 40)
        let c = context()
        let one = try item(await found(c), "app/build/dd")
        XCTAssertEqual(one.action, .delete([dd]))
        XCTAssertEqual(run([one], c).first?.result, .done)
        XCTAssertFalse(FS.exists(dd))
        for f in ["Test/Run.xcresult/x", "notes/x"] { XCTAssertTrue(FS.exists(mine + "/" + f), f) }
    }

    /// Xcode's part that is left after a failure is found again.
    func testPartialFailureIsListedAgain() async throws {
        let dd = try derived(repo, "build/dd", days: 40)
        try env.write(dd + "/run.log")
        try age(dd, days: 40)
        let c = context()
        let one = try item(await found(c), "app/build/dd")
        let rechecker = DefaultRechecker(idleDays: c.idleDays)
        ScanEngine(categories: [.build]).installRechecks(on: rechecker) { c }
        let out = env.executor(rechecker: rechecker, fileOps: FailingAt("ModuleCache.noindex")).execute([one], trigger: .manual)
        XCTAssertEqual(out.first?.result, .failed)
        XCTAssertFalse(FS.exists(dd + "/Logs"))
        let items = await found(c)
        XCTAssertEqual(items.map(\.path), [dd])
    }

    private struct FailingAt: FileOperating {
        let name: String
        init(_ name: String) { self.name = name }
        func trash(_ path: String) throws -> String? { throw CocoaError(.fileWriteNoPermission) }
        func remove(_ path: String) throws {
            guard !path.hasSuffix("/" + name) else { throw CocoaError(.fileWriteNoPermission) }
            try SystemFileOps().remove(path)
        }
        func removeEmptyDirectory(_ path: String) throws { throw CocoaError(.fileWriteNoPermission) }
    }

    /// Agents' usual place, inside the main checkout: each counts for itself.
    func testWorktreeInsideTheMainCheckout() async throws {
        let inner = repo + "/.claude/worktrees/x"
        try GitFixture(env: env).git(repo, "worktree", "add", "-q", "-b", "x", inner)
        try env.write(inner + "/new.txt")
        try derived(inner, "build/dd", days: 40)
        try derived(repo, "build/dd", days: 40)
        try derived(repo, "build/from-x", days: 40, workspace: inner + "/App.xcodeproj")
        let pid = try env.sleeper(in: inner)
        defer { kill(pid, SIGKILL) }
        let items = await found(context(ProcessInUseChecker()))
        XCTAssertEqual(Set(items.map(\.title)), ["x/build/dd", "app/build/dd"], "a build of x is not one of the main checkout")
        XCTAssertEqual(try item(items, "x/build/dd").safety, .keep)
        XCTAssertEqual(try item(items, "app/build/dd").safety, .safe)
    }

    /// One read of the worktrees for both categories, with the same outcome.
    func testScanOfBothCategories() async throws {
        try derived(wt, "build/dd", days: 40)
        var c = context()
        c.idleDays = 0
        var items = await ScanEngine(categories: [.worktrees, .build]).scanAll(c)
        XCTAssertEqual(items.map(\.category), [.worktrees])
        try keepWorktree()
        items = await ScanEngine(categories: [.worktrees, .build]).scanAll(c)
        XCTAssertEqual(Set(items.map(\.category)), [.worktrees, .build])
    }

    func testCheckoutInUseIsKept() async throws {
        try keepWorktree()
        try derived(wt, "build/dd", days: 40)
        try derived(repo, "build/dd", days: 40)
        let using = FakeInUse([wt])
        let items = await found(context(using))
        XCTAssertEqual(try item(items, "feature/build/dd").reason, "In use by claude")
        XCTAssertNil(try item(items, "feature/build/dd").action)
        XCTAssertEqual(try item(items, "app/build/dd").safety, .safe)
        XCTAssertEqual(using.reads, 1, "processes are read once per scan")
    }

    func testLockedWorktreeIsKept() async throws {
        try derived(wt, "build/dd", days: 40)
        try GitFixture(env: env).git(repo, "worktree", "lock", wt)
        let items = await found(context())
        XCTAssertEqual(try item(items, "feature/build/dd").reason, "Locked")
    }

    /// Its build data goes with the worktree: not listed, and not counted, twice.
    func testRemovableWorktreeTakesItsBuildDataAlong() async throws {
        try derived(wt, "build/dd", days: 40)
        var c = context()
        c.idleDays = 0
        var items = await found(c)
        XCTAssertTrue(items.isEmpty)
        c.listsWorktrees = false
        items = await found(c)
        XCTAssertEqual(try item(items, "feature/build/dd").safety, .safe, "worktrees are not listed")
        c.listsWorktrees = true
        try keepWorktree()
        items = await found(c)
        XCTAssertEqual(try item(items, "feature/build/dd").safety, .safe, "the worktree stays")
    }

    /// `xcodebuild -derivedDataPath build/dd` names no full path: its working folder tells.
    func testBuildStartedAfterTheScanStopsTheDeletion() async throws {
        let dd = try derived(repo, "build/dd", days: 40)
        let c = context(ProcessInUseChecker())
        let one = try item(await found(c), "app/build/dd")
        XCTAssertEqual(one.safety, .safe, one.reason)
        let pid = try env.sleeper(in: repo)
        defer { kill(pid, SIGKILL) }
        for trigger in [Trigger.manual, .auto] {
            let out = run([one], c, trigger: trigger)
            XCTAssertEqual(out.first?.result, .skipped)
            XCTAssertTrue(out.first?.reason.contains("In use by sleep") == true, out.first?.reason ?? "")
        }
        XCTAssertTrue(FS.exists(dd + "/Build"))
    }

    func testCloneInsideStopsTheDeletion() async throws {
        let dd = try derived(repo, "build/dd", days: 40)
        let c = context()
        let one = try item(await found(c), "app/build/dd")
        try env.write(dd + "/SourcePackages/checkouts/kit/Sources/mine.swift")
        try GitFixture(env: env).git(dd + "/SourcePackages/checkouts/kit", "init", "-q")
        try age(dd, days: 40)
        let out = run([one], c)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(out.first?.reason.contains("contains git checkout SourcePackages/checkouts/kit") == true, out.first?.reason ?? "")
        XCTAssertTrue(FS.exists(dd + "/Build"))
    }

    func testBuiltAgainSinceTheScan() async throws {
        let dd = try derived(repo, "build/dd", days: 40)
        let c = context()
        let one = try item(await found(c), "app/build/dd")
        try env.write(dd + "/Build/new")
        XCTAssertEqual(run([one], c).first?.result, .skipped)
        XCTAssertTrue(FS.exists(dd + "/Build"))
    }

    func testProcessesInANestedCheckoutDoNotCount() {
        let main = "/w/app", inner = "/w/app/.claude/worktrees/x"
        func reason(args: String = "zsh", folder: String = "/") -> String? {
            ProcessInUseChecker.Snapshot(rows: [.init(pid: 9, args: args, folders: [folder])], table: ProcessTable([])).reason(for: [main], except: [inner])
        }
        XCTAssertNil(reason(folder: inner + "/src"))
        XCTAssertNil(reason(args: "claude --dir \(inner)"))
        XCTAssertNotNil(reason(folder: main + "/src"))
        XCTAssertNotNil(reason(folder: inner + "-2"))
        XCTAssertNotNil(reason(args: "claude \(inner) \(main)/a"))
        XCTAssertNotNil(reason(args: "claude \(inner)-2"))
        XCTAssertNotNil(ProcessInUseChecker.Snapshot(rows: nil, table: ProcessTable([])).reason(for: [main], except: [inner]))
    }

    private func run(_ items: [CleanItem], _ c: ScanContext, trigger: Trigger = .manual) -> [ExecutionOutcome] {
        let rechecker = DefaultRechecker(idleDays: c.idleDays)
        ScanEngine(categories: [.build]).installRechecks(on: rechecker) { c }
        return env.executor(rechecker: rechecker).execute(items, trigger: trigger)
    }
}
