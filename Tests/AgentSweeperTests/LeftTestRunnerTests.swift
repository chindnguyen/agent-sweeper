import XCTest

// SPEC §15.1 "Test runner left behind" and §15.5a: made-up processes, names and folders only.

private let uid: UInt32 = 501
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let gb: Int64 = 1_000_000_000
private let demo = "/Users/me/code/demo-app"

private func proc(_ pid: Int32, _ ppid: Int32, _ args: String, minutes: Double = 120, rss: Int64 = 1_000_000,
                  cwd: String? = demo, tty: String? = nil) -> RunningProcess {
    RunningProcess(pid: pid, ppid: ppid, pgid: pid, uid: uid, start: now.addingTimeInterval(-minutes * 60), stat: "S",
                   cpuTime: 1, rssBytes: rss, args: args, cwd: cwd, tty: tty)
}

private func snapshot(_ rows: [RunningProcess], ports: [Int32: [Int]] = [:]) -> ProcessSnapshot {
    ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: ports)
}

private func classify(_ snap: ProcessSnapshot) -> [RunningItem] {
    RunningClassifier.classify(snap, ledger: ActivityLedger().recording(snap),
                               context: RunningContext(selfPID: 99, agentFolders: ["/Users/me/code"], temporaryFolders: []))
}

final class LeftTestRunnerTests: XCTestCase {
    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = nil }

    func testWorkersOfAnEndedRunAreListedWithoutAnyCPU() throws {
        let items = classify(snapshot([
            proc(10, 1, "node (vitest 1)", rss: 4 * gb),
            proc(11, 1, "node (vitest 2)", rss: 3 * gb),
            proc(12, 11, "/bin/helper", rss: 1 * gb),
            proc(13, 1, "node /Users/me/code/demo-app/node_modules/jest-worker/build/workers/processChild.js"),
        ]))
        XCTAssertEqual(items.map(\.identity.pid), [10, 11, 13])
        XCTAssertTrue(items.allSatisfy { $0.safety == .review && $0.canStop && !$0.groupScope && $0.group == .task })
        XCTAssertEqual(items[0].title, "vitest")
        XCTAssertEqual(items[0].reason, .leftTestRunner(runner: "vitest", worker: true, age: 7200))
        XCTAssertEqual(items[0].reason.text, "Left over from a vitest run that has ended · started 2 h ago")
        XCTAssertEqual(items[1].rssBytes, 4 * gb, "with what it started")
        XCTAssertEqual(items[2].title, "jest-worker", "bundlers use it too")
    }

    func testARunWithoutItsAgentIsListedWithItsWorkersEachOnce() throws {
        let items = classify(snapshot([
            proc(20, 1, "/bin/zsh -c npx vitest run"),
            proc(21, 20, "npm exec vitest run"),
            proc(22, 21, "node (vitest)", rss: 1 * gb),
            proc(23, 22, "node (vitest 1)", rss: 4 * gb),
            proc(24, 22, "node (vitest 2)", rss: 4 * gb),
            proc(25, 22, "/usr/local/bin/esbuild --service", rss: 1 * gb),
        ]))
        XCTAssertEqual(items.map(\.identity.pid), [22, 23, 24])
        XCTAssertTrue(items.allSatisfy { $0.safety == .review })
        XCTAssertEqual(items[0].rssBytes, 2 * gb, "its workers have their own rows")
        XCTAssertEqual(items.reduce(0) { $0 + $1.rssBytes }, 10 * gb)
        XCTAssertTrue(items[1].reason.text.hasPrefix("vitest left running after its parent exited"), "the run may still be going")
        // A stop of the run leaves a stuck worker behind: still the same kind of reason for the re-check.
        let after = classify(snapshot([proc(23, 1, "node (vitest 1)", rss: 4 * gb)]))
        XCTAssertEqual(after.first?.reason.kind, items[1].reason.kind)
    }

    func testARunInProgressIsNotListed() {
        XCTAssertEqual(classify(snapshot([
            // Under a session that is still open.
            proc(30, 1, "claude", tty: "ttys001"),
            proc(31, 30, "/bin/zsh -c npx vitest run"),
            proc(32, 31, "node (vitest)"),
            proc(33, 32, "node (vitest 1)"),
        ])).filter { $0.group == .task }, [])
        XCTAssertEqual(classify(snapshot([
            proc(40, 1, "node (vitest)", minutes: 20),                    // may be a background run
            proc(41, 40, "node (vitest 1)", minutes: 20),
            proc(42, 1, "node (vitest 3)", minutes: 2),                   // may still be exiting
            proc(43, 1, "node (vitest 4)", tty: "ttys002"),               // in a terminal
            proc(44, 1, "node (vitest 5)", cwd: "/Users/me/elsewhere"),   // nowhere agents work
            proc(45, 1, "-zsh"), proc(46, 45, "node (vitest)"),           // the user's shell
        ])), [])
    }

    /// A left run whose tests started an agent: the run inside that agent's session is not a leftover.
    func testARunInsideASessionBelowALeftRunIsNotListed() {
        let snap = snapshot([
            proc(60, 1, "node (vitest)"), proc(61, 60, "node (vitest 1)"),
            proc(62, 61, "claude"), proc(63, 62, "/bin/zsh -c npx vitest"),
            proc(64, 63, "node (vitest)"), proc(65, 64, "node (vitest 1)", rss: 6 * gb),
        ])
        let items = classify(snap)
        let left = items.filter { if case .leftTestRunner = $0.reason { return true } else { return false } }
        XCTAssertEqual(left.map(\.identity.pid), [60, 61])
        XCTAssertEqual(left.reduce(0) { $0 + $1.rssBytes }, 2_000_000)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertEqual(HeavyMemory.find(snap, items: items, threshold: 5 * gb).map(\.agent), ["Claude Code"])
    }

    func testAListeningTestProcessIsNotADevServer() {
        let items = classify(snapshot([proc(50, 1, "node (vitest 1)")], ports: [50: [4000]]))
        XCTAssertEqual(items.map(\.group), [.task])
    }

    func testRecognizer() {
        func r(_ s: String) -> String? { RunningClassifier.testRunner(s).map { $0.name + ($0.worker ? " worker" : "") } }
        XCTAssertEqual(r("node (vitest)"), "vitest")
        XCTAssertEqual(r("node (vitest 12)"), "vitest worker")
        XCTAssertEqual(r("node /a/node_modules/.bin/../vitest/vitest.mjs run"), "vitest")
        XCTAssertEqual(r("node --max-old-space-size=8192 /a/node_modules/.bin/jest --ci"), "jest")
        XCTAssertEqual(r("node /a/node_modules/tinypool/dist/entry/process.js"), "vitest worker")
        XCTAssertEqual(r("python3 -m pytest tests"), "pytest")
        XCTAssertEqual(r("/a/.venv/bin/python /a/.venv/bin/pytest -x"), "pytest")
        XCTAssertEqual(r("node /a/node_modules/@playwright/test/cli.js test"), "playwright")
        XCTAssertNil(r("node /a/node_modules/.bin/playwright show-report"))
        XCTAssertNil(r("node server.js vitest"), "arguments do not count")
        XCTAssertNil(r("vim jest.config.js"))
        XCTAssertNil(r("node (demo)"))
        // As vitest 5 and Playwright 1.6x start their workers.
        XCTAssertEqual(r("node --experimental-import-meta-resolve --require /a/node_modules/vitest/suppress-warnings.cjs --conditions node "
            + "--conditions development /a/node_modules/vitest/dist/workers/forks.js"), "vitest worker")
        XCTAssertEqual(r("node /a/node_modules/playwright/lib/worker/workerProcessEntry.js"), "playwright worker")
        XCTAssertEqual(r("node -r ts-node/register /a/node_modules/.bin/mocha"), "mocha")
        XCTAssertEqual(r("node --import tsx /a/node_modules/.bin/ava"), "ava")
        XCTAssertNil(r("node -e run() /a/jest"))
        XCTAssertEqual(r("python3 -u -m pytest -x"), "pytest")
        XCTAssertNil(r("python3 -m http.server pytest"))
        XCTAssertEqual(r("python3 -W ignore -X dev -m pytest"), "pytest")
        XCTAssertEqual(r("node --env-file .env /a/node_modules/.bin/vitest"), "vitest")
        XCTAssertEqual(r("node /a/node_modules/jest-worker/build/workers/processChild.js"), "jest-worker worker")
        XCTAssertNil(r("node /a/node_modules/next/dist/compiled/jest-worker/processChild.js"), "a Next.js build")
    }

    func testRenamedNodeProcessKeepsOnlyItsName() {
        XCTAssertEqual(ProcessSnapshotParser.withoutLeftovers("node (vitest 1) EXAMPLE=value OTHER=x"), "node (vitest 1)")
        XCTAssertEqual(ProcessSnapshotParser.withoutLeftovers("node server.js (x) y"), "node server.js (x) y")
    }

    func testMemoryFootprintReplacesTheResidentSize() {
        struct Details: ProcessDetailsReading {
            func startTime(_ pid: Int32) -> Date? { nil }
            func workingDirectory(_ pid: Int32) -> String? { nil }
            func memoryFootprint(_ pid: Int32) -> Int64? { pid == 60 ? 4_000_000_000 : nil }
        }
        let ps = """
           60     1    60   501 Sun Dec 20 09:05:01 2026     S      0:12.34  40960 ??       node (vitest 1)
           61     1    61   501 Sun Dec 20 09:05:01 2026     S      0:12.34  40960 ??       node a.js
        """
        let runner = CannedRunner([ProcessSnapshotReader.psPath: ShellResult(out: ps, err: "", code: 0)])
        let snap = ProcessSnapshotReader(runner: runner, details: Details(), uid: 501).read()
        XCTAssertEqual(snap.processes[60]?.rssBytes, 4_000_000_000)
        XCTAssertEqual(snap.processes[61]?.rssBytes, 40_960 * 1024)
        XCTAssertGreaterThan(DarwinProcessDetails().memoryFootprint(getpid()) ?? 0, 1_000_000, "this test process")
    }

    func testOverviewShowsOneRowPerRunner() throws {
        let items = classify(snapshot((1...4).map { proc(Int32(70 + $0), 1, "node (vitest \($0))", rss: gb) }))
            .map { RunningScanner.item($0, repoRoot: { _ in nil }) }
        let o = RunningOverview.make(RunningState(items: items, problem: nil, docker: nil, at: now), now: now)
        XCTAssertEqual(o.rows.map(\.title), ["vitest · 4 left running"])
        XCTAssertEqual(o.rows.first?.bytes, 4 * gb)
    }
}

