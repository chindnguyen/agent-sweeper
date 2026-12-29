import XCTest

/// Scanner tests: every fixture lives in a TestEnv (fake HOME under the temp folder). `simctl` is
/// always faked, running apps are faked, and the Executor only ever gets `RecordingFileOps`.
class ScannerTestCase: XCTestCase {
    var env: TestEnv!

    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    func ctx(folders: [String] = [], idleDays: Int = 7, staleDays: Int = 30, running: Set<String> = [],
             runner: CommandRunning = ProcessRunner()) -> ScanContext {
        ScanContext(home: env.home, projectFolders: folders, idleDays: idleDays, staleDays: staleDays,
                    runner: runner, runningApps: FakeRunningApps(running: running))
    }

    /// Sets the mtime of `path` and everything below it to `days` ago.
    func age(_ path: String, days: Double) throws {
        let date = Date().addingTimeInterval(-days * 86400)
        let fm = FileManager.default
        var all = [path]
        if let e = fm.enumerator(atPath: path) { for case let p as String in e { all.append(path + "/" + p) } }
        for p in all.reversed() where !FS.isSymlink(p) { try fm.setAttributes([.modificationDate: date], ofItemAtPath: p) }
    }

    func scan(_ s: Scanner, _ c: ScanContext) async -> [CleanItem] { await s.scan(c) }

    func item(_ items: [CleanItem], _ suffix: String, file: StaticString = #file, line: UInt = #line) throws -> CleanItem {
        try XCTUnwrap(items.first { $0.path.hasSuffix(suffix) || $0.title == suffix }, "no item \(suffix)", file: file, line: line)
    }
}

// MARK: - Worktrees

final class WorktreeScannerTests: ScannerTestCase {
    func testWrapsTheOneZeroClassification() async throws {
        let git = GitFixture(env: env)
        let (repo, wt) = try git.repoWithWorktree()
        let dirty = env.home + "/worktrees/dirty"
        try git.git(repo, "worktree", "add", "-q", "-b", "dirty", dirty)
        try env.write(dirty + "/new.txt")
        let gone = env.home + "/worktrees/gone"
        try git.git(repo, "worktree", "add", "-q", "-b", "gone", gone)
        try FileManager.default.removeItem(atPath: gone)   // test-made folder in the temp sandbox

        // idle 7 days: everything was just touched → in use (kept, no action)
        var items = await scan(WorktreeScanner(), ctx(folders: [env.home + "/projects"]))
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(try item(items, "/feature").safety, .keep)
        XCTAssertEqual(try item(items, "/feature").reason, L("Used today; kept for 7 days after last use"))

        // idle 0 days: clean+merged → safe remove; untracked → keep; missing → safe prune
        items = await scan(WorktreeScanner(), ctx(folders: [env.home + "/projects"], idleDays: 0))
        let clean = try item(items, "/feature")
        XCTAssertEqual(clean.safety, .safe)
        XCTAssertEqual(clean.repoPath, repo)
        XCTAssertEqual(clean.action, .gitWorktreeRemove(repo: repo, path: FS.resolvedOrSelf(wt), branch: "feature"))
        let d = try item(items, "/dirty")
        XCTAssertEqual(d.safety, .keep)
        XCTAssertTrue(d.reason.contains("untracked"))
        XCTAssertNil(d.action)
        let g = try item(items, "/gone")
        XCTAssertEqual(g.safety, .safe)
        XCTAssertEqual(g.action?.kind, .gitWorktreePrune)
        XCTAssertEqual(g.bytes, 0)

        // re-check sees the new untracked file
        try env.write(wt + "/later.txt")
        guard case .current(let cur) = WorktreeScanner().recheck(clean, ctx(folders: [env.home + "/projects"], idleDays: 0)) else {
            return XCTFail("expected current")
        }
        XCTAssertEqual(cur.safety, .keep)
    }

    /// The Executor would refuse it for where it is, so it is not offered.
    func testWorktreeOutsideTheAllowedFoldersIsKept() async throws {
        let git = GitFixture(env: env)
        let (repo, _) = try git.repoWithWorktree()
        try git.git(repo, "worktree", "add", "-q", "-b", "far", env.outside + "/far")
        let items = await scan(WorktreeScanner(), ctx(folders: [env.home + "/projects"], idleDays: 0))
        let far = try item(items, "/far")
        XCTAssertEqual(far.safety, .keep)
        XCTAssertNil(far.action)
        XCTAssertEqual(far.reason, L("Not in your home or project folders, so it is never cleaned"))
        XCTAssertEqual(try item(items, "/feature").safety, .safe)
    }

    func testWorktreeInUseIsKept() async throws {
        L10n.override = .en
        defer { L10n.override = nil }
        let git = GitFixture(env: env)
        let (repo, wt) = try git.repoWithWorktree()
        let path = FS.resolvedOrSelf(wt)
        try git.git(repo, "worktree", "add", "-q", "-b", "free", env.home + "/worktrees/free")
        var c = ctx(folders: [env.home + "/projects"], idleDays: 0)
        let using = FakeInUse([path])
        c.inUse = using
        var items = await scan(WorktreeScanner(), c)
        let busy = try item(items, "/feature")
        XCTAssertEqual(busy.safety, .keep)
        XCTAssertNil(busy.action)
        XCTAssertEqual(busy.reason, "In use by claude")
        XCTAssertEqual(try item(items, "/free").safety, .safe)
        XCTAssertEqual(using.reads, 1, "processes are read once per scan")

        c.inUse = FakeInUse(why: "Could not check what is running")
        items = await scan(WorktreeScanner(), c)
        XCTAssertTrue(items.allSatisfy { $0.safety == .keep && $0.action == nil }, "not knowing counts as in use")

        // `clean` from the command line checks by itself, to name what it leaves out.
        c.keepsItemsInUse = false
        items = await scan(WorktreeScanner(), c)
        XCTAssertTrue(items.allSatisfy { $0.safety == .safe })
    }

    /// The real check, with a real process: at the scan and, for one that starts after it, at the removal.
    func testProcessStartedInAWorktreeStopsItsRemoval() async throws {
        L10n.override = .en
        defer { L10n.override = nil }
        let (_, wt) = try GitFixture(env: env).repoWithWorktree()
        let c = ctx(folders: [env.home + "/projects"], idleDays: 0)
        let scanned = try item(await scan(WorktreeScanner(), c), "/feature")
        XCTAssertEqual(scanned.safety, .safe, scanned.reason)

        let pid = try env.sleeper(in: wt)
        defer { kill(pid, SIGKILL) }
        let now = try item(await scan(WorktreeScanner(), c), "/feature")
        XCTAssertEqual(now.safety, .keep)
        XCTAssertEqual(now.reason, "In use by sleep")
        for trigger in [Trigger.manual, .auto] {
            let out = env.executor(autoCleanCategories: [.worktrees]).execute([scanned], trigger: trigger)
            XCTAssertEqual(out.first?.result, .skipped, "\(trigger)")
            XCTAssertEqual(out.first?.reason, "In use by sleep", "\(trigger)")
        }
        XCTAssertTrue(FS.exists(wt))
    }

    func testRemovalNeedsTheProcessCheck() async throws {
        L10n.override = .en
        defer { L10n.override = nil }
        let (_, wt) = try GitFixture(env: env).repoWithWorktree()
        let scanned = try item(await scan(WorktreeScanner(), ctx(folders: [env.home + "/projects"], idleDays: 0)), "/feature")
        let runner = RecordingRunner()
        XCTAssertEqual(env.executor(runner: runner, inUse: nil).execute([scanned], trigger: .manual).first?.reason,
                       "Could not check what is running")
        XCTAssertFalse(runner.gitArgs.contains { $0.starts(with: ["worktree", "remove"]) })
        XCTAssertTrue(FS.exists(wt))
        XCTAssertEqual(env.executor(inUse: FakeInUse()).execute([scanned], trigger: .manual).first?.result, .done)
        XCTAssertFalse(FS.exists(wt))
    }
}

// MARK: - Simulators

final class SimulatorScannerTests: ScannerTestCase {
    let booted = "11111111-1111-1111-1111-111111111111"
    let gone = "22222222-2222-2222-2222-222222222222"
    let plain = "33333333-3333-3333-3333-333333333333"
    let task = "44444444-4444-4444-4444-444444444444"

