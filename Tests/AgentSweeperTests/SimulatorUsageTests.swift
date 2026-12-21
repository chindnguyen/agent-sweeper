import XCTest

/// Answers from a table and never starts a process: `simctl shutdown` can never reach a real simulator.
final class ScriptedRunner: CommandRunning {
    private(set) var calls: [[String]] = []
    var answer: ([String]) -> ShellResult
    private let lock = NSLock()
    init(_ answer: @escaping ([String]) -> ShellResult) { self.answer = answer }
    func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
        lock.lock(); calls.append(args); lock.unlock()
        return answer(args)
    }
    var shutdowns: [[String]] { calls.filter { $0.first == "simctl" && $0.dropFirst().first == "shutdown" } }
}

// MARK: - Process tree

final class ProcessTreeTests: XCTestCase {
    let panel = "0D542C49-936C-4D0B-8EA2-B30D1C15FF11"
    let tested = "DC1A7AE3-EEF6-4983-A1D0-FE8E18B58C99"
    let idle = "5B0F2A11-1111-4222-8333-944455556666"
    let devices = "/Users/me/Library/Developer/CoreSimulator/Devices"

    /// A `ps -axww -o pid=,ppid=,args=` shaped like the one seen on the development machine.
    var psOutput: String {
        """
            1     0 /sbin/launchd
         7809     1 /Applications/Claude.app/Contents/MacOS/Claude
        37667     1 launchd_sim \(devices)/\(panel)/data/var/run/launchd_bootstrap.plist
        52044  7809 /Applications/Claude.app/Contents/Helpers/disclaimer -- xcrun simctl spawn \(panel) notifyutil -v -w com.apple.backboardd.orientation
        52048 52044 /Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl spawn \(panel) notifyutil -v
        71440 37667 \(devices)/\(panel)/data/Containers/Bundle/Application/AFA2/DemoBudget.app/PlugIns/DemoBudgetWidgets.appex/DemoBudgetWidgets -BSServiceDomains
        55355     1 launchd_sim \(devices)/\(tested)/data/var/run/launchd_bootstrap.plist
        57711 55355 \(devices)/\(tested)/data/Containers/Bundle/Application/CECD/DemoBudget.app/DemoBudget -devUser c
        57712 55355 \(devices)/\(tested)/data/Containers/Bundle/Application/AAAA/Preferences.app/Preferences
        60000     1 /Users/me/.local/bin/claude --resume
        60010 60000 /bin/zsh -c xcodebuild test -scheme App -destination id=\(tested)
        60011 60010 /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild test -scheme App -destination id=\(tested)
        61000     1 /opt/homebrew/bin/node /opt/homebrew/lib/node_modules/appium/index.js --udid \(tested)
        62000     1 /usr/local/bin/mystery-tool --device \(tested.lowercased())
        63000     1 launchd_sim \(devices)/\(idle)/data/var/run/launchd_bootstrap.plist
        """
    }

    func testParsesTable() {
        let t = ProcessTable.parse(psOutput)
        XCTAssertEqual(t.entries[52048]?.ppid, 52044)
        XCTAssertEqual(t.chain(from: 52048).map(\.pid), [52048, 52044, 7809])
        XCTAssertEqual(t.launchdSims(), [panel: 37667, tested: 55355, idle: 63000])
    }

    func testClaudePanelHoldsItsSimulator() {
        let u = ProcessTable.parse(psOutput).usage(udid: panel, booted: true)
        XCTAssertEqual(u.clients.map(\.name), ["Claude"])
        XCTAssertEqual(u.clients.first?.pids, [52048], "the wrapper is named through its child")
        XCTAssertTrue(u.clients.first?.recognized == true)
        XCTAssertEqual(u.apps, [], "a widget extension is not the app running")
    }

    func testTestRunAppiumUnknownAndApps() {
        let info: (String) -> SimulatorRunningApp? = { path in
            path.hasSuffix("Preferences.app") ? SimulatorRunningApp(name: "Settings", bundleID: "com.apple.Preferences")
                                              : SimulatorRunningApp(name: "DemoBudget", bundleID: "com.example.demobudget")
        }
        let u = ProcessTable.parse(psOutput).usage(udid: tested, booted: true, appInfo: info)
        XCTAssertEqual(u.clients.map(\.name), ["xcodebuild test (Claude Code)", "Appium", "mystery-tool"])
        XCTAssertEqual(u.clients.map(\.recognized), [true, true, false])
        XCTAssertEqual(u.apps.map(\.name), ["DemoBudget"], "com.apple.* apps are skipped; apps are not clients")
        XCTAssertFalse(u.isUnheld)
    }

