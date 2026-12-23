import XCTest

final class CLITests: XCTestCase {
    private var env: TestEnv!
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        env = try TestEnv()
        suite = "AgentSweeperTests.cli." + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        L10n.override = .en
    }

    override func tearDown() {
        L10n.override = nil
        defaults.removePersistentDomain(forName: suite)
        env.cleanup()
    }

    private struct StubScanner: Scanner {
        var category: Category
        var report: ScanReport
        func scan(_ ctx: ScanContext) async -> [CleanItem] { report.items }
        func scanReport(_ ctx: ScanContext) async -> ScanReport { report }
        func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult { .current(item) }
    }

    private struct StuckScanner: Scanner {
        let category = Category.simulators
        let until: DispatchSemaphore
        func scan(_ ctx: ScanContext) async -> [CleanItem] { await offMain { until.wait(); return [] } }
        func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult { .gone }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var sizes: [String: Int64] = [:]
        func add(_ id: String, _ b: Int64) { lock.lock(); sizes[id] = b; lock.unlock() }
        var all: [String: Int64] { lock.lock(); defer { lock.unlock() }; return sizes }
    }

    private var context: @Sendable () -> ScanContext {
        let home = env.home
        return { ScanContext(home: home, projectFolders: []) }
    }

    /// A dev app working in the fake HOME, its data folder in the sandbox too.
    private func run(_ args: [String], hasBundle: Bool = true) -> (code: Int32, out: String, err: String) {
        var out = "", err = ""
        let app = AppEnvironment(bundleID: "app.chind.AgentSweeper.dev", info: [:],
                                 environment: [AppEnvironment.homeKey: env.home], realHome: env.base + "/real",
                                 applicationSupport: URL(fileURLWithPath: env.base + "/support"))
        let cli = CLI(environment: app, settings: AppSettings(defaults: defaults), hasBundle: hasBundle, version: "9.9.9",
                      runningApps: FakeRunningApps(), out: { out += $0 + "\n" }, err: { err += $0 + "\n" })
        return (cli.run(args), out, err)
    }

    private func object(_ s: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])
    }

    private func item(_ path: String, _ safety: Safety, _ bytes: Int64?, category: Category = .caches) -> CleanItem {
        CleanItem(id: path, category: category, title: (path as NSString).lastPathComponent, path: path, safety: safety,
                  reason: "because", bytes: bytes, lastUsed: nil, action: safety == .keep ? nil : .delete([path]))
    }

    // MARK: Parsing

    func testParsesCommandsAndOptions() throws {
        XCTAssertEqual(try CLIParser.parse([]), .help)
        XCTAssertEqual(try CLIParser.parse(["scan", "--help"]), .help)
        XCTAssertEqual(try CLIParser.parse(["--version"]), .version)
        XCTAssertEqual(try CLIParser.parse(["scan"]), .scan(.init()))
        XCTAssertEqual(try CLIParser.parse(["scan", "caches", "--json", "agent-data", "caches", "--all", "--no-sizes"]),
                       .scan(.init(categories: [.caches, .agentData], all: true, sizes: false, json: true)))
        XCTAssertEqual(try CLIParser.parse(["history", "--all", "--json"]), .history(.init(all: true, json: true)))
        XCTAssertEqual(try CLIParser.parse(["clean"]), .clean(.init()))
        XCTAssertEqual(try CLIParser.parse(["clean", "worktrees", "--yes", "7f3a", "--json"]),
                       .clean(.init(categories: [.worktrees], yes: true, code: "7f3a", json: true)))
    }

    func testAnythingUnknownIsAUsageError() {
        for bad in [["clean", "--force"], ["clean", "7f3a"], ["clean", "--yes", "7f3a", "7f3b"], ["clean", "--folder", "/x"], ["clear"], ["scan", "--jsn"], ["scan", "cache"], ["scan", "processes"],
                    ["history", "caches"], ["--scan-json"], ["--yes"], ["--version", "x"]] {
            XCTAssertThrowsError(try CLIParser.parse(bad), "\(bad)") {
                XCTAssertEqual(($0 as? CLIError)?.exit, .usage, "\(bad)")
            }
        }
    }

    func testOnlyTheWrappersMarkerStartsTheCommand() {
        XCTAssertNil(CLI.arguments(["bin"]))
        XCTAssertNil(CLI.arguments(["bin", "-NSDocumentRevisionsDebugMode", "YES"]))
        XCTAssertNil(CLI.arguments(["bin", "--scan-json", "--cli"]))
        XCTAssertEqual(CLI.arguments(["bin", "--cli"]), [])
        XCTAssertEqual(CLI.arguments(["bin", "--cli", "scan", "--json"]), ["scan", "--json"])
    }

    // MARK: Running

    func testErrorsGoToStderrOrToJSON() throws {
        var r = run(["scan", "nope"])
        XCTAssertEqual(r.code, 2)
        XCTAssertEqual(r.out, "")
        XCTAssertTrue(r.err.contains("unknown category: nope"), r.err)

        r = run(["scan", "nope", "--json"])
        XCTAssertEqual(r.code, 2)
        XCTAssertEqual(r.err, "")
        XCTAssertEqual((try object(r.out)["error"] as? [String: Any])?["code"] as? String, "usage")

        XCTAssertEqual(run(["scan"], hasBundle: false).code, 1)
        XCTAssertTrue(run(["--version"]).out.contains("9.9.9"))
    }

    /// The skill names only commands and options that exist, and follows the SKILL.md format.
    func testSkillMatchesTheCommand() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("cli/SKILL.md"), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("---\nname: agent-sweeper\ndescription: "))
        let description = try XCTUnwrap(text.components(separatedBy: "\n").first { $0.hasPrefix("description: ") })
        XCTAssertLessThanOrEqual(description.count - "description: ".count, 1024)
        let commands = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("agent-sweeper ") }
        XCTAssertGreaterThanOrEqual(commands.count, 3)
        for c in commands {
            let args = c.replacingOccurrences(of: "<code>", with: "7f3a").split(separator: " ").dropFirst().map(String.init)
            XCTAssertNoThrow(try CLIParser.parse(args), c)
        }
        XCTAssertEqual(try CLIParser.parse(["skill"]), .skill)
        XCTAssertThrowsError(try CLIParser.parse(["skill", "install"]))
    }

    func testCategoryTurnedOffIsRefused() {
        XCTAssertEqual(run(["scan", "installers"]).code, 3, "Your files are off by default")
        defaults.set(["caches"], forKey: SettingsKey.enabledCategories)
        XCTAssertEqual(run(["scan", "build"]).code, 3)
    }

    func testScanReadsTheHomeAndChangesNothingInIt() throws {
        let cache = try env.write(env.home + "/.npm/_cacache/content", String(repeating: "x", count: 50_000))
        let before = try FileManager.default.subpathsOfDirectory(atPath: env.home).sorted()
        let r = run(["scan", "caches", "--all", "--json"])
        XCTAssertEqual(r.code, 0, r.err)
        let o = try object(r.out)
        XCTAssertEqual(o["schemaVersion"] as? Int, 1)
        XCTAssertEqual(o["command"] as? String, "scan")
        XCTAssertEqual(o["sizes"] as? String, "complete")
        XCTAssertEqual(o["devBuild"] as? Bool, true)
        let npm = try XCTUnwrap((o["items"] as? [[String: Any]])?.first { ($0["path"] as? String)?.hasSuffix("_cacache") == true })
        XCTAssertEqual(npm["category"] as? String, "caches")
        XCTAssertGreaterThan(npm["bytes"] as? Int ?? 0, 40_000)
        XCTAssertTrue(FS.exists(cache))
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: env.home).sorted(), before)
    }

    func testWorktreesWithoutAProjectFolderSaySo() throws {
        let r = run(["scan", "worktrees"])
        XCTAssertEqual(r.code, 0)
        XCTAssertTrue(r.out.contains("No project folder is set"), r.out)
    }

    func testHistory() throws {
        XCTAssertTrue(run(["history"]).out.contains("No cleanups yet"))
        let store = HistoryStore(directory: URL(fileURLWithPath: env.base + "/support/app.chind.AgentSweeper.dev"))
        for n in 1...25 {
            XCTAssertTrue(store.append(HistoryEntry(date: Date(timeIntervalSince1970: Double(n) * 60), category: .agentData, path: "/x/\(n)",
                                                    action: .delete, bytes: 1_000_000, result: .done, reason: "r", trigger: .manual)))
        }
        let o = try object(run(["history", "--json"]).out)
        let entries = try XCTUnwrap(o["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 20)
        XCTAssertEqual(entries.first?["path"] as? String, "/x/25", "newest first")
        XCTAssertEqual(entries.first?["category"] as? String, "agent-data")
        XCTAssertEqual(o["totalEntries"] as? Int, 25)
        XCTAssertEqual(o["truncated"] as? Bool, true)
        XCTAssertTrue(run(["history", "--all"]).out.contains("/x/1 "))
    }

    // MARK: Output

    func testShortListHoldsTheLargestThatCanBeCleaned() {
        var items = (1...30).map { item("/c/\($0)", .safe, Int64($0) * 1_000_000) }
        items.append(item("/c/kept", .keep, 900_000_000))
        items.append(item("/c/look", .review, nil))
        let r = CLIScanResult(items: items)
        let short = CLIScanOutput(r, categories: [.caches], all: false, now: Date(), devBuild: false)
        XCTAssertEqual(short.items.count, 20)
        XCTAssertEqual(short.items.first?.path, "/c/30")
        XCTAssertFalse(short.items.contains { $0.tier == .keep })
        XCTAssertTrue(short.truncated)
        XCTAssertEqual(short.totalItems, 32)
        XCTAssertEqual(short.summary.first?.safe, 30)
        XCTAssertEqual(short.summary.first?.keep, 1)
        XCTAssertEqual(short.summary.first?.safeBytes, 465_000_000)
        XCTAssertNil(short.devBuild)

        let all = CLIScanOutput(r, categories: [.caches], all: true, now: Date(), devBuild: false)
        XCTAssertEqual(all.items.count, 32)
        XCTAssertFalse(all.truncated)
        XCTAssertEqual(all.items.last?.path, "/c/look", "an unknown size comes last")
    }

    func testTextStripsControlAndDirectionCharacters() {
        XCTAssertEqual(CLIText.clean("a\u{1B}[2Jb\n\u{202E}c\u{2028}é"), "a[2Jbcé")
        let r = CLIScanResult(items: [item("/h/evil\u{1B}[31m\nTOTAL", .safe, 5_000_000)])
        let text = CLIText.scan(CLIScanOutput(r, categories: [.caches], all: true, now: Date(), devBuild: false), home: "/h")
        XCTAssertFalse(text.contains("\u{1B}"))
        XCTAssertTrue(text.contains("~/evil[31mTOTAL"), text)
        XCTAssertTrue(text.contains("5 MB"), text)
    }

    func testProblemsAreReported() {
        let engine = ScanEngine(scanners: [
            StubScanner(category: .simulators, report: ScanReport(items: [], problem: "simctl failed")),
            StubScanner(category: .caches, report: ScanReport(items: [item("/c/a", .safe, 3)])),
        ])
        let r = CLIScanner.collect(context, engine: engine, deadline: nil)
        XCTAssertEqual(r.items.map(\.path), ["/c/a"])
        XCTAssertEqual(r.sizes, .complete)
        let o = CLIScanOutput(r, categories: [.simulators, .caches], all: true, now: Date(), devBuild: false)
        XCTAssertEqual(o.problems, ["simulators": "simctl failed"])
    }

    /// A category that never answers must not cost the others.
    func testOutOfTimeKeepsWhatArrivedAndNamesWhatDidNot() throws {
        let stuck = DispatchSemaphore(value: 0)
        defer { stuck.signal() }
        let engine = ScanEngine(scanners: [
            StubScanner(category: .caches, report: ScanReport(items: [item("/c/a", .safe, 3)])),
            StuckScanner(until: stuck),
        ])
        let r = CLIScanner.collect(context, engine: engine, deadline: Date().addingTimeInterval(3))
        XCTAssertEqual(r.items.map(\.path), ["/c/a"])
        XCTAssertEqual(r.sizes, .partial)
        XCTAssertNotNil(r.problems[.simulators])
        XCTAssertNil(r.problems[.caches])
        let o = CLIScanOutput(r, categories: [.simulators, .caches], all: true, now: Date(), devBuild: false)
        let text = CLIText.scan(o, home: env.home)
        XCTAssertTrue(text.contains("Run the command again"), text)
        XCTAssertTrue(text.contains("Incomplete: simulators"), text)
    }

    func testWithoutSizesNothingIsCountedAsZero() throws {
        try env.write(env.home + "/.npm/_cacache/content")
        let o = try object(run(["scan", "caches", "--no-sizes", "--json"]).out)
        XCTAssertEqual(o["sizes"] as? String, "none")
        let caches = try XCTUnwrap((o["summary"] as? [[String: Any]])?.first)
        XCTAssertEqual(caches["count"] as? Int, (o["totalItems"] as? Int))
        XCTAssertNil(caches["bytes"])
        XCTAssertNil(caches["safeBytes"])
        let text = run(["scan", "caches", "--no-sizes"]).out
        XCTAssertFalse(text.contains("0 MB"), text)
        XCTAssertFalse(text.contains("LARGEST"), text)
        XCTAssertFalse(text.contains("again"), text)
    }

    func testEachSizeIsReportedAsSoonAsItIsKnown() async throws {
        let folder = try env.mkdir(env.home + "/walked")
        try env.write(folder + "/f", String(repeating: "x", count: 50_000))
        var engine = ScanEngine(scanners: [])
        let seen = Seen()
        engine.onSize = { seen.add($0, $1) }
        let sizes = await engine.measure([item(folder, .safe, nil)])
        XCTAssertGreaterThan(sizes[folder] ?? 0, 40_000)
        XCTAssertEqual(seen.all, sizes)
    }

    func testScanJSONWithoutSizesMeasuresNothing() throws {
        let folder = try env.mkdir(env.home + "/walked")
        try env.write(folder + "/f", String(repeating: "x", count: 50_000))
        func scan(sizes: Bool) -> (item: ScanJSON.Output.Item?, measured: [String: Int64]) {
            var engine = ScanEngine(scanners: [StubScanner(category: .caches, report: ScanReport(items: [item(folder, .safe, nil)]))])
            let seen = Seen()
            engine.onSize = { seen.add($0, $1) }
            let o = ScanJSON.scan(context(), engine: engine, sizes: sizes, foldersSource: "test", suggestions: nil)
            return (o.items.first, seen.all)
        }
        let with = scan(sizes: true), without = scan(sizes: false)
        XCTAssertEqual(with.item?.bytes, with.measured[folder])
        XCTAssertNotNil(with.item?.bytes)
        XCTAssertEqual(without.item?.path, folder, "the item is still listed")
        XCTAssertNil(without.item?.bytes)
        XCTAssertEqual(without.measured, [:], "no folder is walked")
    }

    func testAMissingProjectFolderIsNamed() throws {
        let gone = env.home + "/unplugged"
        defaults.set(try JSONEncoder().encode([ProjectFolder(path: gone, source: .manual)]), forKey: SettingsKey.projectFolders)
        let out = run(["scan", "worktrees"]).out
        XCTAssertTrue(out.contains("Not available right now: " + gone), out)
        XCTAssertFalse(out.contains("No project folder is set"), out)
    }

    // MARK: Wrapper

    func testWrapperFindsTheAppThroughLinks() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let contents = env.base + "/My App.app/Contents"
        try env.write(contents + "/Info.plist", """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>My App</string></dict></plist>
        """)
        let binary = try env.write(contents + "/MacOS/My App", "#!/bin/sh\necho \"$0\"\nfor a in \"$@\"; do echo \"[$a]\"; done\nexit 7\n")
        let wrapper = contents + "/Resources/agent-sweeper"
        try env.mkdir(contents + "/Resources")
        let fm = FileManager.default
        try fm.copyItem(atPath: root.path + "/cli/agent-sweeper", toPath: wrapper)
        XCTAssertTrue(fm.isExecutableFile(atPath: wrapper), "the script keeps its executable bit")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)

        try env.mkdir(env.base + "/bin")
        try fm.createSymbolicLink(atPath: env.base + "/bin/one", withDestinationPath: "../My App.app/Contents/Resources/agent-sweeper")
        try fm.createSymbolicLink(atPath: env.base + "/bin/two", withDestinationPath: env.base + "/bin/one")
        // The folder itself reached through a link (its `..` is not the app).
        try fm.createSymbolicLink(atPath: env.base + "/tools", withDestinationPath: contents + "/Resources")
        for path in [wrapper, env.base + "/bin/one", env.base + "/bin/two", env.base + "/tools/agent-sweeper"] {
            let r = ProcessRunner().run(path, ["scan", "a b", "*"], environment: [:])
            XCTAssertEqual(r.code, 7, "the app's exit code is passed on")
            XCTAssertEqual(r.out, "\(binary)\n[--cli]\n[scan]\n[a b]\n[*]", path)
        }

        let copy = env.base + "/bin/copy"
        try fm.copyItem(atPath: wrapper, toPath: copy)
        XCTAssertEqual(ProcessRunner().run(copy, [], environment: [:]).code, 1, "a copy outside the app refuses")
    }
}