    func devicesJSON(_ udids: [String]) -> String {
        let all: [String: [String: Any]] = [
            booted: ["udid": booted, "name": "iPhone 17", "state": "Booted", "isAvailable": true,
                     "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"],
            gone: ["udid": gone, "name": "iPhone 15", "state": "Shutdown", "isAvailable": false,
                   "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-15"],
            plain: ["udid": plain, "name": "iPad Pro 13-inch (M5)", "state": "Shutdown", "isAvailable": true,
                    "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5"],
            task: ["udid": task, "name": "iPhone 17 DemoStore", "state": "Shutdown", "isAvailable": true,
                   "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"],
        ]
        let list = udids.compactMap { all[$0] }
        let obj: [String: Any] = ["devices": ["com.apple.CoreSimulator.SimRuntime.iOS-27-0": list]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    /// Runtimes simctl still knows. The devices' iOS 27 runtime was removed.
    var runtimesJSON = #"{"runtimes":[{"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-28-0","isAvailable":true}]}"#

    let typesJSON = #"{"devicetypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","name":"iPhone 17"},{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5","name":"iPad Pro 13-inch (M5)"}]}"#

    /// Answers every simctl call; nothing real ever runs.
    func fakeSimctl(devices: @escaping () -> [String]) -> RecordingRunner {
        let r = RecordingRunner()
        r.fake = { [unowned self] args in
            guard args.first == "simctl" else { return nil }
            if args == ["simctl", "list", "devices", "-j"] { return ShellResult(out: self.devicesJSON(devices()), err: "", code: 0) }
            if args == ["simctl", "list", "devicetypes", "-j"] { return ShellResult(out: self.typesJSON, err: "", code: 0) }
            if args == ["simctl", "list", "runtimes", "-j"] { return ShellResult(out: self.runtimesJSON, err: "", code: 0) }
            return ShellResult(out: "", err: "", code: 0)
        }
        return r
    }

    func installApp(_ udid: String, id: String, name: String) throws {
        let app = env.home + "/Library/Developer/CoreSimulator/Devices/\(udid)/data/Containers/Bundle/Application/C1/\(name).app"
        try env.mkdir(app)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleDisplayName": name]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: app + "/Info.plist"))
    }

    func testClassifiesAndTiesToRepo() async throws {
        let repo = try env.mkdir(env.home + "/projects/demo-app")
        try env.mkdir(repo + "/.git")
        try env.write(repo + "/Config/Base.xcconfig", "DEMO_BUNDLE_ID = com.example.demo\nAPP_BUNDLE_ID = $(DEMO_BUNDLE_ID)\n")
        try installApp(task, id: "com.example.demo.uitests.xctrunner", name: "DemoUITests-Runner")
        try installApp(task, id: "com.example.demo", name: "Demo")
        try installApp(plain, id: "com.apple.Preferences", name: "Settings")
        for u in [booted, gone] { try env.mkdir(env.home + "/Library/Developer/CoreSimulator/Devices/\(u)/data") }

        let all = [booted, gone, plain, task]
        let runner = fakeSimctl { all }
        let c = ctx(folders: [env.home + "/projects"], runner: runner)
        let items = await scan(SimulatorScanner(), c)
        XCTAssertEqual(items.count, 4)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        XCTAssertEqual(byID[booted]?.safety, .keep)
        XCTAssertNil(byID[booted]?.action)
        XCTAssertEqual(byID[gone]?.safety, .safe)
        XCTAssertEqual(byID[plain]?.safety, .keep, "Xcode default name")
        XCTAssertNil(byID[plain]?.repoPath, "com.apple.* apps are ignored")
        let t = try XCTUnwrap(byID[task])
        XCTAssertEqual(t.safety, .review)
        XCTAssertEqual(t.repoPath, FS.resolvedOrSelf(repo))
        XCTAssertTrue(t.reason.contains("Demo"))
        XCTAssertEqual(t.action, .simctlDelete(udid: task))
        XCTAssertEqual(t.path, env.home + "/Library/Developer/CoreSimulator/Devices/" + task)
        XCTAssertFalse(runner.calls.contains { $0.args.contains("delete") }, "scanning never deletes")
    }

    /// An Xcode default device unused past "Treat as old when unused for" (staleDays) can be chosen by
    /// hand (review), never automatically; within the threshold it stays kept.
    func testStaleDefaultDeviceFollowsTheOldSetting() async throws {
        try env.mkdir(env.home + "/Library/Developer/CoreSimulator/Devices/\(plain)/data")
        let runner = fakeSimctl { [self.plain] }
        let fresh = await scan(SimulatorScanner(), ctx(staleDays: 15, runner: runner))
        XCTAssertEqual(fresh.first?.safety, .keep)

        try age(env.home + "/Library/Developer/CoreSimulator/Devices/\(plain)", days: 20)
        let oldScan = await scan(SimulatorScanner(), ctx(staleDays: 15, runner: runner))
        let old = try XCTUnwrap(oldScan.first)
        XCTAssertEqual(old.safety, .review)
        XCTAssertEqual(old.action, .simctlDelete(udid: plain))
        XCTAssertTrue(old.reason.hasPrefix(L("Xcode default device, not used for \(15)+ days")))
        let longer = await scan(SimulatorScanner(), ctx(staleDays: 30, runner: runner))
        XCTAssertEqual(longer.first?.safety, .keep, "the threshold is the setting's")
        XCTAssertTrue(AutoCleanSelector.select([old], categories: [.simulators]).isEmpty, "never cleaned automatically")
    }

    /// Apps of two repos on one device: it belongs to the repo whose app was installed last.
    func testDeviceGoesToTheRepoOfItsLatestApp() throws {
        let old = SimulatorScanner.InstalledApp(bundleID: "com.example.fitness", name: "Fitness",
                                                installedAt: Date(timeIntervalSince1970: 1_000))
        let recent = SimulatorScanner.InstalledApp(bundleID: "com.example.demo", name: "Demo",
                                                   installedAt: Date(timeIntervalSince1970: 2_000))
        let a = RepoInfo(path: "/p/fitness-app", remote: nil, branch: nil, bundleIDs: ["com.example.fitness"])
        let b = RepoInfo(path: "/p/demo", remote: nil, branch: nil, bundleIDs: ["com.example.demo"])
        let index = RepoIndex(repos: [a, b])
        XCTAssertEqual(SimulatorScanner.repo(for: [old, recent], index: index)?.path, "/p/demo")
        XCTAssertEqual(SimulatorScanner.repo(for: [old], index: index)?.path, "/p/fitness-app")
    }

    /// A runtime that is still installed but unavailable right now (disk image not mounted) must not
    /// make its simulators safe to delete; unknown (simctl failed) neither.
    func testUnavailableButInstalledRuntimeIsReview() async throws {
        runtimesJSON = #"{"runtimes":[{"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-0","isAvailable":false}]}"#
        let c = ctx(runner: fakeSimctl { [self.gone] })
        let items = await scan(SimulatorScanner(), c)
        XCTAssertEqual(items.first?.safety, .review)
        // CoreSimulator answers with an empty list now and then: that is not "every runtime was removed".
        runtimesJSON = #"{"runtimes":[]}"#
        let empty = await scan(SimulatorScanner(), c)
        XCTAssertEqual(empty.first?.safety, .review)
        let d = SimulatorScanner.Device(udid: gone, name: "iPhone 15", deviceType: "", runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-0",
                                        state: "Shutdown", isAvailable: false, dataPath: nil)
        XCTAssertEqual(SimulatorScanner.item(d, typeNames: [:], c, runtimes: nil).safety, .review, "unknown runtimes → review")
        XCTAssertEqual(SimulatorScanner.item(d, typeNames: [:], c, runtimes: []).safety, .safe, "runtime removed → safe")
    }

    func testPresence() throws {
        XCTAssertEqual(FS.presence(env.home), .present)
        XCTAssertEqual(FS.presence(env.home + "/nope"), .gone)
        XCTAssertEqual(FS.presence("/Volumes/AgentSweeperNoSuchDrive-\(UUID().uuidString)/wt"), .unknown,
                       "a drive that is not mounted is not proof the folder is gone")
    }

    func testDefaultNameFallback() {
        XCTAssertEqual(SimulatorScanner.defaultName(for: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro", typeNames: [:]), "iPhone 17 Pro")
    }

    /// Without a re-check every simctlDelete is refused. With the scanner's re-check installed it goes through.
    func testExecutorUsesSimulatorRecheck() async throws {
        var present = [gone, task]
        let runner = fakeSimctl { present }
        let c = ctx(runner: runner)
        let items = await scan(SimulatorScanner(), c)
        let target = try XCTUnwrap(items.first { $0.id == gone })

        let rechecker = DefaultRechecker(idleDays: 7, runner: runner)
        XCTAssertEqual(env.executor(rechecker: rechecker, runner: runner).execute([target], trigger: .manual).first?.result, .skipped,
                       "without the scanner's re-check, simulators stay unverifiable")
        ScanEngine(categories: [.simulators]).installRechecks(on: rechecker) { c }
        let out = env.executor(rechecker: rechecker, runner: runner, fileOps: RecordingFileOps()).execute([target], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertTrue(runner.calls.contains { $0.args == ["simctl", "delete", gone] })

        // Gone from simctl → skipped, no delete issued.
        present = [task]
        let before = runner.calls.filter { $0.args.contains("delete") }.count
        let out2 = env.executor(rechecker: rechecker, runner: runner).execute([target], trigger: .manual)
        XCTAssertEqual(out2.first?.result, .skipped)
        XCTAssertEqual(runner.calls.filter { $0.args.contains("delete") }.count, before)

        // Became booted → kept → skipped.
        XCTAssertEqual(SimulatorScanner.item(.init(udid: task, name: "x", deviceType: "", runtime: "", state: "Booted",
                                                   isAvailable: true, dataPath: nil), typeNames: [:], c).safety, .keep)
    }
}

// MARK: - Caches

final class CacheScannerTests: ScannerTestCase {
    func testRulesAndOwners() async throws {
        let h = env.home
        try env.write(h + "/.npm/_cacache/index-v5/a")
        try env.write(h + "/.npm/_npx/abc123/package.json", #"{"dependencies":{"@playwright/mcp":"1.0.0","zod":"3"}}"#)
        try env.mkdir(h + "/.npm/_npx/def456")
        for n in ["chromium-1208", "chromium-1248", "ffmpeg-1011", "ffmpeg-1013", "webkit-2336", ".links", "mystery-1"] {
            try env.write(h + "/Library/Caches/ms-playwright/\(n)/x")
        }
        try env.write(h + "/.cache/uv/x")
        try env.write(h + "/Library/Application Support/Claude/Cache/x")
        try env.write(h + "/Library/Application Support/Claude/simulator-builds/x")
        try env.write(h + "/Library/Application Support/Claude/Local Storage/x")   // not a cache: never listed
        try env.write(h + "/Library/Application Support/Cursor/CachedData/x")
        try env.write(h + "/Library/Application Support/Code/logs/x")

        let items = await scan(CacheScanner(), ctx(running: [KnownApp.cursor.bundleID]))
        XCTAssertEqual(try item(items, "/.npm/_cacache").safety, .safe)
        XCTAssertNil(items.first { $0.path == h + "/.npm" }, "never ~/.npm itself (protected by the allowlist)")
        XCTAssertEqual(try item(items, "/_npx/abc123").title, "npx @playwright/mcp, zod")
        XCTAssertEqual(try item(items, "/_npx/def456").title, "npx def456")
        XCTAssertEqual(try item(items, "/chromium-1208").safety, .safe)
        XCTAssertEqual(try item(items, "/chromium-1248").safety, .keep)
        XCTAssertEqual(try item(items, "/ffmpeg-1011").safety, .safe)
        XCTAssertEqual(try item(items, "/webkit-2336").safety, .keep)
        XCTAssertNil(items.first { $0.path.hasSuffix("mystery-1") || $0.path.hasSuffix(".links") })
        XCTAssertEqual(try item(items, "/.cache/uv").safety, .safe)
        let claude = try item(items, "/Claude/Cache")
        XCTAssertEqual(claude.safety, .safe)
        XCTAssertEqual(claude.ownerBundleIDs, [KnownApp.claude.bundleID])
        XCTAssertEqual(try item(items, "/simulator-builds").safety, .review)
        XCTAssertNil(items.first { $0.path.contains("Local Storage") })
        let cursor = try item(items, "/Cursor/CachedData")
        XCTAssertEqual(cursor.safety, .keep, "Cursor is running")
        XCTAssertNil(cursor.action)
        XCTAssertEqual(try item(items, "/Code/logs").safety, .safe)
        XCTAssertTrue(items.allSatisfy { $0.action == nil || $0.action?.kind == .delete })

        // Every listed path passes the Executor's allowlist.
        let allow = PathAllowlist(home: env.home)
        for i in items where i.action != nil { XCTAssertTrue(allow.check(i.path).isAllowed, i.path) }

        // Re-check: Claude opened since the scan → kept.
        guard case .current(let cur) = CacheScanner().recheck(claude, ctx(running: [KnownApp.claude.bundleID])) else { return XCTFail() }
        XCTAssertEqual(cur.safety, .keep)
        // Re-check: a newer chromium appeared → the newest is no longer the newest, the old one stays safe.
        try env.write(h + "/Library/Caches/ms-playwright/chromium-1300/x")
        guard case .current(let pw) = CacheScanner().recheck(try item(items, "/chromium-1248"), ctx()) else { return XCTFail() }
        XCTAssertEqual(pw.safety, .safe)
    }

    func testPlaywrightBrowserAProjectNeedsIsReviewed() async throws {
        let cache = env.home + "/Library/Caches/ms-playwright"
        for n in ["chromium-1100", "chromium-1155", "chromium-1208", "chromium_headless_shell-1155", "chromium_headless_shell-1208",
                  "firefox-1400", "firefox-1471"] { try env.write(cache + "/\(n)/x") }
        let core = env.home + "/projects/shop/node_modules/playwright-core"
        try env.write(core + "/browsers.json", #"{"browsers":[{"name":"chromium","revision":"1155"},{"name":"firefox","revision":"1471"}]}"#)
        try env.write(cache + "/.links/aaa", core)
        try env.write(cache + "/.links/bbb", env.home + "/projects/gone/node_modules/playwright-core")

        var items = await scan(CacheScanner(), ctx())
        let needed = try item(items, "/chromium-1155")
        XCTAssertEqual(needed.safety, .review)
        XCTAssertTrue(needed.reason.contains("shop"), needed.reason)
        XCTAssertEqual(try item(items, "/chromium_headless_shell-1155").safety, .review)
        XCTAssertEqual(try item(items, "/chromium-1100").safety, .safe)
        XCTAssertEqual(try item(items, "/firefox-1400").safety, .safe)
        XCTAssertEqual(try item(items, "/chromium-1208").safety, .keep)

        // A project on a drive that is not mounted may need any of them.
        try env.write(cache + "/.links/ccc", "/Volumes/no-such-drive-\(UUID().uuidString)/app/node_modules/playwright-core")
        items = await scan(CacheScanner(), ctx())
        XCTAssertEqual(try item(items, "/chromium-1100").safety, .review)
    }

    func testPlaywrightOwnerName() throws {
        XCTAssertEqual(PlaywrightLinks.ownerName("/a/shop/node_modules/.pnpm/playwright-core@1/node_modules/playwright-core"), "shop")
        let npx = env.home + "/.npm/_npx/abc"
        try env.write(npx + "/package.json", #"{"dependencies":{"@playwright/mcp":"1"}}"#)
        XCTAssertEqual(PlaywrightLinks.ownerName(npx + "/node_modules/playwright-core"), "npx @playwright/mcp")
        XCTAssertEqual(PlaywrightLinks.ownerName("/a/crawler/.venv/lib/python3.12/site-packages/playwright/driver/package"), "crawler")
        XCTAssertFalse(PlaywrightLinks.isPython(npx + "/node_modules/playwright-core"))
    }

    func testPuppeteerBrowsersAreReviewed() async throws {
        try env.write(env.home + "/.cache/puppeteer/chrome/mac_arm-1/x")
        let one = try item(await scan(CacheScanner(), ctx()), "/.cache/puppeteer")
        XCTAssertEqual(one.safety, .review, "nothing downloads them again until it is asked to")
        XCTAssertEqual(one.action?.kind, .delete)
    }
}

// MARK: - Package-manager caches

final class PackageCacheTests: ScannerTestCase {
    /// A runner that answers `ps` with `table` and refuses anything else (no real command runs).
    func psRunner(_ lines: [String]) -> RecordingRunner {
        let r = RecordingRunner()
        let out = lines.enumerated().map { "\(100 + $0.offset) 1 \($0.element)" }.joined(separator: "\n")
        r.fake = { args in args.first == "-axww" ? ShellResult(out: out, err: "", code: 0) : ShellResult(out: "", err: "no", code: 1) }
        return r
    }

    func makeCaches() throws {
        let h = env.home
        try env.write(h + "/Library/Caches/Yarn/v6/pkg/x")
        try env.write(h + "/.yarn/berry/cache/lodash.zip")
        try env.write(h + "/.yarn/berry/index/x")            // not the cache: never listed
        try env.write(h + "/Library/pnpm/store/v3/files/x")
        try env.write(h + "/Library/pnpm/pnpm", "#!binary")   // the pnpm binary: never listed
        try env.write(h + "/Library/Caches/pnpm/metadata/x")
        try env.write(h + "/Library/Caches/org.swift.swiftpm/repositories/x")
        try env.write(h + "/Library/org.swift.swiftpm/configuration/x")   // config: never listed
        try env.write(h + "/.cargo/registry/cache/index/a.crate")
        try env.write(h + "/.cargo/registry/src/index/a/lib.rs")
        try env.write(h + "/.cargo/git/db/repo/x")
        try env.write(h + "/.cargo/bin/cargo", "#!binary")
        try env.write(h + "/.cargo/config.toml")
        try env.write(h + "/Library/Caches/Homebrew/downloads/x")
    }

    func testTiersTitlesAndPaths() async throws {
        try makeCaches()
        let h = env.home
        let items = await scan(CacheScanner(), ctx(runner: psRunner(["/bin/zsh -l", "/usr/bin/git status"])))

        let yarn = try item(items, "Yarn cache")
        XCTAssertEqual(yarn.path, h + "/Library/Caches/Yarn")
        XCTAssertEqual(yarn.safety, .safe)
        XCTAssertEqual(yarn.reason, L("Downloaded again on next install"))
        XCTAssertEqual(yarn.action, .delete([yarn.path]))
        XCTAssertNotNil(yarn.lastUsed)

        let berry = try item(items, "Yarn Berry cache")
        XCTAssertEqual(berry.path, h + "/.yarn/berry/cache")
        XCTAssertEqual(berry.safety, .review)
        XCTAssertEqual(berry.reason, L("Yarn PnP projects read from this cache and break until yarn install"))

        let store = try item(items, "pnpm store")
        XCTAssertEqual(store.path, h + "/Library/pnpm/store")
        XCTAssertEqual(store.safety, .review)
        XCTAssertEqual(try item(items, "pnpm cache").safety, .safe)
        XCTAssertEqual(try item(items, "SwiftPM cache").path, h + "/Library/Caches/org.swift.swiftpm")
        XCTAssertEqual(try item(items, "Homebrew cache").safety, .safe)

        let cargo = try item(items, "Cargo registry")
        XCTAssertEqual(cargo.safety, .safe)
        XCTAssertEqual(cargo.action, .delete([h + "/.cargo/registry/cache", h + "/.cargo/registry/src", h + "/.cargo/git/db"]))
        XCTAssertEqual(items.filter { $0.title == "Cargo registry" }.count, 1, "one item per package manager")

        // Never binaries, config or the tool's home folders.
        for i in items {
            for p in i.action?.paths ?? [i.path] {
                XCTAssertFalse(p.contains("/.cargo/bin") || p.hasSuffix("config.toml") || p.hasSuffix("/Library/pnpm")
                               || p.contains("/Library/org.swift.swiftpm") || p.contains("/berry/index"), p)
            }
        }
        // Every listed path passes the Executor's allowlist; the tools' home folders do not.
        let allow = PathAllowlist(home: env.home)
        for i in items { for p in i.action?.paths ?? [] { XCTAssertTrue(allow.check(p).isAllowed, p) } }
        for rel in [".cargo", ".cargo/registry", ".cargo/git", ".cargo/bin", ".cargo/bin/cargo", ".yarn", ".yarn/berry",
                    "Library/Caches", "Library/pnpm"] {
            XCTAssertFalse(allow.check(h + "/" + rel).isAllowed, rel)
        }
    }

    /// An MCP server runs from its `npx` folder, a `uvx` one from uv's cache.
    func testCacheInUseIsKept() async throws {
        let npx = env.home + "/.npm/_npx/abc", uv = env.home + "/.cache/uv"
        try env.write(npx + "/package.json")
        try env.write(uv + "/x")
        var c = ctx()
        let using = FakeInUse([npx])
        c.inUse = using
        var items = await scan(CacheScanner(), c)
        XCTAssertEqual(items.first { $0.path == npx }?.safety, .keep)
        XCTAssertNil(items.first { $0.path == npx }?.action)
        XCTAssertEqual(items.first { $0.path == npx }?.reason, "In use by claude")
        XCTAssertEqual(items.first { $0.path == uv }?.safety, .safe)
        XCTAssertEqual(using.reads, 1, "processes are read once per scan")
        c.inUse = FakeInUse(why: "Could not check what is running")
        items = await scan(CacheScanner(), c)
        XCTAssertTrue(items.allSatisfy { $0.safety == .keep }, "not knowing counts as in use")
        c.keepsItemsInUse = false
        items = await scan(CacheScanner(), c)
        XCTAssertTrue(items.allSatisfy { $0.safety == .safe }, "`clean` names what it leaves out itself")
    }

    func testKeptWhileTheToolRuns() async throws {
        try makeCaches()
        let ps = psRunner([
            "/opt/homebrew/bin/node /opt/homebrew/lib/node_modules/corepack/dist/yarn.js install",
            "/Users/x/Library/pnpm/pnpm install",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -resolvePackageDependencies",
            "/Users/x/.cargo/bin/cargo build",
            "/bin/bash -p /opt/homebrew/Library/Homebrew/brew.sh upgrade",
        ])
        let items = await scan(CacheScanner(), ctx(runner: ps))
        for (title, tool) in [("Yarn cache", "Yarn"), ("Yarn Berry cache", "Yarn"), ("pnpm store", "pnpm"),
                              ("pnpm cache", "pnpm"), ("SwiftPM cache", "SwiftPM"), ("Cargo registry", "Cargo"),
                              ("Homebrew cache", "Homebrew")] {
            let i = try item(items, title)
            XCTAssertEqual(i.safety, .keep, title)
            XCTAssertNil(i.action, title)
            XCTAssertEqual(i.reason, L("\(tool) is running"), title)
        }
        // Re-check reads the process table again: the tool stopped since the scan → selectable again.
        guard case .current(let cur) = CacheScanner().recheck(try item(items, "Yarn cache"), ctx(runner: psRunner([]))) else { return XCTFail() }
        XCTAssertEqual(cur.safety, .safe)
        guard case .current(let back) = CacheScanner().recheck(cur, ctx(runner: ps)) else { return XCTFail() }
        XCTAssertEqual(back.safety, .keep)
    }

    func testProcessMatching() {
        let yes: [(PackageTool, String)] = [
            (.yarn, "/usr/local/bin/yarn add x"), (.yarn, "node /p/.yarn/releases/yarn-4.5.0.cjs install"),
            (.pnpm, "node /p/pnpm/bin/pnpm.cjs i"), (.pnpm, "/opt/homebrew/bin/pnpx create"),
            (.swiftpm, "/usr/bin/swift-build -c release"), (.swiftpm, "/usr/bin/swift package resolve"),
            (.swiftpm, "/usr/bin/xcodebuild test -scheme X"),
            (.cargo, "/Users/x/.rustup/toolchains/stable/bin/cargo fetch"),
            (.homebrew, "/opt/homebrew/bin/brew install x"),
            (.homebrew, "/opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby -W1 -- /opt/homebrew/Library/Homebrew/brew.rb cleanup"),
        ]
        for (t, a) in yes { XCTAssertTrue(t.matches(a), "\(t) \(a)") }
        let no: [(PackageTool, String)] = [
            (.yarn, "node /p/server.js"), (.yarn, "/usr/bin/vim yarn.lock"),
            (.pnpm, "/usr/bin/less pnpm-lock.yaml"), (.swiftpm, "/usr/bin/swift-frontend -frontend"),
            (.swiftpm, "/usr/bin/swift repl"), (.cargo, "/usr/bin/rust-analyzer"), (.homebrew, "/bin/zsh -c ls"),
        ]
        for (t, a) in no { XCTAssertFalse(t.matches(a), "\(t) \(a)") }
    }

    func testEnvironmentPathsStayInsideHome() throws {
        let h = env.home
        try env.write(h + "/tools/pnpm/store/v3/x")
        try env.write(h + "/rust/registry/cache/x")
        try env.write(h + "/brew-cache/downloads/x")
        let c = ctx(runner: psRunner([]))
        var cands = CacheScanner.candidates(c, environment: [
            "PNPM_HOME": h + "/tools/pnpm/", "CARGO_HOME": h + "/rust", "HOMEBREW_CACHE": h + "/brew-cache"])
        XCTAssertNotNil(cands.first { $0.path == h + "/tools/pnpm/store" && $0.title == "pnpm store" })
        XCTAssertEqual(cands.first { $0.title == "Cargo registry" }?.paths, [h + "/rust/registry/cache"])
        XCTAssertNotNil(cands.first { $0.path == h + "/brew-cache" && $0.title == "Homebrew cache" })

        // Outside the scanned home (or relative / not normalized) → ignored.
        cands = CacheScanner.candidates(c, environment: [
            "PNPM_HOME": "/private/tmp", "CARGO_HOME": "rust", "HOMEBREW_CACHE": h + "/../x"])
        XCTAssertTrue(cands.allSatisfy { !$0.isTool }, cands.map(\.path).description)
    }

    func testSymlinkedCacheIsNotListed() throws {
        let h = env.home
        try env.write(h + "/elsewhere/x")
        try env.mkdir(h + "/Library/Caches")
        try FileManager.default.createSymbolicLink(atPath: h + "/Library/Caches/Yarn", withDestinationPath: h + "/elsewhere")
        XCTAssertNil(CacheScanner.candidates(ctx(runner: psRunner([]))).first { $0.title == "Yarn cache" })
    }

    func testCargoSizeIsTheSumOfItsFolders() async throws {
        try makeCaches()
        let items = await scan(CacheScanner(), ctx(runner: psRunner([])))
        let cargo = try item(items, "Cargo registry")
        let sizes = await ScanEngine(scanners: []).measure([cargo])
        let expected = (cargo.action?.paths ?? []).reduce(Int64(0)) { $0 + FS.allocatedSize($1) }
        XCTAssertEqual(sizes[cargo.id], expected)
        XCTAssertGreaterThan(expected, FS.allocatedSize(cargo.path))
    }

    func testAutoCleanTakesSafeButNeverReview() async throws {
        try makeCaches()
        let items = await scan(CacheScanner(), ctx(runner: psRunner([])))
        let auto = AutoCleanSelector.select(items, categories: [.caches])
        XCTAssertTrue(auto.contains { $0.title == "Yarn cache" })
        XCTAssertTrue(auto.contains { $0.title == "Cargo registry" })
        XCTAssertFalse(auto.contains { $0.title == "pnpm store" || $0.title == "Yarn Berry cache" })
        XCTAssertTrue(AutoCleanSelector.select(items, categories: []).isEmpty, "caches not enabled → nothing")
    }
}

// MARK: - DerivedData

final class DerivedDataScannerTests: ScannerTestCase {
    func dd(_ name: String, workspace: String?) throws -> String {
        let p = env.home + "/Library/Developer/Xcode/DerivedData/" + name
        try env.write(p + "/Build/x")
        if let workspace {
            let plist: [String: Any] = ["WorkspacePath": workspace]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: p + "/info.plist"))
        }
        return p
    }

    func testRules() async throws {
        let repo = try env.mkdir(env.home + "/projects/app")
        try env.mkdir(repo + "/.git")
        try env.mkdir(repo + "/App.xcodeproj")
        try env.mkdir(repo + "/.claude/worktrees/w1/App.xcodeproj")
        try dd("Gone-aaa", workspace: env.home + "/projects/old/Old.xcodeproj")
        try dd("App-bbb", workspace: repo + "/App.xcodeproj")
        let stale = try dd("App-ccc", workspace: repo + "/.claude/worktrees/w1/App.xcodeproj")
        try age(stale, days: 40)
        try dd("Mystery-ddd", workspace: nil)
        try env.write(env.home + "/Library/Developer/Xcode/DerivedData/ModuleCache.noindex/x")

        var items = await scan(DerivedDataScanner(), ctx())
        XCTAssertEqual(try item(items, "Gone-aaa").safety, .safe)
        let inUse = try item(items, "App-bbb")
        XCTAssertEqual(inUse.safety, .keep)
        XCTAssertEqual(inUse.repoPath, FS.resolvedOrSelf(repo))
        XCTAssertEqual(inUse.title, "App")
        let old = try item(items, "App-ccc")
        XCTAssertEqual(old.safety, .safe)
        XCTAssertEqual(old.repoPath, FS.resolvedOrSelf(repo), "worktree path → main repo")
        XCTAssertEqual(try item(items, "Mystery-ddd").safety, .keep)
        XCTAssertEqual(try item(items, "ModuleCache.noindex").safety, .safe)

        items = await scan(DerivedDataScanner(), ctx(running: [KnownApp.xcode.bundleID]))
        let shared = try item(items, "ModuleCache.noindex")
        XCTAssertEqual(shared.safety, .keep)
        XCTAssertNil(shared.action)

        // Re-check: built again since the scan → in use.
        try env.write(stale + "/Build/new")
        guard case .current(let cur) = DerivedDataScanner().recheck(old, ctx()) else { return XCTFail() }
        XCTAssertEqual(cur.safety, .keep)
    }

    func testProjectOnAnUnmountedDriveIsNotGone() async throws {
        let ws = "/Volumes/no-such-drive-\(UUID().uuidString)/App/App.xcodeproj"
        try dd("App-new", workspace: ws)
        try age(try dd("App-old", workspace: ws), days: 40)
        let items = await scan(DerivedDataScanner(), ctx())
        XCTAssertEqual(try item(items, "App-new").safety, .keep)
        let old = try item(items, "App-old")
        XCTAssertEqual(old.safety, .safe)
        XCTAssertNotEqual(old.reason, L("Project no longer exists"))
    }

    func testProjectsAreKeptWhileXcodeIsOpen() async throws {
        let gone = try dd("Gone-aaa", workspace: env.home + "/projects/old/Old.xcodeproj")
        let open: Set<String> = [KnownApp.xcode.bundleID]
        let kept = try item(await scan(DerivedDataScanner(), ctx(running: open)), "Gone-aaa")
        XCTAssertEqual(kept.safety, .keep)
        XCTAssertEqual(kept.reason, L("Xcode is open"))
        XCTAssertNil(kept.action)
        let one = try item(await scan(DerivedDataScanner(), ctx()), "Gone-aaa")
        XCTAssertEqual(one.action, .delete([gone]))
        guard case .current(let cur) = DerivedDataScanner().recheck(one, ctx(running: open)) else { return XCTFail() }
        XCTAssertNil(cur.action)
    }

    func testDSYMsOfProjectsStay() async throws {
        let gone = try dd("Gone-aaa", workspace: env.home + "/projects/old/Old.xcodeproj")
        for f in ["Build/Products/Release/Old.app/x", "Build/Products/Release/Old.app.dSYM/x", "Logs/Test/Run.xcresult/x", "scm.plist"] {
            try env.write(gone + "/" + f)
        }
        let one = try item(await scan(DerivedDataScanner(), ctx()), "Gone-aaa")
        XCTAssertEqual(one.action, .delete(["Logs", "scm.plist", "Build/Products/Release/Old.app", "Build/x", "info.plist"].map { gone + "/" + $0 }))

        let c = ctx()
        let rechecker = DefaultRechecker(idleDays: c.idleDays)
        ScanEngine(categories: [.build]).installRechecks(on: rechecker) { c }
        try age(gone, days: 40)
        let old = try item(await scan(DerivedDataScanner(), c), "Gone-aaa")
        // Xcode opened after the re-check: the Executor asks once more.
        let open = FakeRunningApps(running: [KnownApp.xcode.bundleID])
        XCTAssertEqual(env.executor(rechecker: rechecker, runningApps: open).execute([old], trigger: .manual).first?.result, .skipped)
        // A build that names the folder, not the parts that are deleted.
        let cli = Executor(policy: ExecutorPolicy(home: env.home, cliCategories: [.build]), rechecker: rechecker,
                           runningApps: FakeRunningApps(), history: env.history, isRoot: { false }, inUse: FakeInUse([gone]))
        XCTAssertEqual(cli.execute([old], trigger: .cli).first?.reason, "In use by claude")
        let out = env.executor(rechecker: rechecker).execute([old], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertTrue(FS.exists(gone + "/Build/Products/Release/Old.app.dSYM/x"))
        XCTAssertFalse(FS.exists(gone + "/Build/Products/Release/Old.app"))
        let left = try item(await scan(DerivedDataScanner(), c), "Gone-aaa")
        XCTAssertEqual(left.safety, .keep)
    }

    /// What cannot be read may hold a dSYM.
    func testUnreadableBuildFolderIsKept() async throws {
        let gone = try dd("Gone-aaa", workspace: env.home + "/projects/old/Old.xcodeproj")
        try env.write(gone + "/Build/Products/Release/Old.app.dSYM/x")
        for rel in ["Build/Products/Release", "Build"] {
            let closed = gone + "/" + rel
            chmod(closed, 0)
            defer { chmod(closed, 0o755) }
            let one = try item(await scan(DerivedDataScanner(), ctx()), "Gone-aaa")
            XCTAssertEqual(one.safety, .keep, rel)
            XCTAssertNil(one.action, rel)
        }
    }
}

// MARK: - Sessions

final class CodexSessionTests: ScannerTestCase {
    let a = "019e0189-0000-7000-8000-00000000000a", b = "019e0189-0000-7000-8000-00000000000b"
    let c = "019e0189-0000-7000-8000-00000000000c"

    @discardableResult
    func rollout(_ id: String, cwd: String?, days: Double, refs: [String: Any] = [:], folder: String = "sessions/2026/05/07",
                 ext: String = "jsonl") throws -> String {
        var meta: [String: Any] = ["id": id, "timestamp": "2026-05-07T17:24:21Z", "base_instructions": ["text": String(repeating: "x", count: 100_000)]]
        if let cwd { meta["cwd"] = cwd }
        meta.merge(refs) { $1 }
        let line = try JSONSerialization.data(withJSONObject: ["timestamp": "t", "type": "session_meta", "payload": meta])
        let path = env.home + "/.codex/\(folder)/rollout-2026-05-07T17-24-21-\(id).\(ext)"
        try env.write(path, String(decoding: line, as: UTF8.self) + "\n{\"type\":\"event_msg\"}\n")
        try age(path, days: days)
        return path
    }

    private func codex(_ items: [CleanItem]) -> [CleanItem] { items.filter { $0.id.hasPrefix(CodexSessions.idPrefix) } }

    func testOldSessionsAreOneReviewItemPerFolder() async throws {
        let app = try env.mkdir(env.home + "/projects/app")
        let old = try rollout(a, cwd: app, days: 40)
        let archived = try rollout(b, cwd: app, days: 50, folder: "archived_sessions")
        try rollout(c, cwd: app, days: 2)
        try env.write(env.home + "/.codex/auth.json", "{}")

        let found = codex(await scan(SessionScanner(), ctx()))
        XCTAssertEqual(found.count, 1)
        let one = try XCTUnwrap(found.first)
        XCTAssertEqual(one.safety, .review, "never safe, so never cleaned automatically")
        XCTAssertEqual(one.title, "Codex · app")
        XCTAssertEqual(one.action, .trash([archived, old]))
        XCTAssertNil(one.tag)
        XCTAssertNil(PathAllowlist(home: env.home).refusal(.trash([archived, old])))
        XCTAssertEqual(ScanEngine.walkPaths(one), [archived, old])

        // Used again since the scan: the list is another one now.
        try age(old, days: 0)
        guard case .current(let now) = SessionScanner().recheck(one, ctx()) else { return XCTFail() }
        XCTAssertEqual(now.action, .trash([archived]))
        try age(archived, days: 0)
        guard case .unverifiable = SessionScanner().recheck(one, ctx()) else { return XCTFail() }
    }

    func testAChangedListIsSkipped() async throws {
        let old = try rollout(a, cwd: env.home + "/gone", days: 40)
        let oneItems = codex(await scan(SessionScanner(), ctx()))
        let one = try XCTUnwrap(oneItems.first)
        XCTAssertEqual(one.tag, L("Deleted"))
        try rollout(b, cwd: env.home + "/gone", days: 45)
        let ops = RecordingFileOps()
        let rechecker = DefaultRechecker(idleDays: 7)
        rechecker.custom[.sessions] = { [c = ctx()] in SessionScanner().recheck($0, c) }
        XCTAssertEqual(env.executor(rechecker: rechecker, fileOps: ops).execute([one], trigger: .manual).first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.exists(old))
    }

    func testARecentForkOrSubagentKeepsWhatItContinuesFrom() async throws {
        let app = try env.mkdir(env.home + "/projects/app")
        try rollout(a, cwd: app, days: 60)
        try rollout(b, cwd: app, days: 50, refs: ["forked_from_id": a])
        try rollout(c, cwd: app, days: 1, refs: ["history_base": ["thread_id": b, "ordinal": 4]])
        let found = codex(await scan(SessionScanner(), ctx()))
        XCTAssertTrue(found.isEmpty)
    }

    func testAFamilyGoesWithTheFolderItStartedIn() async throws {
        let app = try env.mkdir(env.home + "/projects/app")
        let root = try rollout(b, cwd: app, days: 60)
        let child = try rollout(a, cwd: env.home + "/elsewhere", days: 50, refs: ["session_id": b, "parent_thread_id": b])
        let found = codex(await scan(SessionScanner(), ctx()))
        XCTAssertEqual(found.map(\.title), ["Codex · app"])
        XCTAssertEqual(found.first?.action, .trash([child, root].sorted()))
    }

    func testNothingIsOfferedWhenASessionCannotBeRead() async throws {
        try rollout(a, cwd: env.home + "/gone", days: 60)
        try rollout(b, cwd: env.home + "/gone", days: 60, ext: "jsonl.zst")
        let oneItems = codex(await scan(SessionScanner(), ctx()))
        let one = try XCTUnwrap(oneItems.first)
        XCTAssertEqual(one.safety, .keep)
        XCTAssertNil(one.action)
        XCTAssertTrue(one.reason.contains(b), "names the file")
    }

    func testFilesCodexIgnoresChangeNothing() async throws {
        let old = try rollout(a, cwd: env.home + "/gone", days: 60)
        let day = env.home + "/.codex/sessions/2026/05/07"
        try env.write(env.home + "/.codex/sessions/rollout-2025-04-20-\(b).json", "{}")   // the first Codex
        try env.write(day + "/rollout-2026-05-07T17-24-22-\(b).jsonl", "")
        try env.write(day + "/rollout-2026-05-07T17-24-23-\(c).jsonl", "{\"type\":\"session_me")
        // Codex may be writing them right now.
        var items = codex(await scan(SessionScanner(), ctx()))
        XCTAssertEqual(items.first?.safety, .keep)
        for name in try FileManager.default.contentsOfDirectory(atPath: day) { try age(day + "/" + name, days: 60) }
        items = codex(await scan(SessionScanner(), ctx()))
        let one = try XCTUnwrap(items.first)
        XCTAssertEqual(one.safety, .review)
        XCTAssertEqual(one.action, .trash([old]))
        // A whole first line that says nothing is no file cut off: what it needs is unknown.
        let odd = day + "/rollout-2026-05-07T17-24-22-\(b).jsonl"
        try env.write(odd, "\n{}\n")
        try age(odd, days: 60)
        items = codex(await scan(SessionScanner(), ctx()))
        XCTAssertEqual(items.first?.safety, .keep)
    }

    func testASessionOpenInCodexIsKept() async throws {
        struct Open: ProcessDetailsReading {
            var pid: Int32, path: String
            func executablePath(_ pid: Int32) -> String? { nil }
            func startTime(_ pid: Int32) -> Date? { nil }
            func workingDirectory(_ pid: Int32) -> String? { "/" }
            func openFiles(_ pid: Int32) -> [String] { pid == self.pid ? [path] : [] }
        }
        let old = try rollout(a, cwd: env.home + "/gone", days: 60)
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: "\(getpid()) 1 agent-sweeper\n99999 1 codex", err: "", code: 0) }
        var c = ctx(runner: runner)
        c.processDetails = Open(pid: 99999, path: FS.resolvedOrSelf(old))
        let keptItems = codex(await scan(SessionScanner(), c))
        let kept = try XCTUnwrap(keptItems.first)
        XCTAssertEqual(kept.safety, .keep)
        XCTAssertNil(kept.action)

        c.processDetails = Open(pid: 99999, path: "/other")
        let freeItems = codex(await scan(SessionScanner(), c))
        let free = try XCTUnwrap(freeItems.first)
        XCTAssertEqual(free.safety, .review)
        c.processDetails = Open(pid: 99999, path: FS.resolvedOrSelf(old))
        guard case .current(let now) = SessionScanner().recheck(free, c) else { return XCTFail() }
        XCTAssertNil(now.action, "opened since the scan")
    }
}

final class SessionScannerTests: ScannerTestCase {
    func transcript(_ encoded: String, cwd: String, name: String = "s1") throws -> String {
        let dir = env.home + "/.claude/projects/" + encoded
        let cwdJSON = String(decoding: try JSONSerialization.data(withJSONObject: cwd, options: [.fragmentsAllowed]), as: UTF8.self)
        try env.write(dir + "/\(name).jsonl",
                      #"{"type":"summary","note":"no cwd here"}"# + "\n" + #"{"type":"user","cwd":"# + cwdJSON + #","x":1}"# + "\n")
        return dir
    }

    func testClaudeCodeSessions() async throws {
        let repo = try env.mkdir(env.home + "/projects/funnel")
        try env.mkdir(repo + "/.git")
        let deletedWT = try transcript("-p-funnel--claude-worktrees-old", cwd: repo + "/.claude/worktrees/old-one")
        try age(deletedWT, days: 2)   // past the one-hour grace window
        let deletedDir = try transcript("-gone", cwd: env.home + "/gone/folder")
        let active = try transcript("-p-funnel", cwd: repo)
        let stale = try transcript("-p-funnel-stale", cwd: repo, name: "s2")
        try age(stale, days: 45)
        try env.mkdir(env.home + "/.claude/projects/-empty")

        let items = await scan(SessionScanner(), ctx())
        let wt = try XCTUnwrap(items.first { $0.path == deletedWT })
        XCTAssertEqual(wt.safety, .safe)
        XCTAssertEqual(wt.repoPath, FS.resolvedOrSelf(repo))
        XCTAssertTrue(wt.reason.hasPrefix(L("Worktree deleted")))
        XCTAssertEqual(wt.action, .trash([deletedWT]))
        XCTAssertEqual(wt.title, "old-one")
        XCTAssertEqual(items.first { $0.path == deletedDir }?.safety, .safe)
        XCTAssertNil(items.first { $0.path == active }, "in use → not listed")
        XCTAssertEqual(items.first { $0.path == stale }?.safety, .review)
        XCTAssertEqual(items.first { $0.path.hasSuffix("-empty") }?.safety, .keep, "no transcript → keep")

        // Executor (with the scanner's re-check) trashes it; RecordingFileOps never touches disk.
        let rechecker = DefaultRechecker(idleDays: 7)
        let c = ctx()
        ScanEngine(categories: [.sessions]).installRechecks(on: rechecker) { c }
        let ops = RecordingFileOps()
        XCTAssertEqual(env.executor(rechecker: rechecker, fileOps: ops).execute([wt], trigger: .manual).first?.result, .done)
        XCTAssertEqual(ops.trashed, [deletedWT])

        // The worktree folder came back → re-check says it is no longer safe → skipped.
        try env.mkdir(repo + "/.claude/worktrees/old-one")
        let ops2 = RecordingFileOps()
        XCTAssertEqual(env.executor(rechecker: rechecker, fileOps: ops2).execute([wt], trigger: .manual).first?.result, .skipped)
        XCTAssertTrue(ops2.touched.isEmpty)
    }

    /// Review fixes: working folder on an unplugged drive → keep; saved memory → review; a folder
    /// shared by two projects is safe only when every project's folder is gone.
    func testSessionsOfflineMemoryAndSharedFolders() async throws {
        let offline = try transcript("-Volumes-NoSuchDrive-x", cwd: "/Volumes/AgentSweeperNoSuchDrive-\(UUID().uuidString)/x")
        let memory = try transcript("-gone-mem", cwd: env.home + "/gone/mem")
        try env.write(memory + "/memory/MEMORY.md", "- a fact")
        let live = try env.mkdir(env.home + "/projects/foo.bar")
        let shared = try transcript("-p-foo-bar", cwd: live, name: "a")
        _ = try transcript("-p-foo-bar", cwd: env.home + "/projects/foo-bar", name: "b")
        try age(shared + "/a.jsonl", days: 2)   // newest transcript points at the deleted project

        let items = await scan(SessionScanner(), ctx())
        let off = try XCTUnwrap(items.first { $0.path == offline })
        XCTAssertEqual(off.safety, .keep)
        XCTAssertNil(off.action)
        XCTAssertEqual(items.first { $0.path == memory }?.safety, .review, "auto-memory is never safe")
        XCTAssertNil(items.first { $0.path == shared }, "the other project still exists and is in use")
    }

    // MARK: Claude Desktop's sessions

    private let sessionID = "0a1b2c3d-1111-4222-8333-444455556666"
    private var desktopDir: String { env.home + "/Library/Application Support/Claude/claude-code-sessions/acct/org" }

    private func desktopSession(_ name: String, _ obj: [String: Any]) throws {
        try env.write(desktopDir + "/local_\(name).json", String(decoding: JSONSerialization.data(withJSONObject: obj), as: UTF8.self))
    }

    private func recheck(_ item: CleanItem, _ c: ScanContext) -> (ExecutionOutcome?, RecordingFileOps) {
        let rechecker = DefaultRechecker(idleDays: 7)
        ScanEngine(categories: [.sessions]).installRechecks(on: rechecker) { c }
        let ops = RecordingFileOps()
        return (env.executor(rechecker: rechecker, fileOps: ops).execute([item], trigger: .manual).first, ops)
    }

    /// The worktree was removed, the session reopened in a new one: the transcript moved there with the
    /// old folder on its first lines.
    func testSessionMovedToANewWorktreeIsNotDeleted() async throws {
        let old = env.home + "/projects/demo-app/.claude/worktrees/old-one"
        let new = try env.mkdir(env.home + "/projects/demo-app/.claude/worktrees/new-one")
        let dir = env.home + "/.claude/projects/" + DesktopSessionList.folderName(new)
        let line = { (cwd: String) in #"{"type":"user","cwd":"\#(cwd)"}"# + "\n" }
        // The new folder is far from the end: later lines hold no folder.
        try env.write(dir + "/\(sessionID).jsonl",
                      line(old) + line(new) + #"{"text":""# + String(repeating: "x", count: 100_000) + "\"}\n")
        try age(dir, days: 2)
        var items = await scan(SessionScanner(), ctx())
        XCTAssertNil(items.first { $0.path == dir }, "its current worktree exists: in use")

        try age(dir, days: 45)
        items = await scan(SessionScanner(), ctx())
        let stale = try XCTUnwrap(items.first { $0.path == dir })
        XCTAssertEqual(stale.safety, .review)
        XCTAssertEqual(stale.title, "new-one")
        XCTAssertNil(stale.tag)

        try FileManager.default.removeItem(atPath: new)   // test-made folder in the temp sandbox
        items = await scan(SessionScanner(), ctx())
        XCTAssertEqual(items.first { $0.path == dir }?.safety, .safe, "both worktrees are gone")
    }

    /// The last folder of the session is gone, but the worktree it belongs to is still there.
    func testDeletedSubfolderOfALiveWorktreeIsNotDeleted() async throws {
        let new = try env.mkdir(env.home + "/projects/demo-app/.claude/worktrees/new-one")
        let dir = env.home + "/.claude/projects/" + DesktopSessionList.folderName(new)
        try env.write(dir + "/\(sessionID).jsonl", #"{"cwd":"\#(env.home)/gone/old"}"# + "\n" + #"{"cwd":"\#(new)/build"}"# + "\n")
        try age(dir, days: 2)
        let items = await scan(SessionScanner(), ctx())
        XCTAssertNil(items.first { $0.path == dir })
    }

    /// A few transcripts may take a long read; with more than that, the folder is not safe.
    func testFolderWithManyLongTranscriptsIsNotSafe() async throws {
        let filler = String(repeating: #"{"type":"x"}"# + "\n", count: 100_000)   // over 1 MB naming no folder
        func fill(_ name: String, _ count: Int) throws -> String {
            let dir = env.home + "/.claude/projects/" + name
            for n in 0..<count { try env.write(dir + "/a\(n).jsonl", #"{"cwd":"\#(env.home)/gone/x"}"# + "\n" + filler) }
            try age(dir, days: 3)
            return dir
        }
        let few = try fill("-gone-few", SessionScanner.maxLongReads)
        let many = try fill("-gone-many-long", SessionScanner.maxLongReads + 1)
        let items = await scan(SessionScanner(), ctx())
        XCTAssertEqual(items.first { $0.path == few }?.safety, .safe)
        XCTAssertEqual(items.first { $0.path == many }?.safety, .review)
    }

    /// Only the newest transcripts are read; with some left out, the folder is not safe.
    func testFolderWithTooManyTranscriptsIsNotSafe() async throws {
        let live = try env.mkdir(env.home + "/projects/live")
        func fill(_ name: String) throws -> String {
            var dir = ""
            for n in 0...SessionScanner.maxTranscripts { dir = try transcript(name, cwd: env.home + "/gone/x", name: "a\(n)") }
            try age(dir, days: 3)
            return dir
        }
        let gone = try fill("-gone-many")
        let moved = try fill("-moved-many")
        // Last by name, newest by date.
        try env.write(moved + "/z.jsonl", #"{"cwd":"\#(env.home)/gone/x"}"# + "\n" + #"{"cwd":"\#(live)"}"# + "\n")
        try age(moved + "/z.jsonl", days: 2)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86400)], ofItemAtPath: moved)
        let items = await scan(SessionScanner(), ctx())
        XCTAssertEqual(items.first { $0.path == gone }?.safety, .review)
        XCTAssertNil(items.first { $0.path == moved }, "the newest transcript works in a folder that exists")
    }

    /// Desktop knows the session's folder but not its id, and the transcript is still under the old name.
    func testDesktopFolderMatchesTheTranscriptsFolders() async throws {
        let dir = env.home + "/.claude/projects/-old-name"
        try env.write(dir + "/\(sessionID).jsonl", #"{"cwd":"\#(env.home)/gone/a"}"# + "\n" + #"{"cwd":"\#(env.home)/gone/b"}"# + "\n")
        try age(dir, days: 2)
        try desktopSession("a", ["cwd": env.home + "/gone/b"])
        let items = await scan(SessionScanner(), ctx())
        XCTAssertEqual(items.first { $0.path == dir }?.safety, .keep)
    }

    func testDesktopListBehindABrokenLinkIsNotEmpty() throws {
        let support = try env.mkdir(env.home + "/Library/Application Support")
        let root = support + "/Claude/claude-code-sessions"
        XCTAssertTrue(DesktopSessionListReader(root: root).read().isComplete, "Claude Desktop is not there")
        try FileManager.default.createSymbolicLink(atPath: support + "/Claude", withDestinationPath: env.home + "/nowhere")
        XCTAssertFalse(DesktopSessionListReader(root: root).read().isComplete)

        let other = try env.mkdir(env.home + "/list")
        try FileManager.default.createSymbolicLink(atPath: other + "/acct", withDestinationPath: env.home + "/nowhere")
        XCTAssertFalse(DesktopSessionListReader(root: other).read().isComplete)
    }

    func testDesktopSessionsAreKeptAndArchivedOnesReviewed() async throws {
        let gone = env.home + "/gone/"
        let byID = try transcript("-gone-by-id", cwd: gone + "by-id", name: sessionID)
        let byFolder = try transcript(DesktopSessionList.folderName(gone + "by.folder"), cwd: gone + "by.folder")
        let archived = try transcript("-gone-archived", cwd: gone + "archived", name: "22222222-2222-4222-8222-222222222222")
        let unlisted = try transcript("-gone-unlisted", cwd: gone + "unlisted", name: "33333333-3333-4333-8333-333333333333")
        let live = try env.mkdir(env.home + "/projects/demo-app")
        let stale = try transcript(DesktopSessionList.folderName(live), cwd: live)
        for d in [byID, byFolder, archived, unlisted, stale] { try age(d, days: 45) }
        try desktopSession("a", ["cliSessionId": sessionID.uppercased(), "cwd": "/elsewhere"])
        try desktopSession("b", ["cwd": gone + "by.folder", "isArchived": false])
        try desktopSession("c", ["cliSessionId": "22222222-2222-4222-8222-222222222222", "isArchived": true])
        try desktopSession("d", ["cwd": live])
        // An old file counts too: a session not opened for months is still in the list.
        try age(desktopDir, days: 200)

        let items = await scan(SessionScanner(), ctx())
        for d in [byID, byFolder, stale] {
            let i = try XCTUnwrap(items.first { $0.path == d })
            XCTAssertEqual(i.safety, .keep, d)
            XCTAssertNil(i.action, d)
            XCTAssertTrue(i.reason.hasPrefix(L("In Claude Desktop's session list")), i.reason)
        }
        let a = try XCTUnwrap(items.first { $0.path == archived })
        XCTAssertEqual(a.safety, .review)
        XCTAssertTrue(a.reason.contains(L("archived in Claude Desktop")), a.reason)
        XCTAssertEqual(items.first { $0.path == unlisted }?.safety, .safe)
    }

    /// The list is read again right before cleaning.
    func testDesktopListIsCheckedAgainBeforeCleaning() async throws {
        let dir = try transcript("-gone", cwd: env.home + "/gone/x", name: sessionID)
        try age(dir, days: 2)
        try desktopSession("other", ["cliSessionId": "22222222-2222-4222-8222-222222222222"])
        let c = ctx()
        let first = await scan(SessionScanner(), c)
        let safe = try XCTUnwrap(first.first { $0.path == dir })
        XCTAssertEqual(safe.safety, .safe)

        try desktopSession("a", ["cliSessionId": sessionID])
        var (outcome, ops) = recheck(safe, c)
        XCTAssertEqual(outcome?.result, .skipped, "listed since the scan")
        XCTAssertTrue(ops.touched.isEmpty)

        try desktopSession("a", ["cliSessionId": sessionID, "isArchived": true])
        (outcome, ops) = recheck(safe, c)
        XCTAssertEqual(outcome?.result, .skipped, "picked as safe, now to review")
        XCTAssertTrue(ops.touched.isEmpty)

        let second = await scan(SessionScanner(), c)
        let review = try XCTUnwrap(second.first { $0.path == dir })
        XCTAssertEqual(review.safety, .review)
        (outcome, ops) = recheck(review, c)
        XCTAssertEqual(outcome?.result, .done, "archived and picked by hand")
        XCTAssertEqual(ops.trashed, [dir])
    }

    func testNothingIsSafeWhileTheDesktopListIsUnreadable() async throws {
        let dir = try transcript("-gone", cwd: env.home + "/gone/x", name: sessionID)
        try age(dir, days: 2)
        try env.write(desktopDir + "/local_a.json", #"{"cliSessionId":"#)
        var items = await scan(SessionScanner(), ctx())
        let i = try XCTUnwrap(items.first { $0.path == dir })
        XCTAssertEqual(i.safety, .review)
        XCTAssertTrue(i.reason.contains(L("Claude Desktop's session list could not be read")), i.reason)

        try desktopSession("a", ["cliSessionId": "22222222-2222-4222-8222-222222222222"])
        items = await scan(SessionScanner(), ctx())
        XCTAssertEqual(items.first { $0.path == dir }?.safety, .safe, "readable again")
    }

    func testTranscriptFolderNames() {
        XCTAssertEqual(DesktopSessionList.folderName("/Users/me/my_app/.claude/worktrees/a b"), "-Users-me-my-app--claude-worktrees-a-b")
        let long = "/Users/me/" + String(repeating: "x", count: 300)
        var list = DesktopSessionList()
        list.folders = [String(DesktopSessionList.folderName(long).lowercased().prefix(200))]
        XCTAssertEqual(list.status(folder: String(DesktopSessionList.folderName(long).prefix(200)) + "-1a2b3c", sessionIDs: []), .listed)
    }

    func testCwdParsing() throws {
        let f = try env.write(env.base + "/t.jsonl", #"{"a":"\"cwd\":\"/fake\""}"# + "\n" + #"{"cwd":"/Users/x/My \"Repo\"/aé"}"#)
        XCTAssertEqual(SessionScanner.cwd(fromTranscript: f), "/Users/x/My \"Repo\"/aé")
    }

    /// A folder named like a transcript opens, but reading it fails: the scan goes on without it.
    func testTranscriptThatCannotBeRead() async throws {
        let dir = env.home + "/.claude/projects/-gone-app"
        let folder = try env.mkdir(dir + "/\(sessionID).jsonl")
        XCTAssertNil(SessionScanner.cwd(fromTranscript: folder))
        XCTAssertNil(SessionScanner.recentCwds(fromTranscript: folder), "cannot tell")

        try age(dir, days: 45)
        let items = await scan(SessionScanner(), ctx())
        XCTAssertEqual(items.first { $0.path == dir }?.safety, .keep, "what it belongs to is unknown")
    }

    func testEditorWorkspaces() async throws {
        let ws = env.home + "/Library/Application Support/Cursor/User/workspaceStorage"
        try env.write(ws + "/h1/workspace.json", #"{"folder":"file:///nowhere/My%20App"}"#)
        try env.write(ws + "/h2/workspace.json", "{\"folder\":\"file://\(env.home)\"}")
        try env.write(ws + "/h3/workspace.json", #"{"folder":"vscode-remote://ssh-remote+box/home/x"}"#)
        try env.write(env.home + "/Library/Application Support/Windsurf/User/workspaceStorage/w1/workspace.json",
                      #"{"folder":"file:///nowhere/other"}"#)

        let items = await scan(SessionScanner(), ctx(running: [KnownApp.cursor.bundleID]))
        XCTAssertEqual(items.count, 2)
        let cursor = try item(items, "/h1")
        XCTAssertEqual(cursor.safety, .keep, "Cursor is running")
        XCTAssertNil(cursor.action)
        XCTAssertTrue(cursor.reason.contains("/nowhere/My App"))
        XCTAssertEqual(try item(items, "/w1").safety, .safe)
    }
}

// MARK: - Agent data

final class AgentDataScannerTests: ScannerTestCase {
    func testRules() async throws {
        let h = env.home
        let git = GitFixture(env: env)
        let repo = try env.mkdir(h + "/projects/cdp")
        try git.git(repo, "init", "-q", "-b", "main")
        try git.git(repo, "remote", "add", "origin", "git@github.com:acme/storefront.git")

        try env.write(h + "/.codeium/blob", String(repeating: "x", count: 200_000))
        try env.write(h + "/.agent-browser-storefront/Default/Cookies", String(repeating: "c", count: 100_000))
        try env.write(h + "/.kiro/settings.json", "{}")
        try env.write(h + "/.roo/tiny", "1")
        try env.write(h + "/.hermes/state", String(repeating: "x", count: 100_000))   // recent
        try env.write(h + "/.claude/projects/x", String(repeating: "x", count: 100_000))
        try env.write(h + "/.cursor/x", "x")
        try env.write(h + "/.not-an-agent/x", "x")
        for d in [".codeium", ".agent-browser-storefront", ".kiro", ".roo", ".claude", ".cursor"] { try age(h + "/" + d, days: 60) }
        try env.mkdir(h + "/real-ollama")
        try FileManager.default.createSymbolicLink(atPath: h + "/.ollama", withDestinationPath: h + "/real-ollama")

        let items = await scan(AgentDataScanner(), ctx(folders: [h + "/projects"]))
        XCTAssertEqual(Set(items.map(\.title)).count, items.count)
        let codeium = try item(items, "/.codeium")
        XCTAssertEqual(codeium.safety, .review)
        XCTAssertEqual(codeium.action, .trash([h + "/.codeium"]))
        XCTAssertFalse(codeium.sensitive)
        let browser = try item(items, "/.agent-browser-storefront")
        XCTAssertEqual(browser.safety, .review)
        XCTAssertTrue(browser.sensitive)
        XCTAssertEqual(browser.repoPath, FS.resolvedOrSelf(repo), "suffix matches the remote repo name")
        XCTAssertEqual(try item(items, "/.hermes").safety, .keep)
        let empty = try XCTUnwrap(items.first { $0.id == AgentDataScanner.emptyGroupID })
        XCTAssertEqual(empty.safety, .review)
        XCTAssertEqual(empty.action, .trash([h + "/.kiro", h + "/.roo"]))
        XCTAssertFalse(items.contains { $0.path.hasSuffix("/.claude") || $0.path.hasSuffix("/.cursor") || $0.path.hasSuffix(".not-an-agent") })
        XCTAssertFalse(items.contains { $0.path.hasSuffix("/.ollama") }, "symlinked folder is left alone")
        XCTAssertFalse(items.contains { $0.safety == .safe }, "agent data is never safe")

        // Re-check of the empty group: one folder filled up → the group is no longer selectable.
        try env.write(h + "/.roo/big", String(repeating: "x", count: 100_000))
        try age(h + "/.roo", days: 60)
        guard case .current(let cur) = AgentDataScanner().recheck(empty, ctx()) else { return XCTFail() }
        XCTAssertEqual(cur.safety, .keep)

        // Auto clean never touches agent data.
        let out = env.executor(fileOps: RecordingFileOps()).execute([codeium], trigger: .auto)
        XCTAssertEqual(out.first?.result, .skipped)
    }
}

// MARK: - Folder suggester

final class FolderSuggesterTests: ScannerTestCase {
    func testSuggestsParentOfReposFromHistory() throws {
        let src = env.base + "/data/sources"
        for r in ["a", "b", "c"] { try env.mkdir(src + "/\(r)/.git") }
        let other = env.home + "/work"
        try env.mkdir(other + "/z/.git")
        func session(_ n: String, _ cwd: String) throws {
            try env.write(env.home + "/.claude/projects/\(n)/s.jsonl", "{\"cwd\":\"\(cwd)\"}\n")
        }
        try session("1", src + "/a")
        try session("2", src + "/b/.claude/worktrees/gone-1")
        try session("3", src + "/c/sub")
        try session("4", other + "/z")
        try session("5", env.home)                       // $HOME is never suggested
        try session("6", "/private/tmp/scratch/x")       // temp is never suggested
        try env.write(env.home + "/Library/Application Support/Cursor/User/workspaceStorage/h/workspace.json",
                      "{\"folder\":\"file://\(src)/a\"}")

        // The sandbox itself lives under /private/var/folders, which real suggestions skip.
        let r = FolderSuggester(home: env.home, blockedPrefixes: ["/private/tmp", "/tmp"]).suggest()
        XCTAssertEqual(r.suggestions.map(\.path), [FS.resolvedOrSelf(src), FS.resolvedOrSelf(other)])
        let top = try XCTUnwrap(r.suggestions.first)
        XCTAssertTrue(top.recommended)
        XCTAssertEqual(top.repoCount, 3)
        XCTAssertEqual(top.sessions, ["Claude Code": 3, "Cursor": 1])
        XCTAssertFalse(r.suggestions.last?.recommended ?? true)
    }

    func testFallbackFolders() throws {
        try env.mkdir(env.home + "/Developer/app/.git")
        try env.write(env.home + "/Sites/index.html")
        let r = FolderSuggester(home: env.home).suggest()
        XCTAssertEqual(r.suggestions.map(\.path), [env.home + "/Developer"])
        XCTAssertTrue(r.suggestions.first?.recommended ?? false)
        XCTAssertNotNil(r.skipped[env.home + "/Sites"])
    }

    /// $HOME is never suggested, so a repo directly in it is suggested itself.
    func testRepoDirectlyInHomeIsSuggestedItself() throws {
        for r in ["myapp", "Documents"] { try env.mkdir(env.home + "/\(r)/.git") }
        XCTAssertEqual(FolderSuggester.parentFolder(of: env.home + "/myapp/src", home: env.home, blocked: []), env.home + "/myapp")
        XCTAssertNil(FolderSuggester.parentFolder(of: env.home + "/Documents", home: env.home, blocked: []))
        XCTAssertEqual(RepoIndex.findRepos(root: env.home + "/myapp"), [env.home + "/myapp"])
    }

    func testNothingFound() {
        XCTAssertTrue(FolderSuggester(home: env.home).suggest().suggestions.isEmpty)
    }
}

// MARK: - Engine & --scan-json

final class ScanEngineTests: ScannerTestCase {
    func testRunsAllAndFillsSizesLater() async throws {
        try env.write(env.home + "/.npm/_cacache/blob", String(repeating: "x", count: 50_000))
        let runner = RecordingRunner()
        runner.fake = { $0.first == "simctl" ? ShellResult(out: "{}", err: "", code: 0) : nil }
        let c = ctx(runner: runner)
        var sawItemsBeforeSizes = false
        var itemsSeen = Set<Category>()
        for await e in ScanEngine().events(c) {
            switch e {
            case .items(let cat, let items):
                itemsSeen.insert(cat)
                if cat == .caches { XCTAssertNil(items.first?.bytes) }
            case .sizes(let cat, let s):
                if cat == .caches { sawItemsBeforeSizes = itemsSeen.contains(.caches); XCTAssertGreaterThan(s.values.first ?? 0, 40_000) }
            case .problem, .finished: break
            }
        }
        XCTAssertEqual(itemsSeen, Set(Category.diskCategories))
        XCTAssertTrue(sawItemsBeforeSizes)
        let all = await ScanEngine().scanAll(c)
        XCTAssertGreaterThan(all.first { $0.path.hasSuffix("_cacache") }?.bytes ?? 0, 40_000)
    }

    func testHomeOverride() {
        XCTAssertEqual(ScanContext.resolveHome(environment: ["AGENT_SWEEPER_HOME": "/tmp/fake"], allowOverride: true), "/tmp/fake")
        XCTAssertEqual(ScanContext.resolveHome(environment: ["AGENT_SWEEPER_HOME": "/tmp/fake"], allowOverride: false),
                       NSHomeDirectory(), "the installed app ignores the override")
        XCTAssertEqual(ScanContext.resolveHome(environment: [:]), NSHomeDirectory())
    }

    func testScanJSONOptionsAndSettingsAreReadOnly() throws {
        let o = ScanJSON.parse(["bin", "--scan-json", "--folder", "/a", "--folder", "/b", "--idle-days", "4",
                                "--categories", "caches,build,nope", "--no-sizes"])
        XCTAssertEqual(o.folders, ["/a", "/b"])
        XCTAssertEqual(o.idleDays, 4)
        XCTAssertEqual(o.categories, [.caches, .build])
        XCTAssertFalse(o.sizes)

        let suite = "AgentSweeperTests.scanjson." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        var s = ScanJSON.readSettings(d, domain: suite)
        XCTAssertEqual(s.folders, [])
        XCTAssertEqual(s.source, "none")
        XCTAssertEqual(s.idleDays, 7)
        XCTAssertNil(d.object(forKey: SettingsKey.projectFolders), "reading never writes")

        d.set(try JSONEncoder().encode([ProjectFolder(path: "/new", source: .manual)]), forKey: SettingsKey.projectFolders)
        d.set(9, forKey: SettingsKey.worktreeIdleDays)
        s = ScanJSON.readSettings(d, domain: suite)
        XCTAssertEqual(s.folders, ["/new"])
        XCTAssertEqual(s.idleDays, 9)
    }

    func testOutputSummary() throws {
        let items = [
            CleanItem(id: "1", category: .caches, title: "a", path: "/x/a", safety: .safe, reason: "r", bytes: 10, lastUsed: nil, action: .delete(["/x/a"])),
            CleanItem(id: "2", category: .caches, title: "b", path: "/x/b", safety: .keep, reason: "r", bytes: 5, lastUsed: nil, action: nil),
        ]
        let out = ScanJSON.output(items, ctx(), foldersSource: "test", suggestions: nil)
        XCTAssertEqual(out.summary["caches"]?.count, 2)
        XCTAssertEqual(out.summary["caches"]?.safeBytes, 10)
        XCTAssertEqual(out.summary["caches"]?.keep, 1)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: enc.encode(out)) as? [String: Any])
        let first = try XCTUnwrap((json["items"] as? [[String: Any]])?.first)
        for k in ["category", "path", "safety", "reason", "bytes"] { XCTAssertNotNil(first[k], k) }
        XCTAssertEqual(first["action"] as? String, "delete")
    }
}