    func testRunningWithNoTool() {
        let u = ProcessTable.parse(psOutput).usage(udid: idle, booted: true)
        XCTAssertTrue(u.clients.isEmpty)
        XCTAssertTrue(u.isUnheld)
        XCTAssertEqual(SimulatorUsageCopy.line(u), L("Running · no tool holding it"))
        let twice = SimulatorUsage(booted: true, apps: [.init(name: "Demo", bundleID: "com.example.demo"), .init(name: "Demo", bundleID: "com.example.demo.dev")])
        XCTAssertEqual(SimulatorUsageCopy.apps(twice), "Demo")
        XCTAssertNil(SimulatorUsageCopy.line(SimulatorUsage(booted: false)))
        XCTAssertFalse(ProcessTable.parse(psOutput).usage(udid: idle, booted: false).isUnheld)
    }

    func testRecognizesKnownTools() {
        let cases: [(String, String)] = [
            ("/Applications/Claude.app/Contents/MacOS/Claude", "Claude"),
            ("node /Users/me/.npm/_npx/x/node_modules/@anthropic-ai/claude-code/cli.js", "Claude Code"),
            ("/Users/me/.local/bin/claude -p hi", "Claude Code"),
            ("/Applications/Codex.app/Contents/MacOS/Codex", "Codex"),
            ("node /opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js", "Codex"),
            ("/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)", "Cursor"),
            ("/Applications/Visual Studio Code.app/Contents/MacOS/Electron", "VS Code"),
            ("/Applications/Windsurf.app/Contents/MacOS/Electron", "Windsurf"),
            ("/Applications/Xcode.app/Contents/MacOS/Xcode", "Xcode"),
            ("/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild test-without-building -xctestrun x", "xcodebuild test"),
            ("/usr/bin/xcodebuild -scheme App build", "xcodebuild build"),
            ("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator -CurrentDeviceUDID X", "Simulator"),
            ("/usr/local/bin/appium --port 4723", "Appium"),
            ("/tmp/WebDriverAgentRunner-Runner.app/WebDriverAgentRunner-Runner", "WebDriverAgent"),
            ("/Users/me/.maestro/bin/maestro test flow.yaml", "Maestro"),
            ("node /repo/node_modules/.bin/detox test -c ios.sim", "Detox"),
            ("node /repo/node_modules/@expo/cli/build/bin/cli run:ios", "Expo"),
            ("/opt/flutter/bin/cache/dart-sdk/bin/dart /opt/flutter/bin/cache/flutter_tools.snapshot run -d X", "Flutter"),
            ("ruby /opt/homebrew/bin/fastlane scan", "fastlane"),
        ]
        for (args, name) in cases {
            XCTAssertEqual(ToolRecognizer.match(args)?.0, name, args)
        }
        XCTAssertNil(ToolRecognizer.match("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Resources/bin/simctl spawn X"))
        XCTAssertNil(ToolRecognizer.match("/Applications/Xcode.app/Contents/Developer/usr/bin/simctl list"),
                     "simctl inside Xcode.app is plumbing, not Xcode")
    }

    func testUnknownClientSkipsPlumbing() {
        let t = ProcessTable.parse("""
            100     1 /usr/local/bin/my-runner --sim
            101   100 /bin/zsh -c xcrun simctl io X screenshot
            102   101 /usr/bin/xcrun simctl io X screenshot
            """)
        XCTAssertEqual(ToolRecognizer.identify(t.chain(from: 102)), .init(name: "my-runner", recognized: false))
    }

    func testAppBundlePath() {
        XCTAssertEqual(ProcessTable.appBundlePath("/D/x/data/Containers/Bundle/Application/C1/My App.app/My App -x"),
                       "/D/x/data/Containers/Bundle/Application/C1/My App.app")
        XCTAssertNil(ProcessTable.appBundlePath("/D/x/data/Containers/Bundle/Application/C1/A.app/PlugIns/W.appex/W"))
        XCTAssertNil(ProcessTable.appBundlePath("/usr/libexec/backboardd"))
    }
}

// MARK: - Scanner + Executor

final class SimulatorShutdownTests: ScannerTestCase {
    let udid = "DC1A7AE3-EEF6-4983-A1D0-FE8E18B58C99"
    var state = "Booted"
    var present = true
    /// What `simctl list devices -j` prints instead of a device list (a broken read), when set.
    var brokenList: String?

