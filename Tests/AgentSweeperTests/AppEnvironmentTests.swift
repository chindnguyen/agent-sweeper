import XCTest

/// Dev/production isolation: separate identity and data folder, dry run by default in the dev build,
/// and the `ALLOW_REAL_ACTIONS` gate. Every Executor here gets recorders; nothing outside the
/// TestEnv sandbox is touched.
final class AppEnvironmentTests: XCTestCase {
    var env: TestEnv!
    let prodID = "app.chind.AgentSweeper"
    let devID = "app.chind.AgentSweeper.dev"

    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    /// The "real" HOME of these tests is `env.base/real-home`, so a fake HOME can be put beside it.
    var realHome: String { env.base + "/real-home" }

    func dev(_ vars: [String: String] = [:]) -> AppEnvironment {
        try? FileManager.default.createDirectory(atPath: realHome, withIntermediateDirectories: true)
        return AppEnvironment(bundleID: devID, info: [AppEnvironment.infoKey: "dev"], environment: vars,
                              realHome: realHome)
    }

    func prod(_ vars: [String: String] = [:]) -> AppEnvironment {
        AppEnvironment(bundleID: prodID, info: [AppEnvironment.infoKey: "production"], environment: vars,
                       realHome: realHome)
    }

    // MARK: Identity & data folder

    /// The version label opens this version's changelog entry on the download site.
    func testChangelogURL() {
        XCTAssertEqual(AppVersion.changelogURL(for: "1.1.3").absoluteString, "https://sweeper.chind.app/changelog#v1.1.3")
    }

    func testModeAndBundleID() {
        XCTAssertEqual(prod().mode, .production)
        XCTAssertEqual(dev().mode, .dev)
        XCTAssertEqual(dev().bundleID, devID)
        // A .dev bundle id is dev even without the Info.plist key; a missing key alone means production.
        XCTAssertEqual(AppEnvironment(bundleID: devID, info: [:], environment: [:]).mode, .dev)
        XCTAssertEqual(AppEnvironment(bundleID: devID, info: [AppEnvironment.infoKey: "production"], environment: [:]).mode, .dev)
        XCTAssertEqual(AppEnvironment(bundleID: prodID, info: [:], environment: [:]).mode, .production)
        XCTAssertEqual(AppEnvironment(bundleID: nil, info: [:], environment: [:]).bundleID, prodID)
    }

    func testDataDirectoryIsPerBundleID() {
        let support = realHome + "/Library/Application Support"
        XCTAssertEqual(prod().dataDirectory.path, support + "/" + prodID)
        XCTAssertEqual(dev().dataDirectory.path, support + "/" + devID)
        XCTAssertNotEqual(prod().dataDirectory, dev().dataDirectory)
        XCTAssertEqual(dev().historyStore.fileURL.path, support + "/" + devID + "/history.jsonl")
        XCTAssertEqual(dev().defaultsDomain, devID)
        // A fake HOME changes what is scanned, not where the app keeps its own files.
        let fake = env.base + "/fake"
        XCTAssertEqual(dev([AppEnvironment.homeKey: fake]).dataDirectory, dev().dataDirectory)
        XCTAssertEqual(dev([AppEnvironment.homeKey: fake]).home, fake)
    }

    func testCurrentFollowsTheRunningBundle() {
        XCTAssertEqual(AppEnvironment.current.defaultsDomain, Bundle.main.bundleIdentifier ?? prodID)
        XCTAssertEqual(HistoryStore.defaultDirectory, AppEnvironment.current.dataDirectory)
    }

    func testDevFlagsAndTitles() {
        XCTAssertFalse(dev().autoCleanAllowed)
        XCTAssertFalse(dev().loginItemAllowed)
        XCTAssertTrue(prod().autoCleanAllowed)
        XCTAssertEqual(dev().title("Agent Sweeper"), "Agent Sweeper Dev")
        XCTAssertEqual(prod().title("Agent Sweeper"), "Agent Sweeper")
    }

    // MARK: Gate

    func testProductionIsAlwaysReal() {
        XCTAssertEqual(prod().actionGate, .real)
        XCTAssertEqual(prod([AppEnvironment.allowRealActionsKey: "1"]).actionGate, .real)
    }

    func testDevDefaultsToDryRun() {
        XCTAssertTrue(dev().actionGate.isDryRun)
        let fake = try! env.mkdir(env.base + "/fake")
        XCTAssertTrue(dev([AppEnvironment.homeKey: fake]).actionGate.isDryRun, "fake HOME alone is not enough")
        XCTAssertTrue(dev([AppEnvironment.allowRealActionsKey: "true", AppEnvironment.homeKey: fake]).actionGate.isDryRun)
    }

