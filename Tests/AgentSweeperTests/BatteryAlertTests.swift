import XCTest

// SPEC §15.5: battery mode on made-up rows. Nothing reads the machine's processes or power source,
// and nothing is stopped.
@MainActor
final class BatteryAlertTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let mb: Int64 = 1_000_000
    let prod = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:])

    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = nil }

    private var state: RunningState { SampleScanProvider.sampleRunning(now: now) }

    func testFindingsCountWhatCanBeStoppedOnce() {
        let f = BatteryFindings.make(state, unheldSimulators: 2, now: now)
        XCTAssertEqual(f.simulators, 2)
        XCTAssertEqual(f.stacks, 1)
        XCTAssertEqual(f.sessions, 3, "the kept session is left out")
        XCTAssertEqual(f.devServers, 2, "the dev server a listed session started is inside it")
        XCTAssertEqual(f.mcpServers, 2)
        XCTAssertEqual(f.spinning, 0)
        XCTAssertEqual(f.tasks, 0, "the task in a listed session stops with it")
        XCTAssertEqual(f.ramBytes, 1_592 * mb)
        XCTAssertEqual(f.blocker, "Claude has kept the Mac awake for 22 h")
        XCTAssertTrue(f.worthNotifying)
        let n = AppNotification.battery(f, environment: prod)
        XCTAssertEqual(n.kind, .batteryRunning)
        XCTAssertEqual(n.title, "Still running on battery")
        XCTAssertEqual(n.body, "On battery: 2 simulators, 1 Docker stack, 2 dev servers, 3 agent sessions and 2 MCP servers still running. "
                       + "Processes that can be stopped hold \(Fmt.bytes(1_592 * mb)) of RAM. Claude has kept the Mac awake for 22 h.")
        XCTAssertEqual(n.actions.map(\.id), [.reviewRunning])
        XCTAssertEqual(n.info["page"], "sessions")
        XCTAssertEqual(AppNotification.actions(for: .batteryRunning).map(\.id), [.reviewRunning])
    }

    func testDockerIsNotAskedAndAnOldAnswerDoesNotCount() {
        let f = BatteryFindings.make(state, unheldSimulators: 0, now: now.addingTimeInterval(2 * 3600))
        XCTAssertEqual(f.stacks, 0)
        var noDocker = state
        noDocker.dockerAt = nil
        XCTAssertEqual(BatteryFindings.make(noDocker, unheldSimulators: 0, now: now).stacks, 0)
    }

    func testSmallThingsAloneAreNotWorthANotice() {
        var small = state
        small.items = small.items.filter { $0.title == "python3 -m http.server" }
        XCTAssertEqual(small.items.count, 1)
        let f = BatteryFindings.make(small, unheldSimulators: 0, now: now)
        XCTAssertEqual(f.devServers, 1)
        XCTAssertFalse(f.worthNotifying, "14 MB and no spinning task, stack, simulator or long sleep blocker")
        XCTAssertEqual(f.page, .dev)
        small.items[0].process?.reason = .spinning(duration: 900)
        let spinning = BatteryFindings.make(small, unheldSimulators: 0, now: now)
        XCTAssertEqual(spinning.spinning, 1)
        XCTAssertTrue(spinning.worthNotifying)
        XCTAssertTrue(BatteryFindings.make(RunningState(items: [], problem: nil, docker: nil, at: now), unheldSimulators: 1, now: now).worthNotifying)
        XCTAssertEqual(BatteryFindings.list(["a"]), "a")
        XCTAssertEqual(BatteryFindings.list(["a", "b"]), "a and b")
    }

    func testATaskAloneIsNamedAndTheNoticeOpensWhatHoldsMost() {
        var stuck = state
        stuck.items = stuck.items.filter { $0.title == "less" }
        stuck.items[0].process?.sessionID = nil   // its session is gone
        stuck.items[0].process?.rssBytes = 1_200 * mb
        let f = BatteryFindings.make(stuck, unheldSimulators: 0, now: now)
        XCTAssertEqual(f.tasks, 1)
        XCTAssertTrue(f.worthNotifying)
        XCTAssertEqual(AppNotification.battery(f, environment: prod).body,
                       "On battery: 1 agent task still running. Processes that can be stopped hold \(Fmt.bytes(1_200 * mb)) of RAM.")
        XCTAssertEqual(f.page, .sessions)

        XCTAssertEqual(BatteryFindings(stacks: 1, mcpServers: 3, blocker: "x").page, .mcp)
        XCTAssertEqual(BatteryFindings(stacks: 2, devServers: 1).page, .docker)
        XCTAssertEqual(BatteryFindings(devServers: 1, sessions: 1).page, .sessions, "a tie opens the first page")
        let sims = BatteryFindings(simulators: 1)
        XCTAssertNil(sims.page)
        XCTAssertEqual(AppNotification.battery(sims, environment: prod).info, ["category": "simulators"])
        let blocker = BatteryFindings(blocker: "Claude has kept the Mac awake for 3 h")
        XCTAssertEqual(AppNotification.battery(blocker, environment: prod).info, [:], "opens the Overview")
        XCTAssertEqual(AppNotification.battery(blocker, environment: prod).body,
                       "On battery: something agents left running is still going. Claude has kept the Mac awake for 3 h.")
    }

    func testAtMostOnePerUnplugAndPerTwoHoursNothingOnPower() {
        var g = BatteryAlertGate()
        XCTAssertFalse(g.mayPost(now: now), "on power")
        XCTAssertTrue(g.powerChanged(onBattery: true))
        XCTAssertFalse(g.powerChanged(onBattery: true), "still on battery: not a new unplug")
        XCTAssertTrue(g.mayPost(now: now))
        g.didPost(now: now)
        XCTAssertFalse(g.mayPost(now: now.addingTimeInterval(3 * 3600)), "once per unplug")
        g.powerChanged(onBattery: false)
        g.powerChanged(onBattery: true)
        XCTAssertFalse(g.mayPost(now: now.addingTimeInterval(3_600)), "a new unplug within 2 hours")
        XCTAssertTrue(g.mayPost(now: now.addingTimeInterval(2 * 3_600)))
        XCTAssertTrue(BatteryAlertGate(lastPost: now.addingTimeInterval(86_400)).mayPost(now: now) == false,
                      "on power nothing posts")
        var ahead = BatteryAlertGate(lastPost: now.addingTimeInterval(86_400))
        ahead.start(onBattery: true)
        XCTAssertTrue(ahead.mayPost(now: now), "a post dated in the future (clock was ahead) does not block")
    }

    func testControllerPostsOnceAfterTheReadLands() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        let notifier = RecordingNotifier()
        var enabled = true
        let c = BatteryController(store: store, enabled: { enabled }, recheckMinutes: { 30 }, environment: prod,
                                  now: { self.now }, post: { notifier.post($0) })
        store.onRunningApplied = { c.readLanded() }
        defer { c.powerChanged(onBattery: false) }   // stops the recheck timer

        c.powerChanged(onBattery: false)
        XCTAssertFalse(c.isWaitingForRead, "nothing on power")
        c.powerChanged(onBattery: true)
        XCTAssertTrue(c.isWaitingForRead, "unplugging reads what runs")
        store.applyRunning(state)
        XCTAssertEqual(notifier.posted.map(\.kind), [.batteryRunning])

        c.check()
        XCTAssertFalse(c.isWaitingForRead, "already posted for this unplug")
        store.applyRunning(state)
        XCTAssertEqual(notifier.posted.count, 1)

        c.powerChanged(onBattery: false)
        enabled = false
        c.powerChanged(onBattery: true)
        XCTAssertFalse(c.isWaitingForRead, "battery alerts off")
    }

    func testLaunchingOnBatteryIsNotAnUnplugAndTheLimitOutlivesARelaunch() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        let notifier = RecordingNotifier()
        var saved: Date?
        let c = BatteryController(store: store, enabled: { true }, recheckMinutes: { 30 }, environment: prod,
                                  now: { self.now }, lastPost: now.addingTimeInterval(-3_600), lastPostChanged: { saved = $0 },
                                  post: { notifier.post($0) })
        store.onRunningApplied = { c.readLanded() }
        defer { c.powerChanged(onBattery: false) }

        c.powerChanged(onBattery: true)
        XCTAssertFalse(c.isWaitingForRead, "the app started on battery: only the rechecks read")
        XCTAssertTrue(c.gate.onBattery)
        c.check()
        XCTAssertFalse(c.isWaitingForRead, "a notice was posted an hour ago, before the relaunch")

        let fresh = BatteryController(store: store, enabled: { true }, recheckMinutes: { 30 }, environment: prod,
                                      now: { self.now }, lastPostChanged: { saved = $0 }, post: { notifier.post($0) })
        store.onRunningApplied = { fresh.readLanded() }
        defer { fresh.powerChanged(onBattery: false) }
        fresh.powerChanged(onBattery: true)
        fresh.check()
        XCTAssertTrue(fresh.isWaitingForRead)
        store.applyRunning(state)
        XCTAssertEqual(notifier.posted.count, 1)
        XCTAssertEqual(saved, now, "kept for the next launch")
    }

    func testADroppedReadDoesNotLeaveTheNoticeWaiting() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        let c = BatteryController(store: store, enabled: { true }, recheckMinutes: { 30 }, environment: prod,
                                  now: { self.now }, post: { _ in })
        store.onRunningApplied = { c.readLanded() }
        defer { c.powerChanged(onBattery: false) }
        c.powerChanged(onBattery: false)
        c.powerChanged(onBattery: true)
        XCTAssertTrue(c.isWaitingForRead)
        store.applyRunning(nil)
        XCTAssertFalse(c.isWaitingForRead)
    }
}