    func devicesJSON() -> String {
        if let brokenList { return brokenList }
        let list: [[String: Any]] = present ? [["udid": udid, "name": "iPhone 17", "state": state, "isAvailable": true,
                                                "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"]] : []
        let obj: [String: Any] = ["devices": ["com.apple.CoreSimulator.SimRuntime.iOS-27-0": list]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    var devDir: String { env.home + "/Library/Developer/CoreSimulator/Devices/" + udid }

    func runner() -> ScriptedRunner {
        ScriptedRunner { [unowned self] args in
            if args == ["simctl", "list", "devices", "-j"] { return ShellResult(out: self.devicesJSON(), err: "", code: 0) }
            if args == ["simctl", "list", "devicetypes", "-j"] { return ShellResult(out: "{}", err: "", code: 1) }
            if args.first == "-axww" {
                return ShellResult(out: """
                    7809     1 /Applications/Claude.app/Contents/MacOS/Claude
                   55355     1 launchd_sim \(self.devDir)/data/var/run/launchd_bootstrap.plist
                   55402  7809 /Applications/Claude.app/Contents/Helpers/disclaimer -- xcrun simctl spawn \(self.udid) notifyutil
                   57711 55355 \(self.devDir)/data/Containers/Bundle/Application/C1/DemoBudget.app/DemoBudget
                   """, err: "", code: 0)
            }
            if args.first == "simctl", args.dropFirst().first == "shutdown" { return ShellResult(out: "", err: "", code: 0) }
            return ShellResult(out: "", err: "not scripted", code: 1)
        }
    }

    let prod = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [AppEnvironment.infoKey: "production"], environment: [:])

    func scanned(_ r: ScriptedRunner) async throws -> (CleanItem, ScanContext) {
        try env.mkdir(devDir + "/data/Containers/Bundle/Application/C1/DemoBudget.app")
        let plist: [String: Any] = ["CFBundleIdentifier": "com.example.demobudget", "CFBundleDisplayName": "DemoBudget"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: devDir + "/data/Containers/Bundle/Application/C1/DemoBudget.app/Info.plist"))
        let c = ctx(runner: r)
        let items = await scan(SimulatorScanner(), c)
        return (try XCTUnwrap(items.first), c)
    }

    func executor(_ r: ScriptedRunner, _ c: ScanContext, environment: AppEnvironment? = nil) -> Executor {
        let rechecker = DefaultRechecker(idleDays: 7, runner: r)
        ScanEngine(categories: [.simulators]).installRechecks(on: rechecker) { c }
        return env.executor(rechecker: rechecker, runner: r, fileOps: RecordingFileOps(), environment: environment ?? prod)
    }

    func testScanFillsUsageAndStaysKept() async throws {
        let r = runner()
        let (item, _) = try await scanned(r)
        XCTAssertEqual(item.safety, .keep, "SPEC §5.2: Booted is always kept")
        XCTAssertNil(item.action)
        XCTAssertFalse(item.isSelectable)
        XCTAssertEqual(item.simulator?.clients.map(\.name), ["Claude"])
        XCTAssertEqual(item.simulator?.apps.map(\.name), ["DemoBudget"])
        XCTAssertTrue(item.canShutDown)
        XCTAssertEqual(SimulatorUsageCopy.line(item.simulator), L("Used by Claude") + " · " + L("running DemoBudget"))
        XCTAssertEqual(r.calls.filter { $0.first == "-axww" }.count, 1, "one ps per scan")
        XCTAssertTrue(r.shutdowns.isEmpty, "scanning never shuts down")

        // A shutdown request never enters the clean selection.
        let req = try XCTUnwrap(item.shutdownRequest())
        XCTAssertEqual(req.action, .simctlShutdown(udid: udid))
        XCTAssertFalse(req.isSelectable)
        var sel = Selection()
        XCTAssertFalse(sel.toggle(req))
        XCTAssertFalse(sel.toggle(item))
        XCTAssertTrue(sel.isEmpty)

        // --scan-json carries it.
        let out = ScanJSON.output([item], ctx(runner: r), foldersSource: "test", suggestions: nil)
        XCTAssertEqual(out.items.first?.simulator?.clients.first?.name, "Claude")
    }

    func testNoProcessScanWhenNothingRuns() async throws {
        state = "Shutdown"
        let r = runner()
        let (item, _) = try await scanned(r)
        XCTAssertFalse(r.calls.contains { $0.first == "-axww" })
        XCTAssertFalse(item.canShutDown)
        XCTAssertNil(item.shutdownRequest())
    }

    func testShutdownRunsWhenStillBooted() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let out = executor(r, c).execute([try XCTUnwrap(item.shutdownRequest())], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertEqual(r.shutdowns, [["simctl", "shutdown", udid]])
        let h = env.history.load()
        XCTAssertEqual(h.last?.action, .simctlShutdown)
        XCTAssertEqual(h.last?.result, .done)
        XCTAssertEqual(h.last?.trigger, .manual)
    }