final class HeavyMemoryTests: XCTestCase {
    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = nil }

    func testThreshold() {
        XCTAssertEqual(HeavyMemory.threshold(physicalMemory: 8_000_000_000), 4 * gb)
        XCTAssertEqual(HeavyMemory.threshold(physicalMemory: 48_000_000_000), 12 * gb)
    }

    func testLeftBehindAndLiveGroups() {
        let snap = snapshot([
            proc(10, 1, "node (vitest 1)", rss: 4 * gb), proc(11, 1, "node (vitest 2)", rss: 4 * gb),
            proc(30, 1, "claude", rss: 20 * gb, tty: "ttys001"),
            proc(31, 30, "/bin/zsh -c make"), proc(32, 31, "/usr/bin/clang a.c", rss: 6 * gb),
            proc(33, 30, "npx docs-mcp", rss: 9 * gb),
        ])
        let found = HeavyMemory.find(snap, items: classify(snap), threshold: 5 * gb)
        XCTAssertEqual(found.map(\.program), ["vitest", "clang"])
        XCTAssertEqual(found.map(\.bytes), [8 * gb, 6 * gb + 1_000_000], "not the session itself, nor its MCP servers")
        XCTAssertEqual(found.map(\.agent), [nil, "Claude Code"])
        XCTAssertEqual(found[0].title, "vitest holds 8.0 GB of RAM")
        XCTAssertEqual(found[0].detail, "2 processes · demo-app. Left over from a run that has ended.")
        XCTAssertTrue(found[1].detail.contains("may still be working"))
        XCTAssertEqual(HeavyMemory.find(snap, items: classify(snap), threshold: 9 * gb), [])
    }

    func testAWholeRunLeftBehindMayStillBeWorking() throws {
        let snap = snapshot([proc(20, 1, "node /a/node_modules/.bin/jest"),
                             proc(21, 20, "node /a/node_modules/jest-worker/build/workers/processChild.js", rss: 6 * gb)])
        let g = try XCTUnwrap(HeavyMemory.find(snap, items: classify(snap), threshold: 5 * gb).first)
        XCTAssertEqual(g.program, "jest")
        XCTAssertTrue(g.detail.contains("may still be working"))
        // The run is stopped and its worker is not: the same group, so no second notification.
        let after = snapshot([proc(21, 1, "node /a/node_modules/jest-worker/build/workers/processChild.js", rss: 6 * gb)])
        let rest = try XCTUnwrap(HeavyMemory.find(after, items: classify(after), threshold: 5 * gb).first)
        XCTAssertEqual(rest.id, g.id)
        XCTAssertEqual(rest.program, "jest-worker")
        var gate = MemoryAlertGate()
        XCTAssertEqual(gate.due([g], enabled: true, now: now), [], "it waits, like a live session's commands")
        XCTAssertEqual(gate.due([g], enabled: true, now: now.addingTimeInterval(600)), [g])
        XCTAssertEqual(gate.due([rest], enabled: true, now: now.addingTimeInterval(610)), [])
    }

    func testAFailedReadIsNotAnEmptyOne() {
        var scanner = RunningScanner(snapshot: { snapshot([]) })
        XCTAssertNil(scanner.scan(now: now).heavy)
        scanner = RunningScanner(snapshot: { snapshot([proc(1, 0, "x")]) })
        XCTAssertEqual(scanner.scan(now: now).heavy, [])
    }

    func testGate() {
        let left = HeavyMemory(id: "tests:vitest", program: "vitest", processes: 2, bytes: gb, place: nil, agent: nil)
        var live = left; live.id = "session:1"; live.agent = "Claude Code"
        var g = MemoryAlertGate()
        XCTAssertEqual(g.due([left, live], enabled: true, now: now), [left], "a live session's commands wait")
        XCTAssertEqual(g.due([left, live], enabled: true, now: now.addingTimeInterval(300)), [])
        XCTAssertEqual(g.due([left, live], enabled: true, now: now.addingTimeInterval(600)), [live])
        XCTAssertEqual(g.due([left, live], enabled: true, now: now.addingTimeInterval(9000)), [], "once until it is gone")
        XCTAssertEqual(g.due([], enabled: true, now: now.addingTimeInterval(9100)), [])
        XCTAssertEqual(g.due([left], enabled: true, now: now.addingTimeInterval(9200)), [left])
        _ = g.due([], enabled: true, now: now.addingTimeInterval(9300))
        XCTAssertEqual(g.due([left], enabled: true, now: now.addingTimeInterval(9400)), [], "at most every 2 hours")
        var off = MemoryAlertGate()
        XCTAssertEqual(off.due([left], enabled: false, now: now), [])
        XCTAssertEqual(off.due([left], enabled: true, now: now.addingTimeInterval(60)), [left], "turned on later")
    }

    @MainActor func testControllerPostsAndOpensTheSessionsPage() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        let notifier = RecordingNotifier()
        let prod = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:])
        let c = MemoryAlertController(store: store, enabled: { true }, environment: prod, now: { now }, post: { notifier.post($0) })
        store.onRunningApplied = { c.readLanded() }
        var state = SampleScanProvider.sampleRunning(now: now)
        store.applyRunning(state)
        XCTAssertEqual(notifier.posted, [])
        state.heavy = [HeavyMemory(id: "tests:vitest", program: "vitest", processes: 2, bytes: 8 * gb, place: "demo-app", agent: nil)]
        store.applyRunning(state)
        store.applyRunning(state)
        XCTAssertEqual(notifier.posted.map(\.kind), [.memoryHeavy])
        XCTAssertEqual(notifier.posted.first?.info["page"], "sessions")
    }
}