    func testAllowRealActionsWithoutFakeHomeIsRefused() {
        XCTAssertTrue(dev([AppEnvironment.allowRealActionsKey: "1"]).actionGate.isDryRun)
        XCTAssertTrue(dev([AppEnvironment.allowRealActionsKey: "1", AppEnvironment.homeKey: "relative/path"]).actionGate.isDryRun)
    }

    func testAllowRealActionsWithRealHomeIsRefused() throws {
        let allow = AppEnvironment.allowRealActionsKey
        XCTAssertTrue(dev([allow: "1", AppEnvironment.homeKey: realHome]).actionGate.isDryRun)
        XCTAssertTrue(dev([allow: "1", AppEnvironment.homeKey: realHome + "/"]).actionGate.isDryRun)
        XCTAssertTrue(dev([allow: "1", AppEnvironment.homeKey: realHome + "/../real-home"]).actionGate.isDryRun)
        // A symlink to the real HOME is the real HOME.
        let link = env.base + "/link-to-home"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: realHome)
        XCTAssertTrue(dev([allow: "1", AppEnvironment.homeKey: link]).actionGate.isDryRun)
        // A folder that contains the real HOME would allow all of it.
        XCTAssertTrue(dev([allow: "1", AppEnvironment.homeKey: env.base]).actionGate.isDryRun)
        XCTAssertTrue(dev([allow: "1", AppEnvironment.homeKey: "/"]).actionGate.isDryRun)
        // A fake HOME that does not exist.
        XCTAssertTrue(dev([allow: "1", AppEnvironment.homeKey: env.base + "/missing"]).actionGate.isDryRun)
    }

    func testAllowRealActionsWithSeparateFakeHomeIsConfined() throws {
        let fake = try env.mkdir(env.base + "/fake")
        let gate = dev([AppEnvironment.allowRealActionsKey: "1", AppEnvironment.homeKey: fake]).actionGate
        XCTAssertEqual(gate, .confined(home: FS.resolvedOrSelf(fake)))
    }

    func testRealUserHomeIsRefusedForTheRunningUser() {
        let real = AppEnvironment.passwdHome()
        let e = AppEnvironment(bundleID: devID, info: [:], environment: [AppEnvironment.allowRealActionsKey: "1",
                                                                         AppEnvironment.homeKey: real])
        XCTAssertTrue(e.actionGate.isDryRun)
    }

    // MARK: Executor in the dev build

    func testDryRunTouchesNoFileGitOrSimctl() throws {
        let cache = try env.mkdir(env.home + "/.cache/uv")
        let trashMe = try env.mkdir(env.home + "/old-stuff")
        let repo = try env.mkdir(env.home + "/projects/app")
        let wt = try env.mkdir(env.home + "/worktrees/feature")
        let udid = UUID().uuidString
        var items = [env.pathItem(cache), env.pathItem(trashMe, trash: true)]
        items.append(CleanItem(id: wt, category: .worktrees, title: "feature", path: wt, repoPath: repo, safety: .safe,
                               reason: "test", bytes: 1, lastUsed: nil,
                               action: .gitWorktreeRemove(repo: repo, path: wt, branch: "feature")))
        items.append(CleanItem(id: repo + "#prune", category: .worktrees, title: "prune", path: repo, repoPath: repo,
                               safety: .safe, reason: "test", bytes: nil, lastUsed: nil,
                               action: .gitWorktreePrune(repo: repo, path: env.home + "/gone")))
        items.append(CleanItem(id: udid, category: .simulators, title: "iPhone", path: udid, repoPath: nil, safety: .safe,
                               reason: "test", bytes: 1, lastUsed: nil, action: .simctlDelete(udid: udid)))

        let ops = RecordingFileOps()
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: "", err: "", code: 0) }
        let ex = env.executor(rechecker: PassThroughRechecker(), runner: runner, deleteMergedBranches: true,
                              fileOps: ops, environment: dev())
        XCTAssertTrue(ex.gate.isDryRun)
        let out = ex.execute(items, trigger: .manual)

        XCTAssertEqual(out.map(\.result), Array(repeating: .done, count: items.count), out.map(\.reason).description)
        XCTAssertTrue(out.allSatisfy(\.dryRun))
        XCTAssertTrue(ops.touched.isEmpty, "no real file operation")
        XCTAssertTrue(runner.calls.isEmpty, "no git or simctl process")
        XCTAssertTrue(FS.exists(cache) && FS.exists(trashMe) && FS.exists(wt))

        // What would have happened is recorded.
        let recordedOps = try XCTUnwrap(ex.fileOps as? DryRunFileOps).log
        XCTAssertEqual(recordedOps, ["remove \(cache)", "trash \(trashMe)"])
        let recordedCmds = try XCTUnwrap(ex.runner as? DryRunCommandRunner).log
        XCTAssertTrue(recordedCmds.contains { $0.hasSuffix("worktree remove \(wt)") })
        XCTAssertTrue(recordedCmds.contains { $0.hasSuffix("branch -d feature") })
        XCTAssertTrue(recordedCmds.contains { $0.hasSuffix("worktree prune") })
        XCTAssertTrue(recordedCmds.contains { $0.hasSuffix("simctl delete \(udid)") })

        let history = env.history.load()
        XCTAssertEqual(history.count, items.count)
        XCTAssertTrue(history.allSatisfy { $0.dryRun == true })
        let line = try String(contentsOf: env.history.fileURL, encoding: .utf8)
        XCTAssertTrue(line.contains("\"dryRun\":true"))
    }

    func testDryRunStillEnforcesAllowlist() throws {
        let outside = try env.mkdir(env.outside + "/cache")
        let ex = env.executor(rechecker: PassThroughRechecker(), fileOps: RecordingFileOps(), environment: dev())
        let out = ex.execute([env.pathItem(outside)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(out.first?.dryRun ?? false)
        XCTAssertTrue(try XCTUnwrap(ex.fileOps as? DryRunFileOps).log.isEmpty, "refused before it is even recorded")
    }

    func testAutoCleanIsAlwaysOffInDevBuild() throws {
        let cache = try env.mkdir(env.home + "/.cache/uv")
        let fake = try env.mkdir(env.base + "/fake")
        for e in [dev(), dev([AppEnvironment.allowRealActionsKey: "1", AppEnvironment.homeKey: fake])] {
            let ops = RecordingFileOps()
            let out = env.executor(rechecker: PassThroughRechecker(), fileOps: ops, environment: e)
                .execute([env.pathItem(cache)], trigger: .auto)
            XCTAssertEqual(out.first?.result, .skipped)
            XCTAssertTrue(ops.touched.isEmpty)
        }
    }

    func testConfinedModeActsOnlyInsideFakeHome() throws {
        // The fake HOME is env.home; its own real-home sits beside it.
        let e = dev([AppEnvironment.allowRealActionsKey: "1", AppEnvironment.homeKey: env.home])
        let inside = try env.mkdir(env.home + "/.cache/uv")
        let project = try env.mkdir(env.outside + "/projects/cache")
        let tmp = "/private/tmp/agent-sweeper-never-" + UUID().uuidString
        let udid = UUID().uuidString
        var tmpItem = env.pathItem(inside); tmpItem.path = tmp; tmpItem.action = .delete([tmp])
        let sim = CleanItem(id: udid, category: .simulators, title: "iPhone", path: udid, repoPath: nil, safety: .safe,
                            reason: "test", bytes: 1, lastUsed: nil, action: .simctlDelete(udid: udid))

        let ops = RecordingFileOps()
        let runner = RecordingRunner()
        runner.fake = { _ in ShellResult(out: "", err: "", code: 0) }
        let ex = env.executor(rechecker: PassThroughRechecker(), runner: runner,
                              projectFolders: [env.outside + "/projects"], fileOps: ops, environment: e)
        let out = ex.execute([env.pathItem(inside), env.pathItem(project), tmpItem, sim], trigger: .manual)

        XCTAssertEqual(out.map(\.result), [.done, .skipped, .skipped, .skipped], out.map(\.reason).description)
        XCTAssertFalse(out[0].dryRun)
        XCTAssertEqual(ops.removed, [inside], "real (injected) file op, inside the fake HOME only")
        XCTAssertTrue(runner.calls.isEmpty, "simulators are never deleted by the dev build")
    }

    // MARK: History format

    func testHistoryDryRunFieldIsOptional() throws {
        let store = env.history
        store.append(HistoryEntry(date: Date(), category: .caches, path: "/a", action: .delete, bytes: 1,
                                  result: .done, reason: "x", trigger: .manual))
        store.append(HistoryEntry(date: Date(), category: .caches, path: "/b", action: .delete, bytes: 1,
                                  result: .done, reason: "x", trigger: .manual, dryRun: true))
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertFalse(lines[0].contains("dryRun"), "production lines keep the original format")
        XCTAssertTrue(lines[1].contains("\"dryRun\":true"))
        XCTAssertEqual(store.load().map(\.dryRun), [nil, true])
    }

    // MARK: Build configuration

    /// The generated project (xcodegen runs before the tests): Release keeps the installed app's
    /// identity, Debug is the separate `.dev` app.
    func testBuildConfigurations() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pbx = try String(contentsOf: root.appendingPathComponent("AgentSweeper.xcodeproj/project.pbxproj"), encoding: .utf8)
        // XCBuildConfiguration blocks of the app target: the ones that set ASSETCATALOG_COMPILER_APPICON_NAME.
        let blocks = pbx.components(separatedBy: "isa = XCBuildConfiguration;").dropFirst()
            .map { $0.components(separatedBy: "name = ").prefix(2).joined(separator: "name = ") }
            .filter { $0.contains("ASSETCATALOG_COMPILER_APPICON_NAME") }
        func block(_ name: String) throws -> String {
            try XCTUnwrap(blocks.first { $0.contains("name = \(name);") }, "no \(name) config")
        }
        let debug = try block("Debug"), release = try block("Release")
        XCTAssertTrue(release.contains("PRODUCT_BUNDLE_IDENTIFIER = app.chind.AgentSweeper;"))
        XCTAssertTrue(release.contains("AGENT_SWEEPER_ENVIRONMENT = production;"))
        XCTAssertTrue(release.contains("PRODUCT_NAME = \"Agent Sweeper\";"))
        XCTAssertTrue(debug.contains("PRODUCT_BUNDLE_IDENTIFIER = app.chind.AgentSweeper.dev;"))
        XCTAssertTrue(debug.contains("AGENT_SWEEPER_ENVIRONMENT = dev;"))
        XCTAssertTrue(debug.contains("PRODUCT_NAME = \"Agent Sweeper Dev\";"))

        let yml = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertTrue(yml.contains("AgentSweeperEnvironment: $(AGENT_SWEEPER_ENVIRONMENT)"))
        XCTAssertTrue(yml.contains("CFBundleDisplayName: $(APP_DISPLAY_NAME)"))
    }

    func testScriptsKeepDevAwayFromInstalledApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dev = try String(contentsOf: root.appendingPathComponent("dev.sh"), encoding: .utf8)
        XCTAssertTrue(dev.contains("-configuration Debug"))
        XCTAssertFalse(dev.contains("~/Applications/"), "dev.sh never installs")
        XCTAssertFalse(dev.contains("rm -rf"))
        let release = try String(contentsOf: root.appendingPathComponent("release.sh"), encoding: .utf8)
        XCTAssertTrue(release.contains("-configuration Release"))
        XCTAssertTrue(release.contains("NAME=\"Agent Sweeper\""))
        XCTAssertTrue(release.contains("SLUG=\"AgentSweeper\""))
    }

    // MARK: First Agent Sweeper release

    func testReleaseIsAgentSweeper() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let yml = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertNotNil(yml.range(of: #"MARKETING_VERSION: "\d+\.\d+\.\d+"\n"#, options: .regularExpression),
                        "MARKETING_VERSION is a plain x.y.z")
        XCTAssertTrue(yml.contains("APP_DISPLAY_NAME: Agent Sweeper\n"))
        XCTAssertTrue(yml.contains("CFBundleName: $(APP_DISPLAY_NAME)"))
    }

    /// build.sh installs Agent Sweeper.app and moves an older bundle (same id) to the Trash, never rm -rf.
    func testBuildScriptReplacesAnOlderBundleThroughTheTrash() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let build = try String(contentsOf: root.appendingPathComponent("build.sh"), encoding: .utf8)
        XCTAssertFalse(build.contains("rm -rf"))
        XCTAssertFalse(build.contains("sudo"))
        XCTAssertTrue(build.contains("NAME=\"Agent Sweeper\""))
        XCTAssertTrue(build.contains("/usr/bin/trash"))
        XCTAssertTrue(build.contains("BUNDLE_ID=\"app.chind.AgentSweeper\""))
    }

    func testLoginItemRefreshOnlyWhenEnabledAndMoved() {
        let new = "/Users/x/Applications/Agent Sweeper.app"
        let old = "/Users/x/Applications/Old/Agent Sweeper.app"
        // Registered but no path recorded yet: refresh once.
        XCTAssertTrue(LoginItemRefresh.needsRefresh(allowed: true, enabled: true, recordedPath: nil, currentPath: new))
        XCTAssertTrue(LoginItemRefresh.needsRefresh(allowed: true, enabled: true, recordedPath: old, currentPath: new))
        XCTAssertFalse(LoginItemRefresh.needsRefresh(allowed: true, enabled: true, recordedPath: new, currentPath: new))
        // Never registers one the user did not have, never in the dev build.
        XCTAssertFalse(LoginItemRefresh.needsRefresh(allowed: true, enabled: false, recordedPath: nil, currentPath: new))
        XCTAssertFalse(LoginItemRefresh.needsRefresh(allowed: false, enabled: true, recordedPath: nil, currentPath: new))
    }
}