    func testRecheckSkipsAlreadyShutDownOrGone() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let req = try XCTUnwrap(item.shutdownRequest())
        state = "Shutdown"
        let out = executor(r, c).execute([req], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, L("Already shut down"))
        present = false
        XCTAssertEqual(executor(r, c).execute([req], trigger: .manual).first?.reason, L("No longer exists"))
        XCTAssertTrue(r.shutdowns.isEmpty)
        XCTAssertEqual(env.history.load().count, 2, "skips are logged")
    }

    /// Output that is not a device list (empty, cut short) must not read as "the device is gone".
    func testUnreadableListIsNotGone() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let req = try XCTUnwrap(item.shutdownRequest())
        for broken in ["", "{\"devices\": {", "{}"] {
            brokenList = broken
            let out = executor(r, c).execute([req], trigger: .manual)
            XCTAssertEqual(out.first?.result, .skipped)
            XCTAssertEqual(out.first?.reason, L("Could not read the simulator list"), "for \(broken.debugDescription)")
        }
        XCTAssertTrue(r.shutdowns.isEmpty)
        XCTAssertEqual(SimulatorScanner.parseDeviceList(#"{"devices":{}}"#)?.count, 0)
    }

    /// A list simctl could not give is reported as a problem (after one retry), never as "no simulators".
    func testUnreadableListIsReportedNotEmpty() async {
        brokenList = ""
        let r = runner()
        let c = ctx(runner: r)
        guard case .failure(let f) = SimulatorScanner.readDevices(c, retryDelay: 0) else { return XCTFail("expected a failure") }
        XCTAssertEqual(f.why, L("Could not read the simulator list"))
        let report = await SimulatorScanner().scanReport(c)
        XCTAssertTrue(report.items.isEmpty)
        XCTAssertNotNil(report.problem)

        brokenList = nil
        let ok = await SimulatorScanner().scanReport(c)
        XCTAssertNil(ok.problem)
        XCTAssertEqual(ok.items.count, 1)
    }

    /// Seen in practice: simctl answered `{"devices":{}}` while 42 simulators were on disk, and the page said
    /// "Nothing found". That is a failed read: retried, then reported.
    func testEmptyListWithDevicesOnDiskIsAFailure() async throws {
        try FileManager.default.createDirectory(atPath: devDir, withIntermediateDirectories: true)
        let udid = (devDir as NSString).lastPathComponent
        // An orphan folder whose device.plist does not name it is not a device CoreSimulator lists.
        FileManager.default.createFile(atPath: devDir + "/device.plist", contents: Data())
        brokenList = #"{"devices":{}}"#
        XCTAssertEqual(SimulatorScanner.deviceFoldersOnDisk(ctx(runner: runner())), 0)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["UDID": udid], format: .xml, options: 0)
        FileManager.default.createFile(atPath: devDir + "/device.plist", contents: plist)
        let c = ctx(runner: runner())
        guard case .failure(let f) = SimulatorScanner.readDevices(c, retryDelay: 0) else { return XCTFail("expected a failure") }
        XCTAssertEqual(f.why, L("The simulator list came back empty, but \(1) simulators are on disk"))

        try FileManager.default.removeItem(atPath: devDir + "/device.plist")
        guard case .success(let d) = SimulatorScanner.readDevices(c, retryDelay: 0) else { return XCTFail("no folders: really empty") }
        XCTAssertTrue(d.isEmpty)
    }

    func testWithoutRecheckRefused() async throws {
        let r = runner()
        let (item, _) = try await scanned(r)
        let out = env.executor(runner: r, environment: prod).execute([try XCTUnwrap(item.shutdownRequest())], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(r.shutdowns.isEmpty)
    }

    func testAutoNeverShutsDown() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let req = try XCTUnwrap(item.shutdownRequest())
        let ex = env.executor(rechecker: PassThroughRechecker(), runner: r, autoCleanCategories: Set(Category.allCases),
                              environment: prod)
        let out = ex.execute([req], trigger: .auto)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertEqual(out.first?.reason, L("Auto clean never shuts down simulators"))
        _ = c
        XCTAssertTrue(r.shutdowns.isEmpty)
        XCTAssertEqual(env.history.load().last?.trigger, .auto)
    }

    func testDevBuildOnlyRecords() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let dev = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [AppEnvironment.infoKey: "dev"],
                                 environment: [:], realHome: env.base + "/real-home")
        XCTAssertTrue(dev.actionGate.isDryRun)
        let ex = executor(r, c, environment: dev)
        let out = ex.execute([try XCTUnwrap(item.shutdownRequest())], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done)
        XCTAssertTrue(out.first?.dryRun == true)
        XCTAssertTrue(r.shutdowns.isEmpty, "the injected runner is never used in a dry run")
        XCTAssertEqual((ex.runner as? DryRunCommandRunner)?.log, ["\(Shell.xcrunPath) simctl shutdown \(udid)"])
        XCTAssertEqual(env.history.load().last?.dryRun, true)

        // Dev build with real actions in a fake HOME: simulators are machine-wide, so still refused.
        try env.mkdir(env.base + "/real-home")
        let fake = try env.mkdir(env.base + "/fake-home")
        let confined = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [AppEnvironment.infoKey: "dev"],
                                      environment: ["AGENT_SWEEPER_ALLOW_REAL_ACTIONS": "1", "AGENT_SWEEPER_HOME": fake],
                                      realHome: env.base + "/real-home")
        XCTAssertTrue(confined.actionGate.isConfined)
        let out2 = executor(r, c, environment: confined).execute([try XCTUnwrap(item.shutdownRequest())], trigger: .manual)
        XCTAssertEqual(out2.first?.result, .skipped)
        XCTAssertTrue(r.shutdowns.isEmpty)
    }

    func testRefusesMismatchedOrBadUDID() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        var bad = item
        bad.action = .simctlShutdown(udid: "11111111-1111-1111-1111-111111111111")
        var notUUID = item
        notUUID.action = .simctlShutdown(udid: "all")
        let out = executor(r, c).execute([bad, notUUID], trigger: .manual)
        XCTAssertEqual(out.map(\.result), [.skipped, .skipped])
        XCTAssertTrue(r.shutdowns.isEmpty)
    }

    func testShellRefusesBulkSimctl() {
        let r = ScriptedRunner { _ in ShellResult(out: "", err: "", code: 0) }
        for args in [["shutdown", "all"], ["shutdown", "booted"], ["delete", "unavailable"], ["delete", "all"],
                     ["erase", "all"], ["erase", "booted"], ["erase"], ["erase", udid, udid], ["erase", "--all"]] {
            XCTAssertEqual(Shell.simctl(args, runner: r).code, Shell.refusedCode, "\(args)")
        }
        XCTAssertTrue(r.calls.isEmpty)
        // One simulator, by UDID, is the only erase that goes through.
        XCTAssertEqual(Shell.simctl(["erase", udid], runner: r).code, 0)
        XCTAssertEqual(r.calls, [["simctl", "erase", udid]])
    }
}

