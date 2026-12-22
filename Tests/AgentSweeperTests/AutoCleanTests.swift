import XCTest

/// SPEC §9: schedule, conditions, 60-second notice, item selection, dev build.
/// Nothing here touches the disk: scans and the Executor are fakes.
@MainActor
final class AutoCleanTests: XCTestCase {
    override func tearDown() { L10n.override = nil }

    // MARK: Helpers

    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// 2026-12-18 is a Friday.
    private func date(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        return f.date(from: s)!
    }

    private var scheduler: AutoCleanScheduler { AutoCleanScheduler(calendar: cal) }
    private let prod = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:])
    private let dev = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [:], environment: [:])
    private let gb: Int64 = 1_000_000_000

    private func item(_ id: String, _ c: Category = .caches, _ safety: Safety = .safe,
                      action: CleanAction? = nil, bytes: Int64 = 1_000_000_000) -> CleanItem {
        CleanItem(id: id, category: c, title: id, path: "/home/" + id, repoPath: nil, safety: safety, reason: "",
                  bytes: bytes, lastUsed: nil, action: action ?? .delete(["/home/" + id]))
    }

    // MARK: Schedule parsing

    func testScheduleParsing() {
        let sun = CleanScheduleSpec("weekly:sun@02:00")
        XCTAssertEqual(sun?.rule, .weekly(weekday: 1))
        XCTAssertEqual(sun?.hour, 2)
        XCTAssertEqual(sun?.minute, 0)
        XCTAssertEqual(CleanScheduleSpec("daily@02:00")?.rule, .daily)
        XCTAssertEqual(CleanScheduleSpec("weekly:sat@23:59")?.rule, .weekly(weekday: 7))
        for bad in ["", "daily", "weekly:xyz@02:00", "daily@25:00", "hourly@02:00", "daily@2"] {
            XCTAssertNil(CleanScheduleSpec(bad), bad)
        }
        let spec = CleanScheduleSpec("weekly:sun@02:00")!
        XCTAssertEqual(spec.nextSlot(after: date("2026-12-18T09:48:00Z"), calendar: cal), date("2026-12-20T02:00:00Z"))
        XCTAssertEqual(spec.previousSlot(atOrBefore: date("2026-12-18T09:48:00Z"), calendar: cal), date("2026-12-13T02:00:00Z"))
        XCTAssertEqual(spec.previousSlot(atOrBefore: date("2026-12-20T02:00:00Z"), calendar: cal), date("2026-12-20T02:00:00Z"))
    }

    // MARK: Scheduler (fake clock)

    func testScheduleFiresAtTheSlotOnce() {
        let cfg = AutoCleanConfig(enabled: true, scheduleRaw: "daily@02:00")
        var st = AutoCleanState()
        // Turned on in the afternoon: today's 02:00 is already past and must not fire.
        XCTAssertNil(scheduler.evaluate(cfg, state: &st, now: date("2026-12-18T15:00:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil))
        XCTAssertNil(scheduler.evaluate(cfg, state: &st, now: date("2026-12-19T01:59:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil))
        let now = date("2026-12-19T02:00:30Z")
        XCTAssertEqual(scheduler.evaluate(cfg, state: &st, now: now, allowed: true, freeBytes: nil, reclaimableBytes: nil),
                       .schedule(date("2026-12-19T02:00:00Z")))
        st.markAttempt(now)
        XCTAssertNil(scheduler.evaluate(cfg, state: &st, now: date("2026-12-19T02:15:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil),
                     "a slot fires once")
        XCTAssertEqual(scheduler.nextScheduledDate(cfg, after: now, allowed: true), date("2026-12-20T02:00:00Z"))
    }

    func testSlotMissedWhileAsleepFiresOnceOnWake() {
        let cfg = AutoCleanConfig(enabled: true, scheduleRaw: "weekly:sun@02:00")
        var st = AutoCleanState()
        _ = scheduler.evaluate(cfg, state: &st, now: date("2026-12-18T09:00:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil)
        // Asleep Saturday night → Monday morning: Sunday 02:00 was missed.
        let wake = date("2026-12-21T08:30:00Z")
        XCTAssertEqual(scheduler.evaluate(cfg, state: &st, now: wake, allowed: true, freeBytes: nil, reclaimableBytes: nil),
                       .schedule(date("2026-12-20T02:00:00Z")))
        st.markAttempt(wake)
        XCTAssertNil(scheduler.evaluate(cfg, state: &st, now: wake.addingTimeInterval(900), allowed: true, freeBytes: nil, reclaimableBytes: nil))
    }

    func testChangingTheScheduleNeverFiresAPastSlot() {
        var cfg = AutoCleanConfig(enabled: true, scheduleRaw: "weekly:sun@02:00")
        var st = AutoCleanState()
        _ = scheduler.evaluate(cfg, state: &st, now: date("2026-12-18T09:00:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil)
        // Friday 10:00 the user switches to daily 02:00: today's 02:00 is past, nothing fires.
        cfg.scheduleRaw = "daily@02:00"
        XCTAssertNil(scheduler.evaluate(cfg, state: &st, now: date("2026-12-18T10:00:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil))
        XCTAssertEqual(scheduler.evaluate(cfg, state: &st, now: date("2026-12-19T02:01:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil),
                       .schedule(date("2026-12-19T02:00:00Z")))
        // Turned off then on again later: the slot passed meanwhile does not fire.
        var off = cfg; off.enabled = false
        var st2 = st
        _ = scheduler.evaluate(off, state: &st2, now: date("2026-12-19T01:00:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil)
        XCTAssertNil(scheduler.evaluate(cfg, state: &st2, now: date("2026-12-19T09:00:00Z"), allowed: true, freeBytes: nil, reclaimableBytes: nil))
        // No schedule: nothing scheduled.
        cfg.scheduleRaw = nil
        XCTAssertNil(scheduler.nextScheduledDate(cfg, after: Date(), allowed: true))
    }

    func testConditionsAndCooldown() {
        let cfg = AutoCleanConfig(enabled: true, freeBelowGB: 30, reclaimAboveGB: 10)
        var st = AutoCleanState()
        let t0 = date("2026-12-18T09:00:00Z")
        XCTAssertNil(scheduler.evaluate(cfg, state: &st, now: t0, allowed: true, freeBytes: 31 * gb, reclaimableBytes: 9 * gb))
        XCTAssertEqual(scheduler.evaluate(cfg, state: &st, now: t0, allowed: true, freeBytes: 20 * gb, reclaimableBytes: nil),
                       .lowSpace(freeBytes: 20 * gb))
        XCTAssertEqual(scheduler.evaluate(cfg, state: &st, now: t0, allowed: true, freeBytes: 40 * gb, reclaimableBytes: 11 * gb),
                       .reclaimable(bytes: 11 * gb))
        st.markAttempt(t0)   // ran (or the user cancelled)
        XCTAssertNil(scheduler.evaluate(cfg, state: &st, now: t0.addingTimeInterval(15 * 60), allowed: true, freeBytes: 20 * gb, reclaimableBytes: nil),
                     "no new prompt 15 minutes later")
        XCTAssertNotNil(scheduler.evaluate(cfg, state: &st, now: t0.addingTimeInterval(6 * 3600 + 1), allowed: true, freeBytes: 20 * gb, reclaimableBytes: nil))
        // Conditions off → never.
        let none = AutoCleanConfig(enabled: true)
        XCTAssertNil(scheduler.evaluate(none, state: &st, now: t0.addingTimeInterval(9 * 3600), allowed: true, freeBytes: 1, reclaimableBytes: 999 * gb))
        // Auto clean off → never.
        let off = AutoCleanConfig(enabled: false, freeBelowGB: 30)
        XCTAssertNil(scheduler.evaluate(off, state: &st, now: t0.addingTimeInterval(9 * 3600), allowed: true, freeBytes: 1, reclaimableBytes: nil))
    }

    // MARK: Selection

    func testSelectorOnlySafeDeletesOfEnabledCategories() {
        let udid = "11111111-2222-3333-4444-555555555555"
        var booted = item(udid, .simulators, .keep, action: .simctlShutdown(udid: udid))
        booted.simulator = SimulatorUsage(booted: true)
        let items = [
            item("npm"),                                                                   // ✓
            item("derived", .build),                                                       // ✓
            item("npx-review", .caches, .review),                                          // review
            item("claude-cache", .caches, .keep),                                          // keep
            item("session", .sessions),                                                    // never
            item("agent", .agentData),                                                     // never
            item("trash", .caches, action: .trash(["/home/trash"])),                       // not delete
            item("wt", .worktrees, action: .gitWorktreeRemove(repo: "/r", path: "/r/wt", branch: "b")),
            item("prune", .worktrees, action: .gitWorktreePrune(repo: "/r", path: "/r/gone")),
            item(udid, .simulators, action: .simctlDelete(udid: udid)),
            booted,
            booted.shutdownRequest()!,
        ]
        let base = AutoCleanSelector.select(items, categories: [.caches, .build, .sessions, .agentData]).map(\.id)
        XCTAssertEqual(base, ["npm", "derived"], "sessions/agent data are refused even if stored as enabled")

        let all = AutoCleanSelector.select(items, categories: Set(Category.allCases)).map(\.id)
        XCTAssertEqual(all, ["npm", "derived", "wt", udid], "worktree removal / simulator deletion only once enabled; never shutdown or prune")
        XCTAssertEqual(AutoCleanSelector.refusal(booted.shutdownRequest()!, categories: Set(Category.allCases)),
                       L("Auto clean never shuts down simulators"))
        XCTAssertTrue(AutoCleanConfig(enabled: true, categories: [.sessions, .agentData, .caches]).categories == [.caches])
    }

    // MARK: One run: 60-second notice, cancel, rescan

    /// A run driven by hand: `scan` returns the next batch, `sleep` waits until `release()`.
    private final class Harness {
        var scans: [[CleanItem]]
        var executed: [[CleanItem]] = []
        var scanCount = 0
        var slept: [TimeInterval] = []
        var gate: CheckedContinuation<Void, Never>?
        let notifier = RecordingNotifier()
        var dryRun = false
        /// Another clean holds the lock.
        var busy = false

        init(scans: [[CleanItem]]) { self.scans = scans }

        func deps(_ env: AppEnvironment) -> AutoCleanDependencies {
            AutoCleanDependencies(
                scan: { _ in
                    self.scanCount += 1
                    return self.scans.isEmpty ? [] : self.scans.removeFirst()
                },
                execute: { items in
                    if self.busy { return nil }
                    self.executed.append(items)
                    return items.map { ExecutionOutcome(item: $0, result: .done, reason: "Deleted", dryRun: self.dryRun) }
                },
                sleep: { s in
                    self.slept.append(s)
                    await withCheckedContinuation { self.gate = $0 }
                },
                now: { Date(timeIntervalSince1970: 1_000_000) },
                notifier: notifier,
                environment: env,
                freeSpace: { ("Macintosh HD", 46_000_000_000) })
        }

        func release() { gate?.resume(); gate = nil }
    }

    private func waitForSleep(_ h: Harness) async {
        for _ in 0..<200 where h.gate == nil { await Task.yield() }
    }

    func testRunAnnouncesSixtySecondsThenCleansOnlyAnnouncedItemsStillEligible() async {
        L10n.override = .en
        let first = [item("npm"), item("npx", .caches, .review), item("derived", .build)]
        // After the notice: "derived" changed to keep, a new cache appeared (not announced).
        let second = [item("npm"), item("derived", .build, .keep), item("new-cache")]
        let h = Harness(scans: [first, second])
        let run = AutoCleanRun(config: AutoCleanConfig(enabled: true), reason: .lowSpace(freeBytes: 1), deps: h.deps(prod))
        let task = Task { await run.run() }
        await waitForSleep(h)
        XCTAssertEqual(h.slept, [60], "always 60 seconds")
        guard case .countdown(let deadline, let plan) = run.phase else { return XCTFail("\(run.phase)") }
        XCTAssertEqual(deadline, Date(timeIntervalSince1970: 1_000_060))
        XCTAssertEqual(plan.items.map(\.id), ["npm", "derived"])
        let pending = try! XCTUnwrap(h.notifier.posted.first)
        XCTAssertEqual(pending.kind, .autoCleanPending)
        XCTAssertEqual(pending.title, "Cleaning 2.0 GB in 60 seconds")
        XCTAssertEqual(pending.actions.map(\.id), [.cancelAutoClean, .preview])
        XCTAssertTrue(h.executed.isEmpty, "nothing runs during the notice")

        h.release()
        let result = await task.value
        XCTAssertEqual(h.scanCount, 2, "rescans before acting")
        XCTAssertEqual(h.executed.map { $0.map(\.id) }, [["npm"]])
        XCTAssertEqual(result, .finished(done: 1, skipped: 0, failed: 0, bytes: gb, dryRun: false))
        XCTAssertEqual(h.notifier.posted.last?.kind, .autoCleanDone)
        XCTAssertEqual(h.notifier.posted.last?.title, "Cleaned 1.0 GB automatically")
        XCTAssertTrue(h.notifier.withdrawn.contains(AutoCleanRun.pendingID))
        XCTAssertEqual(run.phase, .idle)
    }

    func testCancelDuringTheNoticeRunsNothing() async {
        let h = Harness(scans: [[item("npm")], [item("npm")]])
        let run = AutoCleanRun(config: AutoCleanConfig(enabled: true), reason: .lowSpace(freeBytes: 1), deps: h.deps(prod))
        let task = Task { await run.run() }
        await waitForSleep(h)
        run.cancel()   // "Cancel this time"
        XCTAssertEqual(run.phase, .idle)
        h.release()
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(h.executed.isEmpty)
        XCTAssertEqual(h.scanCount, 1, "no rescan after a cancel")
        XCTAssertEqual(h.notifier.withdrawn, [AutoCleanRun.pendingID])
        XCTAssertEqual(h.notifier.posted.map(\.kind), [.autoCleanPending], "no result notification")
    }

    /// Security review: without a notice the user can see, nothing is cleaned.
    func testNoNoticePossibleMeansNoClean() async {
        let h = Harness(scans: [[item("npm")], [item("npm")]])
        h.notifier.alertsAllowed = false
        let run = AutoCleanRun(config: AutoCleanConfig(enabled: true), reason: .lowSpace(freeBytes: 1), deps: h.deps(prod))
        let result = await run.run()
        XCTAssertEqual(result, .noticeUnavailable)
        XCTAssertTrue(h.executed.isEmpty)
        XCTAssertTrue(h.slept.isEmpty, "no countdown without a notice")
    }

    /// Security review: turning automatic cleaning off during the notice cancels the pending run.
    func testTurningAutoCleanOffDuringTheNoticeCancels() async {
        let suite = UserDefaults(suiteName: "AutoCleanTests-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: suite)
        settings.autoCleanEnabled = true
        settings.autoCleanFreeBelowGB = 30
        let h = Harness(scans: [[item("npm")], [item("npm")]])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("autoclean-\(UUID().uuidString)")
        let c = AutoCleanController(settings: settings, environment: prod, scheduler: scheduler,
                                    stateStore: AutoCleanStateStore(directory: dir),
                                    now: { self.date("2026-12-18T09:00:00Z") }) { h.deps(self.prod) }
        XCTAssertNotNil(c.evaluate(freeBytes: 20 * gb, reclaimableBytes: nil))
        await waitForSleep(h)
        settings.autoCleanEnabled = false
        c.reschedule()   // what Settings does when the switch is turned off
        h.release()
        for _ in 0..<200 where c.isRunning { await Task.yield() }
        XCTAssertEqual(c.lastResult, .cancelled)
        XCTAssertTrue(h.executed.isEmpty)

        // Even if nobody calls reschedule, the run reads the switch again after the notice.
        settings.autoCleanEnabled = true
        let h2 = Harness(scans: [[item("npm")], [item("npm")]])
        var deps = h2.deps(prod)
        var on = true
        deps.stillEnabled = { on }
        let run = AutoCleanRun(config: AutoCleanConfig(enabled: true), reason: .lowSpace(freeBytes: 1), deps: deps)
        let task = Task { await run.run() }
        await waitForSleep(h2)
        on = false
        h2.release()
        let r2 = await task.value
        XCTAssertEqual(r2, .cancelled)
        XCTAssertTrue(h2.executed.isEmpty)
        try? FileManager.default.removeItem(at: dir)
    }

    /// The command line was cleaning when the slot came: nothing ran, so the slot is not used up.
    func testARunThatFindsAnotherCleanKeepsItsSlot() async {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "AutoCleanTests-\(UUID().uuidString)")!)
        settings.autoCleanEnabled = true
        settings.autoCleanFreeBelowGB = 30
        let h = Harness(scans: [[item("npm")], [item("npm")]])
        h.busy = true
        let c = AutoCleanController(settings: settings, environment: prod, scheduler: scheduler, stateStore: nil,
                                    now: { self.date("2026-12-18T09:00:00Z") }) { h.deps(self.prod) }
        XCTAssertNotNil(c.evaluate(freeBytes: 20 * gb, reclaimableBytes: nil))
        XCTAssertNotNil(c.state.lastAttempt)
        await waitForSleep(h)
        h.release()
        for _ in 0..<200 where c.isRunning { await Task.yield() }
        XCTAssertEqual(c.lastResult, .busy)
        XCTAssertNil(c.state.lastAttempt)
        XCTAssertEqual(h.notifier.posted.map(\.kind), [.autoCleanPending], "no result notification")
        XCTAssertNotNil(c.evaluate(freeBytes: 20 * gb, reclaimableBytes: nil), "due again")
        c.cancelPending()
    }

    // MARK: Screenshots (own switch, Trash only)

    private func shotItem(_ id: String, _ safety: Safety = .safe) -> CleanItem {
        item(id, .screenshots, safety, action: .trash(["/home/" + id]), bytes: 2_000_000)
    }

    func testRunTrashesOnlySafeScreenshotsWhenTheSwitchIsOn() async {
        L10n.override = .en
        let scan = [item("npm"), shotItem("old.png"), shotItem("opened.png", .review), shotItem("tagged.png", .keep),
                    item("dmg", .installers, action: .trash(["/home/dmg"]))]
        // Switch on: screenshots are in the config's categories.
        let h = Harness(scans: [scan, scan])
        let run = AutoCleanRun(config: AutoCleanConfig(enabled: true, categories: [.caches, .screenshots, .installers]),
                               reason: .lowSpace(freeBytes: 1), deps: h.deps(prod))
        let task = Task { await run.run() }
        await waitForSleep(h)
        let pending = try! XCTUnwrap(h.notifier.posted.first)
        XCTAssertTrue(pending.body.hasSuffix("Caches are deleted and rebuilt on demand; old screenshots go to the Trash."), pending.body)
        h.release()
        _ = await task.value
        XCTAssertEqual(h.executed.map { $0.map(\.id) }, [["npm", "old.png"]], "review/keep screenshots and installers never")
        XCTAssertEqual(h.executed.first?.last?.action?.kind, .trash)

        // Switch off: the same scan touches no screenshot.
        let off = Harness(scans: [scan, scan])
        let r2 = AutoCleanRun(config: AutoCleanConfig(enabled: true, categories: [.caches]),
                              reason: .lowSpace(freeBytes: 1), deps: off.deps(prod))
        let t2 = Task { await r2.run() }
        await waitForSleep(off)
        off.release()
        _ = await t2.value
        XCTAssertEqual(off.executed.map { $0.map(\.id) }, [["npm"]])
    }

    func testScreenshotOnlyRunSaysTrashAndCancelStopsIt() async {
        L10n.override = .en
        let h = Harness(scans: [[shotItem("old.png")], [shotItem("old.png")]])
        let run = AutoCleanRun(config: AutoCleanConfig(enabled: true, categories: [.screenshots]),
                               reason: .lowSpace(freeBytes: 1), deps: h.deps(prod))
        let task = Task { await run.run() }
        await waitForSleep(h)
        XCTAssertTrue(h.notifier.posted.first?.body.hasSuffix("Old screenshots go to the Trash.") == true)
        run.cancel()   // "Cancel this time"
        h.release()
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(h.executed.isEmpty)
    }

    func testNothingToCleanPostsNothing() async {
        let h = Harness(scans: [[item("npx", .caches, .review), item("s", .sessions)]])
        let run = AutoCleanRun(config: AutoCleanConfig(enabled: true), reason: .reclaimable(bytes: 1), deps: h.deps(prod))
        let result = await run.run()
        XCTAssertEqual(result, .nothingToClean)
        XCTAssertTrue(h.notifier.posted.isEmpty)
        XCTAssertTrue(h.slept.isEmpty)
    }

    func testDryRunResultSaysSo() {
        L10n.override = .en
        let n = AppNotification.autoCleanDone(plan: AutoCleanPlan(items: [item("npm")]), bytes: gb, attempted: 1, dryRun: true,
                                              free: ("Macintosh HD", 46 * gb), environment: dev)
        XCTAssertEqual(n.title, "Dev · Dry run: would have cleaned 1.0 GB")
        XCTAssertTrue(n.body.contains("Dev build: nothing was changed on disk."))
        let p = AppNotification.autoCleanPending(plan: AutoCleanPlan(items: [item("npm")]), seconds: 60, environment: dev)
        XCTAssertTrue(p.title.hasPrefix("Dev · "))
        let real = AppNotification.autoCleanDone(plan: AutoCleanPlan(items: [item("npm")]), bytes: gb, attempted: 1, dryRun: false,
                                                 free: ("Macintosh HD", 46 * gb), environment: prod)
        XCTAssertFalse(real.title.contains("Dev"))
        XCTAssertTrue(real.body.hasSuffix("Macintosh HD has 46 GB free."))
    }

    // MARK: Dev build

    func testDevBuildNeverSchedulesOrRuns() async {
        let suite = UserDefaults(suiteName: "AutoCleanTests-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: suite)
        settings.autoCleanEnabled = true
        settings.autoCleanSchedule = "daily@02:00"
        settings.autoCleanFreeBelowGB = 30
        let h = Harness(scans: [[item("npm")]])
        let c = AutoCleanController(settings: settings, environment: dev, scheduler: scheduler, stateStore: nil,
                                    now: { self.date("2026-12-19T02:00:30Z") }) { h.deps(self.dev) }
        c.reschedule()
        XCTAssertFalse(c.isScheduled, "no timer in the dev build")
        XCTAssertNil(c.nextScheduled)
        XCTAssertNil(c.evaluate(freeBytes: 1, reclaimableBytes: 999 * gb))
        XCTAssertNil(c.start(.lowSpace(freeBytes: 1)))
        let run = AutoCleanRun(config: AutoCleanConfig(settings: settings), reason: .lowSpace(freeBytes: 1), deps: h.deps(dev))
        let result = await run.run()
        XCTAssertEqual(result, .notAllowed)
        XCTAssertEqual(h.scanCount, 0)
        XCTAssertTrue(h.notifier.posted.isEmpty)

        // Same settings in production: a timer is armed for the next slot.
        let p = AutoCleanController(settings: settings, environment: prod, scheduler: scheduler, stateStore: nil,
                                    now: { self.date("2026-12-18T09:00:00Z") }) { h.deps(self.prod) }
        p.reschedule()
        XCTAssertTrue(p.isScheduled)
        XCTAssertEqual(p.nextScheduled, date("2026-12-19T02:00:00Z"))
        p.stop()
        XCTAssertFalse(p.isScheduled)
    }

    func testControllerStartsOneRunAndRecordsTheAttempt() async {
        let suite = UserDefaults(suiteName: "AutoCleanTests-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: suite)
        settings.autoCleanEnabled = true
        settings.autoCleanFreeBelowGB = 30
        let h = Harness(scans: [[item("npm")], [item("npm")]])
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("autoclean-\(UUID().uuidString)")
        let store = AutoCleanStateStore(directory: dir)
        let now = date("2026-12-18T09:00:00Z")
        let c = AutoCleanController(settings: settings, environment: prod, scheduler: scheduler, stateStore: store,
                                    now: { now }) { h.deps(self.prod) }
        XCTAssertEqual(c.evaluate(freeBytes: 20 * gb, reclaimableBytes: nil), .lowSpace(freeBytes: 20 * gb))
        XCTAssertNil(c.evaluate(freeBytes: 20 * gb, reclaimableBytes: nil), "one run at a time")
        XCTAssertEqual(store.load().lastAttempt, now, "the attempt is saved (cooldown survives a relaunch)")
        await waitForSleep(h)
        c.cancelPending()
        h.release()
        for _ in 0..<200 where c.isRunning { await Task.yield() }
        XCTAssertEqual(c.lastResult, .cancelled)
        XCTAssertTrue(h.executed.isEmpty)
        try? FileManager.default.removeItem(at: dir)
    }
}