// MARK: - Erase data (SPEC §5.2)

final class SimulatorEraseTests: ScannerTestCase {
    let udid = "5E1B2C3D-4A5B-4C6D-8E7F-901234567890"
    var state = "Shutdown"
    var present = true
    var available = true

    var devDir: String { env.home + "/Library/Developer/CoreSimulator/Devices/" + udid }

    func runner() -> ScriptedRunner {
        ScriptedRunner { [unowned self] args in
            if args == ["simctl", "list", "devices", "-j"] {
                let list: [[String: Any]] = self.present
                    ? [["udid": self.udid, "name": "iPhone 17", "state": self.state, "isAvailable": self.available,
                        "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"]] : []
                let obj: [String: Any] = ["devices": ["com.apple.CoreSimulator.SimRuntime.iOS-26-1": list]]
                return ShellResult(out: String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self), err: "", code: 0)
            }
            if args.first == "simctl", args.dropFirst().first == "erase" { return ShellResult(out: "", err: "", code: 0) }
            if args == ["simctl", "list", "runtimes", "-j"] {
                return ShellResult(out: #"{"runtimes":[{"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-1"}]}"#, err: "", code: 0)
            }
            return ShellResult(out: "", err: "not scripted", code: 1)
        }
    }

    let prod = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [AppEnvironment.infoKey: "production"], environment: [:])

    func install(_ name: String, folder: String, bundleID: String) throws {
        let app = devDir + "/data/Containers/Bundle/Application/\(folder)/\(name).app"
        try env.mkdir(app)
        let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleDisplayName": name]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: app + "/Info.plist"))
    }

    func scanned(_ r: ScriptedRunner) async throws -> (CleanItem, ScanContext) {
        try install("DemoBudget", folder: "C1", bundleID: "com.example.demobudget")
        try age(devDir, days: 2)
        let c = ctx(runner: r)
        let items = await scan(SimulatorScanner(), c)
        return (try XCTUnwrap(items.first), c)
    }

    func executor(_ r: ScriptedRunner, _ c: ScanContext, environment: AppEnvironment? = nil) -> Executor {
        let rechecker = DefaultRechecker(idleDays: 7, runner: r)
        ScanEngine(categories: [.simulators]).installRechecks(on: rechecker) { c }
        return env.executor(rechecker: rechecker, runner: r, fileOps: RecordingFileOps(), environment: environment ?? prod)
    }

    func erases(_ r: ScriptedRunner) -> [[String]] { r.calls.filter { $0.first == "simctl" && $0.dropFirst().first == "erase" } }

    func testRuntimeNames() {
        XCTAssertEqual(SimulatorScanner.runtimeName("com.apple.CoreSimulator.SimRuntime.iOS-26-1"), "iOS 26.1")
        XCTAssertEqual(SimulatorScanner.runtimeName("com.apple.CoreSimulator.SimRuntime.watchOS-11-0"), "watchOS 11.0")
        XCTAssertEqual(SimulatorScanner.runtimeName("com.apple.CoreSimulator.SimRuntime.xrOS-2-0"), "xrOS 2.0")
        XCTAssertEqual(SimulatorScanner.runtimeName("com.apple.CoreSimulator.SimRuntime.iOS-18-0-1"), "iOS 18.0.1")
        XCTAssertEqual(SimulatorScanner.runtimeName("com.example.Weird-Runtime"), "Weird-Runtime")
    }

    func testKeptDefaultDeviceCanBeErasedButNotSelected() async throws {
        let r = runner()
        let (item, _) = try await scanned(r)
        XCTAssertEqual(item.safety, .keep, "Xcode default device within the threshold")
        XCTAssertEqual(item.simulator?.runtime, "iOS 26.1")
        XCTAssertEqual(item.simulator?.installed, ["DemoBudget"])
        XCTAssertEqual(SimulatorUsageCopy.rowLine(item), "iOS 26.1 · " + item.reason)
        XCTAssertTrue(item.canErase)
        let req = try XCTUnwrap(item.eraseRequest())
        XCTAssertEqual(req.action, .simctlErase(udid: udid))
        XCTAssertFalse(req.isSelectable, "an erase never enters the clean selection")
        var sel = Selection()
        XCTAssertFalse(sel.toggle(req))
        XCTAssertTrue(sel.isEmpty)
        XCTAssertTrue(erases(r).isEmpty, "scanning never erases")
    }

    func testRunningOrUnavailableCannotBeErased() async throws {
        state = "Booted"
        let (booted, _) = try await scanned(runner())
        XCTAssertFalse(booted.canErase)
        XCTAssertNil(booted.eraseRequest())
        XCTAssertNil(EraseModel(item: booted))
        state = "Shutdown"; available = false
        let (missing, _) = try await scanned(runner())
        XCTAssertFalse(missing.canErase, "runtime not available: simctl erase would fail")
    }

    func testEraseRunsWhenStillShutDown() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let out = executor(r, c).execute([try XCTUnwrap(item.eraseRequest())], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertEqual(erases(r), [["simctl", "erase", udid]])
        let h = env.history.load()
        XCTAssertEqual(h.last?.action, .simctlErase)
        XCTAssertEqual(h.last?.trigger, .manual)
    }

    func testRecheckSkipsBootedGoneOrUsedSinceTheScan() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let req = try XCTUnwrap(item.eraseRequest())
        state = "Booted"
        XCTAssertEqual(executor(r, c).execute([req], trigger: .manual).first?.reason, L("Running now; shut it down first"))
        state = "Shutdown"; available = false
        XCTAssertEqual(executor(r, c).execute([req], trigger: .manual).first?.reason, L("Runtime not available right now"))
        available = true
        // An app installed after the scan: someone is using it, and the sheet did not list it.
        try install("Other", folder: "C2", bundleID: "com.example.other")
        XCTAssertEqual(executor(r, c).execute([req], trigger: .manual).first?.reason, L("Modified since the scan"))
        present = false
        XCTAssertEqual(executor(r, c).execute([req], trigger: .manual).first?.reason, L("No longer exists"))
        XCTAssertTrue(erases(r).isEmpty)
        XCTAssertEqual(env.history.load().count, 4, "skips are logged")
    }

    func testRefusesMismatchedOrBadUDIDAndUnverified() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        var other = item
        other.action = .simctlErase(udid: "11111111-1111-1111-1111-111111111111")
        var notUUID = item
        notUUID.action = .simctlErase(udid: "all")
        var notSim = try XCTUnwrap(item.eraseRequest())
        notSim.category = .caches
        XCTAssertEqual(executor(r, c).execute([other, notUUID, notSim], trigger: .manual).map(\.result), [.skipped, .skipped, .skipped])
        // No precise re-check registered: refused.
        let out = env.executor(runner: r, environment: prod).execute([try XCTUnwrap(item.eraseRequest())], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(erases(r).isEmpty)
    }

    func testAutoNeverErases() async throws {
        let r = runner()
        let (item, _) = try await scanned(r)
        let req = try XCTUnwrap(item.eraseRequest())
        XCTAssertEqual(AutoCleanSelector.refusal(req, categories: Set(Category.allCases)), L("Auto clean never erases simulators"))
        let ex = env.executor(rechecker: PassThroughRechecker(), runner: r, autoCleanCategories: Set(Category.allCases), environment: prod)
        let out = ex.execute([req], trigger: .auto)
        XCTAssertEqual(out.first?.reason, L("Auto clean never erases simulators"))
        XCTAssertTrue(erases(r).isEmpty)
    }

    func testDevBuildOnlyRecordsAndConfinedRefuses() async throws {
        let r = runner()
        let (item, c) = try await scanned(r)
        let req = try XCTUnwrap(item.eraseRequest())
        let dev = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [AppEnvironment.infoKey: "dev"],
                                 environment: [:], realHome: env.base + "/real-home")
        let ex = executor(r, c, environment: dev)
        let out = ex.execute([req], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done)
        XCTAssertTrue(out.first?.dryRun == true)
        XCTAssertTrue(erases(r).isEmpty, "the injected runner is never used in a dry run")
        XCTAssertEqual((ex.runner as? DryRunCommandRunner)?.log, ["\(Shell.xcrunPath) simctl erase \(udid)"])

        try env.mkdir(env.base + "/real-home")
        let fake = try env.mkdir(env.base + "/fake-home")
        let confined = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [AppEnvironment.infoKey: "dev"],
                                      environment: ["AGENT_SWEEPER_ALLOW_REAL_ACTIONS": "1", "AGENT_SWEEPER_HOME": fake],
                                      realHome: env.base + "/real-home")
        let out2 = executor(r, c, environment: confined).execute([req], trigger: .manual)
        XCTAssertEqual(out2.first?.reason, L("The dev build never erases simulators"))
        XCTAssertTrue(erases(r).isEmpty)
    }

    func testEraseModelNeedsTheCheckbox() async throws {
        let (item, _) = try await scanned(runner())
        var m = try XCTUnwrap(EraseModel(item: item))
        XCTAssertFalse(m.canConfirm)
        XCTAssertEqual(m.title, L("Erase \("iPhone 17")?"))
        XCTAssertEqual(m.willBeLost.first, L("\("DemoBudget") and their data"))
        m.acknowledged = true
        XCTAssertTrue(m.canConfirm)
        XCTAssertEqual(m.request?.action, .simctlErase(udid: udid))
        // Kept and erasable: the detail panel says it is never deleted but can be erased.
        XCTAssertEqual(ItemDetail.consequence(item).0,
                       L("Never deleted. Erase data empties it: its apps and their data go for good, the device stays."))
        var review = m.request!
        review.safety = .review
        XCTAssertEqual(ItemDetail.consequence(review).1, true, "the erase itself cannot be undone")
        let report = CleanReport(outcomes: [ExecutionOutcome(item: m.request!, result: .done, reason: "")], erase: true)
        XCTAssertTrue(report.summary.hasPrefix(L("Erased \(1) · skipped \(0) · failed \(0)")))
    }
}

// MARK: - Same name, Large

final class SimulatorBadgeTests: XCTestCase {
    func sim(_ id: String, _ name: String, runtime: String?, bytes: Int64 = 1, safety: Safety = .keep) -> CleanItem {
        CleanItem(id: id, category: .simulators, title: name, path: "/x/" + id, repoPath: nil, safety: safety,
                  reason: "Xcode default device", bytes: bytes, lastUsed: nil, action: nil,
                  simulator: SimulatorUsage(booted: false, runtime: runtime, isAvailable: true))
    }

    func testSameNameOnePerRuntimeOrDuplicates() {
        let a = sim("A", "iPad (A16)", runtime: "iOS 26.1"), b = sim("B", "iPad (A16)", runtime: "iOS 26.0")
        let c = sim("C", "iPhone 17", runtime: "iOS 26.1")
        let copies = SimulatorUsageCopy.sameName(a, in: [a, b, c])
        XCTAssertEqual(copies.map(\.id), ["B", "A"], "sorted by runtime")
        XCTAssertEqual(SimulatorUsageCopy.sameName(c, in: [a, b, c]).count, 1)
        XCTAssertEqual(SimulatorUsageCopy.sameNameHelp(copies),
                       L("\(2) simulators are named \("iPad (A16)"), one per runtime: \("iOS 26.0, iOS 26.1"). Each has its own apps and data."))
        let d = sim("D", "iPad (A16)", runtime: "iOS 26.1")
        XCTAssertEqual(SimulatorUsageCopy.sameNameHelp([a, d]),
                       L("\(2) simulators are named \("iPad (A16)") on \("iOS 26.1"): duplicates, each with its own apps and data."))
    }

    func testLargeOnlyForKeptFromFiveGB() {
        XCTAssertTrue(sim("A", "iPhone 17", runtime: "iOS 26.1", bytes: 25_100_000_000).isLargeKeptSimulator)
        XCTAssertTrue(sim("A", "iPhone 17", runtime: "iOS 26.1", bytes: 5_000_000_000).isLargeKeptSimulator)
        XCTAssertFalse(sim("A", "iPhone 17", runtime: "iOS 26.1", bytes: 4_999_999_999).isLargeKeptSimulator)
        XCTAssertFalse(sim("A", "iPhone 17", runtime: "iOS 26.1", bytes: 9_000_000_000, safety: .review).isLargeKeptSimulator)
        var unmeasured = sim("A", "iPhone 17", runtime: "iOS 26.1")
        unmeasured.bytes = nil
        XCTAssertFalse(unmeasured.isLargeKeptSimulator)
    }
}

// MARK: - Confirm sheet gate

final class ShutdownModelTests: XCTestCase {
    func sim(_ id: String, booted: Bool = true, clients: [String] = [], apps: [String] = []) -> CleanItem {
        CleanItem(id: id, category: .simulators, title: "iPhone " + id.prefix(2), path: "/x/" + id, repoPath: nil,
                  safety: booted ? .keep : .review, reason: booted ? "Running" : "x", bytes: 1, lastUsed: nil,
                  action: booted ? nil : .simctlDelete(udid: id),
                  simulator: SimulatorUsage(booted: booted,
                                            clients: clients.map { SimulatorClient(name: $0, recognized: true, pids: [1]) },
                                            apps: apps.map { SimulatorRunningApp(name: $0, bundleID: nil) }))
    }
    let a = "AAAAAAAA-1111-4222-8333-944455556666"
    let b = "BBBBBBBB-1111-4222-8333-944455556666"

    func testHeldSimulatorNeedsTheCheckbox() {
        var m = ShutdownModel(items: [sim(a, clients: ["Claude", "xcodebuild test (Claude Code)"], apps: ["DemoBudget"])])
        XCTAssertTrue(m.requiresAcknowledgement)
        XCTAssertFalse(m.canConfirm)
        XCTAssertEqual(m.ackText, L("I understand \("Claude, xcodebuild test (Claude Code)") is using this simulator"))
        m.acknowledged = true
        XCTAssertTrue(m.canConfirm)
        XCTAssertEqual(m.requests.map(\.action), [.simctlShutdown(udid: a)])
    }

    func testUnheldSimulatorNeedsNoCheckbox() {
        let m = ShutdownModel(items: [sim(a)])
        XCTAssertFalse(m.requiresAcknowledgement)
        XCTAssertTrue(m.canConfirm)
    }

    func testOnlyBootedSimulatorsEnter() {
        let m = ShutdownModel(items: [sim(a), sim(b, booted: false)])
        XCTAssertEqual(m.items.map(\.id), [a])
        XCTAssertFalse(ShutdownModel(items: [sim(b, booted: false)]).canConfirm)
    }

    @MainActor
    func testStoreKeepsShutdownApartFromSelection() {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.load([CategoryScan(category: .simulators, items: [sim(a, clients: ["Claude"]), sim(b, booted: false)])], at: Date())
        s.requestShutdown(s.scan(.simulators).items)
        XCTAssertEqual(s.shutdown?.items.map(\.id), [a])
        XCTAssertNil(s.confirm)
        XCTAssertTrue(s.selectedItems(.simulators).allSatisfy { $0.id != a }, "kept rows never get selected")
        s.runShutdown()   // locked: checkbox not ticked → nothing runs, sheet stays
        XCTAssertNotNil(s.shutdown)
        XCTAssertFalse(s.isCleaning)
        s.cancelShutdown()
        XCTAssertNil(s.shutdown)
    }

    func testRunningFilterAndBanner() {
        let items = [sim(a), sim(b, booted: false)]
        XCTAssertEqual(ItemFilter.segments(for: .simulators, items: items).last, .running)
        XCTAssertFalse(ItemFilter.segments(for: .simulators, items: [sim(b, booted: false)]).contains(.running))
        XCTAssertFalse(ItemFilter.segments(for: .caches, items: items).contains(.running))
        XCTAssertEqual(items.filter(ItemFilter.running.matches).map(\.id), [a])
        XCTAssertNotNil(CategoryCopy.runningBanner(.simulators, items: items))
        XCTAssertNil(CategoryCopy.runningBanner(.simulators, items: [sim(a, clients: ["Claude"])]))
    }
}
