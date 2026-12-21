import XCTest

// SPEC §15.3–15.4: the Running pages, their groups and the stop confirmation, on the made-up rows
// of `SampleScanProvider.sampleRunning`. Nothing here reads the machine's processes or sends a signal.
@MainActor
final class RunningPageTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let mb: Int64 = 1_000_000

    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = nil }

    private var state: RunningState { SampleScanProvider.sampleRunning(now: now) }

    private func row(_ title: String, _ safety: Safety? = nil, group: RunningGroup? = nil) -> CleanItem {
        let rows = state.items.filter {
            $0.title == title && (safety == nil || $0.safety == safety) && (group == nil || $0.process?.group == group)
        }
        XCTAssertEqual(rows.count, 1, "one sample row named \(title)")
        return rows[0]
    }

    private var sessions: [CleanItem] { state.items.filter { $0.process?.group == .session } }

    // MARK: Pages

    func testEveryRowSitsOnExactlyOnePage() {
        let s = state
        XCTAssertEqual(s.items(on: .sessions).count, 5)
        XCTAssertEqual(s.items(on: .mcp).count, 4)
        XCTAssertEqual(s.items(on: .dev).count, 3)
        XCTAssertEqual(s.items(on: .docker).count, 1)
        for i in s.items where i.process?.group != .sleepBlocker {
            XCTAssertEqual(RunningPage.allCases.filter { $0.contains(i) }.count, 1, i.title)
        }
        XCTAssertFalse(s.items.contains { i in i.process?.group == .sleepBlocker && RunningPage.allCases.contains { $0.contains(i) } },
                       "sleep blockers sit in the Overview card only")
        XCTAssertEqual(s.dockerStacks, 1)
        XCTAssertEqual(RunningPage.docker.groupOptions, [.repo, .none])
    }

    func testReclaimableRAMCountsSafeAndReviewOnceAndNeverKept() {
        // Sessions hold their children (s1: 544 MB with 3 children listed); kept rows are left out.
        // 544 + 420 + 380 (sessions) + 24 + 60 (orphan MCP) + 150 + 14 (dev servers).
        XCTAssertEqual(state.reclaimableBytes, 1_592 * mb)
        // Rows a listed session started are counted inside it: 4 + 2 + 1 + 4 (sessions) + 1 + 1 + 1 + 1.
        XCTAssertEqual(state.processCount, 15)
    }

    func testKeptRowsAndRowsThatFollowTheirSessionCannotBeSelected() {
        for i in state.items where i.safety == .keep { XCTAssertFalse(i.isSelectable, i.title) }
        for i in state.items {
            if case .followsSession? = i.process?.reason {
                XCTAssertFalse(i.isSelectable, i.title)
                XCTAssertEqual(RunningCopy.badge(i), "With session")
            }
        }
        // A session stops with its process group; other rows stop alone.
        let first = sessions.first { $0.process?.processCount == 4 && $0.safety == .review }!
        guard case .processTerminate(_, _, let scope)? = first.action else { return XCTFail("a session offers a stop") }
        XCTAssertEqual(scope, .group)
        guard case .processTerminate(_, _, let mcpScope)? = row("browser-mcp").action else { return XCTFail("an MCP server offers a stop") }
        XCTAssertEqual(mcpScope, .process)
    }

    // MARK: Groups

    func testSessionGroupsPutTheSessionFirstAndKeptOnlyGroupsLastAsContext() {
        let items = state.items(on: .sessions)
        let all = RunningGrouping.groups(items, page: .sessions, filter: .all, groupBy: .session, home: SampleScanProvider.sampleHome)
        XCTAssertEqual(all.count, 4)
        let first = all.first { $0.rows.count == 2 }!
        XCTAssertEqual(first.rows.first?.process?.group, .session)
        XCTAssertEqual(first.rows.last?.title, "less")
        XCTAssertEqual(first.title, "demo-app")
        XCTAssertFalse(all.contains { $0.isContext })

        let review = RunningGrouping.groups(items, page: .sessions, filter: .review, groupBy: .session, home: SampleScanProvider.sampleHome)
        XCTAssertEqual(review.count, 4)
        XCTAssertEqual(review.last?.isContext, true, "the kept session stays as context")
        XCTAssertTrue(review.last?.rows.allSatisfy { $0.safety == .keep } ?? false)
        XCTAssertTrue(review.dropLast().allSatisfy { !$0.isContext })
        let keptOnly = items.filter { $0.safety == .keep }
        XCTAssertEqual(RunningGrouping.groups(keptOnly, page: .sessions, filter: .safe, groupBy: .session, home: SampleScanProvider.sampleHome), [],
                       "nothing safe: no kept groups shown as if they were")

        let safe = RunningGrouping.groups(items, page: .sessions, filter: .safe, groupBy: .session, home: SampleScanProvider.sampleHome)
        XCTAssertEqual(safe, [], "no session is safe: kept ones are not shown as context on their own")
    }

    func testRowsWithoutAListedSessionGoUnderTheirAgentOrTheOrphanGroup() {
        let items = state.items(on: .mcp)
        let groups = RunningGrouping.groups(items, page: .mcp, filter: .all, groupBy: .session, home: SampleScanProvider.sampleHome)
        XCTAssertEqual(groups.map(\.id), ["agent:Claude Code", RunningGrouping.orphanID])
        XCTAssertEqual(groups.last?.rows.count, 2)
        XCTAssertEqual(groups.last?.title, "Left running with no agent")
        // On the sessions page the same rows' session is listed: they sit under it.
        XCTAssertTrue(RunningGrouping.sessionKey(row("npm run start"), in: state.items).hasPrefix("session:"))
    }

    func testGroupByRepoAndNone() {
        let items = state.items(on: .dev)
        let byRepo = RunningGrouping.groups(items, page: .dev, filter: .all, groupBy: .repo, home: SampleScanProvider.sampleHome)
        XCTAssertEqual(Set(byRepo.map(\.title)), ["demo-app", "web-app"])
        let flat = RunningGrouping.groups(items, page: .dev, filter: .all, groupBy: .none, home: SampleScanProvider.sampleHome)
        XCTAssertEqual(flat.count, 1)
        XCTAssertEqual(flat.first?.rows.count, 3)
        XCTAssertEqual(flat.first?.rows.map(\.bytes), [180 * mb, 150 * mb, 14 * mb], "largest RAM first")
    }

    // MARK: Stop confirmation

    func testStopKeepsOnlyRowsThatOfferAStopAndAsksForAnActiveSession() {
        let unknown = sessions.first { if case .activityUnknown? = $0.process?.reason { return true }; return false }!
        let idle = sessions.first { $0.process?.processCount == 4 && $0.safety == .review }!
        let kept = sessions.first { $0.safety == .keep }!
        var model = StopModel(items: [idle, unknown, kept, state.items.first { $0.title == "docs-mcp" && $0.process?.reason == .followsSession }!])
        XCTAssertEqual(model.items.map(\.id), [idle.id, unknown.id], "kept and follower rows are dropped")
        XCTAssertEqual(model.required, [.sessionMayLoseWork(agent: "Claude Code")])
        XCTAssertFalse(model.canConfirm)
        XCTAssertEqual(model.title, "Stop 2 processes?")
        XCTAssertEqual(model.ackText(.sessionMayLoseWork(agent: "Claude Code")), "I understand Claude Code may lose a task in progress")
        model.set(.unsavedWorkLost, true)   // not required: ignored
        XCTAssertFalse(model.canConfirm)
        model.set(.sessionMayLoseWork(agent: "Claude Code"), true)
        XCTAssertTrue(model.canConfirm)
        XCTAssertEqual(model.requests.map(\.action), [idle.action, unknown.action], "SIGTERM, never SIGKILL")
        XCTAssertEqual(model.ramBytes, 924 * mb)
    }

    func testIdleSessionNeedsNoAcknowledgement() {
        let idle = sessions.first { $0.process?.processCount == 4 && $0.safety == .review }!
        let model = StopModel(items: [idle])
        XCTAssertTrue(model.required.isEmpty)
        XCTAssertTrue(model.canConfirm)
        XCTAssertEqual(model.title, "Stop 1 process?")
        let lines = model.lines(all: state.items)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[1].text, "3 child processes stop with it: docs-mcp, npm run start, less")
        XCTAssertTrue(lines[1].indent)
        XCTAssertEqual(model.ports(all: state.items).map(\.text), ["3001 · npm run start"])
        XCTAssertEqual(model.notAffected, "Files on disk, the agent's transcript, other sessions")
    }

    func testOnlyRowsInTheSessionsProcessGroupStopWithIt() {
        // SPEC §4 invariant 17: a child that left the session's group does not get the group signal,
        // is listed apart, and its port is not counted as freed.
        let idleIndex = state.items.firstIndex { $0.process?.processCount == 4 && $0.safety == .review }!
        var all = state.items
        let dev = all.firstIndex { $0.title == "npm run start" }!
        all[dev].process?.pgid = 4_999_999
        all[idleIndex].process?.reach = StopReach(own: .init(count: 1, rssBytes: 340 * mb, ports: []),
                                                  group: .init(count: 3, rssBytes: 364 * mb, ports: []),
                                                  outsideGroup: ["node"])
        let model = StopModel(items: [all[idleIndex]])
        let lines = model.lines(all: all)
        XCTAssertEqual(lines.map(\.text).dropFirst(), ["2 child processes stop with it: docs-mcp, less",
                                                        "1 child process keeps running: node"])
        XCTAssertEqual(lines[0].amount, Fmt.bytes(364 * mb))
        XCTAssertTrue(model.ports(all: all).isEmpty, "its port is not freed by the group stop")
        XCTAssertEqual(model.ramBytes, 364 * mb)
    }

    func testASessionStoppedAloneListsItsChildrenApart() {
        let idleIndex = state.items.firstIndex { $0.process?.processCount == 4 && $0.safety == .review }!
        var all = state.items
        all[idleIndex].process?.groupScope = false
        let model = StopModel(items: [all[idleIndex]])
        XCTAssertEqual(model.lines(all: all).map(\.text).dropFirst(), ["3 child processes keep running"])
        XCTAssertTrue(model.ports(all: all).isEmpty)
        XCTAssertEqual(model.ramBytes, 340 * mb)
    }

    func testATaskInASelectedSessionsGroupStopsWithIt() {
        // One group signal reaches both; stopping the task first could wake the agent.
        let idle = sessions.first { $0.process?.processCount == 4 && $0.safety == .review }!
        let less = row("less")
        XCTAssertTrue(less.isSelectable)
        let model = StopModel(items: [less, idle])
        XCTAssertEqual(model.items.map(\.id), [idle.id])
        XCTAssertEqual(model.lines(all: state.items).map(\.text).last, "3 child processes stop with it: docs-mcp, npm run start, less")
        XCTAssertEqual(model.ramBytes, 544 * mb)
        XCTAssertEqual(StopModel(items: [less]).items.map(\.id), [less.id], "alone, the task stops by itself")
    }

    func testASelectedRowOutsideTheGroupIsNotSaidToKeepRunning() {
        let idleIndex = state.items.firstIndex { $0.process?.processCount == 4 && $0.safety == .review }!
        var all = state.items
        let lessIndex = all.firstIndex { $0.title == "less" }!
        all[lessIndex].process?.pgid = 4_999_999
        all[idleIndex].process?.reach?.outsideGroup = ["less"]
        let model = StopModel(items: [all[idleIndex], all[lessIndex]])
        XCTAssertEqual(model.items.count, 2)
        XCTAssertFalse(model.lines(all: all).contains { $0.text.contains("keep") })
    }

    func testForceStopSendsSIGKILLOnlyAfterTheCheckbox() {
        let mcp = row("browser-mcp")
        var model = StopModel(items: [mcp], force: true)
        XCTAssertEqual(model.required, [.unsavedWorkLost])
        XCTAssertFalse(model.canConfirm)
        XCTAssertEqual(model.title, "Force stop 1 process?")
        model.set(.unsavedWorkLost, true)
        XCTAssertTrue(model.canConfirm)
        guard case .processTerminate(let pid, let start, let scope)? = mcp.action,
              case .processKill(let kpid, let kstart, let kscope)? = model.requests.first?.action else {
            return XCTFail("a force stop turns the stop into SIGKILL")
        }
        XCTAssertEqual(pid, kpid)
        XCTAssertEqual(start, kstart)
        XCTAssertEqual(scope, kscope)
        // A Docker stack never gets a force stop.
        XCTAssertTrue(StopModel(items: state.items(on: .docker), force: true).items.isEmpty)
    }

    func testDockerStopNamesContainers() {
        let model = StopModel(items: state.items(on: .docker))
        XCTAssertTrue(model.isDocker)
        XCTAssertEqual(model.title, "Stop 3 containers?")
        XCTAssertEqual(model.confirmTitle, "Stop 3 containers")
        XCTAssertEqual(model.lines(all: state.items).first?.amount, "3 containers")
        XCTAssertTrue(model.ports(all: state.items).isEmpty)
        XCTAssertTrue(model.canConfirm)
    }

    // MARK: Copy

    func testCopy() {
        XCTAssertEqual(RunningCopy.cpu(nil), "—")
        XCTAssertEqual(RunningCopy.cpu(12.4), "12 s")
        XCTAssertEqual(RunningCopy.cpu(240), "4 min")
        XCTAssertEqual(RunningCopy.cpu(9_000), "2.5 h")
        XCTAssertEqual(RunningCopy.cpu(72_000), "20 h")
        XCTAssertEqual(RunningCopy.updated(now.addingTimeInterval(-4), now: now), "Updated 4 s ago")
        XCTAssertEqual(RunningCopy.updated(now.addingTimeInterval(-130), now: now), "Updated 2 min ago")
        XCTAssertEqual(RunningCopy.kind(row("vite")), "Dev server")
        XCTAssertEqual(RunningCopy.kind(state.items(on: .docker)[0]), "Docker")
        XCTAssertTrue(RunningCopy.detail(row("docs-mcp", .safe)).contains("3 copies"))
        XCTAssertEqual(RunningCopy.processes(1), "1 process")
        XCTAssertTrue(RunningCopy.subtitle(.docker, state: state, now: now).contains("1 stack"))
    }

    func testHeldBytesCountEachProcessOnceWhateverItsSafety() {
        // Sessions page: 544 + 420 + 380 + 410 (the kept one too); the task sits inside its session.
        XCTAssertEqual(RunningState.heldBytes(state.items(on: .sessions)), 1_754 * mb)
        XCTAssertTrue(RunningCopy.subtitle(.sessions, state: state, now: now).contains(Fmt.bytes(1_754 * mb) + " RAM"))
    }

    func testDockerSummaryTalksAboutStacks() {
        guard case .ready(let summary) = PageSummaryBuilder.build(category: .processes, items: state.items(on: .docker),
                                                                  scanning: false, now: now) else { return XCTFail("a summary") }
        XCTAssertEqual(summary.problem.title, "1 Docker stack left running")
        XCTAssertEqual(summary.gain?.title, "1 stack to stop")
    }

    func testPageSummaryTalksAboutRAM() {
        let items = state.items(on: .mcp)
        guard case .ready(let summary) = PageSummaryBuilder.build(category: .processes, items: items, scanning: false, now: now) else {
            return XCTFail("a summary")
        }
        // Safe: the two orphan servers (84 MB); the follower is kept: it stops with its session.
        XCTAssertEqual(summary.gain?.title.hasPrefix("≈ "), true)
        XCTAssertEqual(summary.button, .selectSafe(2))
        guard case .ready(let empty) = PageSummaryBuilder.build(category: .processes, items: items.filter { $0.safety == .keep },
                                                                scanning: false, now: now) else { return XCTFail("a summary") }
        XCTAssertEqual(empty.gain?.title, "Nothing to stop right now")
        XCTAssertEqual(empty.problem.title, "2 processes running, all in use", "nothing was left behind")
    }

    /// SPEC §15.2 c: copies an app holds are one row to review with no stop; the header says to quit
    /// and reopen the app, not "Nothing to do".
    func testCopiesAnAppHoldsAskToReopenTheApp() throws {
        var p = try XCTUnwrap(row("browser-mcp").process)
        p.safety = .review
        p.reason = .extraCopies(app: "Claude", copies: 3)
        p.copies = 3
        p.canStop = false
        p.agent = "Claude"
        p.rssBytes = 90 * mb
        p.hint = "Quit and reopen Claude to clear the extra copies"
        let held = RunningScanner.item(p, repoRoot: { _ in nil })
        XCTAssertFalse(held.isSelectable)
        XCTAssertEqual(RunningCopy.detail(held), "3 copies held by Claude · Quit and reopen Claude to clear the extra copies",
                       "the count is said once")
        let kept = state.items(on: .mcp).filter { $0.safety == .keep }
        guard case .ready(let s) = PageSummaryBuilder.build(category: .processes, items: kept + [held], scanning: false, now: now) else {
            return XCTFail("a summary")
        }
        XCTAssertEqual(s.problem.title, "1 server has extra copies held by Claude")
        XCTAssertEqual(s.gain?.title, "Up to \(Fmt.bytes(90 * mb)) RAM back after reopening Claude")
        XCTAssertEqual(s.action?.title, "Quit and reopen Claude")
        XCTAssertEqual(s.button, .quitAndReopen(app: "Claude"), "asks to reopen the app, selects nothing")

        // A row that follows its session is not a copy: no "reopen" advice for it.
        var follower = p
        follower.reason = .followsSession
        follower.hint = nil
        guard case .ready(let f) = PageSummaryBuilder.build(category: .processes, items: kept + [RunningScanner.item(follower, repoRoot: { _ in nil })],
                                                            scanning: false, now: now) else { return XCTFail("a summary") }
        XCTAssertEqual(f.gain?.title, "Nothing to stop right now")
    }

    /// Sessions an app holds are to review with no stop: the header says to close them there,
    /// not "Nothing to do".
    func testSessionsAnAppHoldsSayWhereToCloseThem() throws {
        var p = try XCTUnwrap(sessions.first { $0.safety == .review }?.process)
        p.heldBy = "Claude"
        p.canStop = false
        let held = RunningScanner.item(p, repoRoot: { _ in nil })
        XCTAssertFalse(held.isSelectable)
        let kept = sessions.filter { $0.safety == .keep }
        guard case .ready(let s) = PageSummaryBuilder.build(category: .processes, items: kept + [held], scanning: false, now: now) else {
            return XCTFail("a summary")
        }
        XCTAssertEqual(s.problem.title, "1 session to review runs in Claude")
        XCTAssertEqual(s.action?.title, "Close them in their app")
        XCTAssertEqual(s.button, .review(1))
    }

    func testGroupTimeIsShortAndLowercase() {
        XCTAssertEqual(RunningCopy.compact(30), "1m", "never seconds, like the row")
        XCTAssertEqual(RunningCopy.compact(150), "2m")
        XCTAssertEqual(RunningCopy.compact(2 * 3600 + 60), "2h")
        XCTAssertEqual(RunningCopy.compact(50 * 3600), "2d")
        let kept = sessions.first { $0.safety == .keep }!
        let group = DisplayGroup(id: "s", kind: .flat, title: "demo-app", repo: nil, subtitle: nil, rows: [kept], allItems: [kept], isContext: false)
        XCTAssertNotNil(RunningCopy.groupTime(group), "a kept session group shows its time")
        if case .activeRecently(let ago)? = kept.process?.reason {
            XCTAssertEqual(RunningCopy.groupTime(group), "active \(RunningCopy.compact(ago)) ago")
        } else if case .startedRecently(let age)? = kept.process?.reason {
            XCTAssertEqual(RunningCopy.groupTime(group), "started \(RunningCopy.compact(age)) ago")
        }
    }

    // MARK: Running now (Overview card, menu bar)

    func testRunningNowSummarizesWhatCanBeStopped() {
        let o = RunningOverview.make(state, bootedSimulators: 2, now: now)
        XCTAssertEqual(o.ramBytes, 1_592 * mb)
        XCTAssertEqual(o.processes, 11)
        XCTAssertEqual(o.stacks, 1)
        XCTAssertEqual(o.cpuLastHour, 1_505, "rows a listed session started are inside it")
        XCTAssertEqual(o.bootedSimulators, 2)
        XCTAssertEqual(o.rows.map(\.title), ["vite", "Claude Code · 3 sessions", "browser-mcp", "docs-mcp"],
                       "by CPU over the last hour, then RAM; at most four")
        XCTAssertEqual(o.rows[1].bytes, 1_344 * mb)
        XCTAssertEqual(o.rows[1].detail, "demo-app, web-app")
        XCTAssertEqual(o.rows[1].page, .sessions)
        XCTAssertEqual(o.rows[0].page, .dev)
        XCTAssertEqual(o.rows[0].safety, .safe)
        XCTAssertEqual(o.rows[1].safety, .review)
        XCTAssertFalse(o.rows.contains { $0.safety == .keep })
        XCTAssertEqual(o.blockers.count, 1)
        XCTAssertTrue(o.blockers[0].hasPrefix("Claude has kept the Mac awake"))
        XCTAssertTrue(o.blockers[0].hasSuffix("Quit Claude to release it"))
        XCTAssertEqual(o.menuLine, "Left running · \(Fmt.bytes(1_592 * mb)) RAM · 11 processes · 1 stack")
    }

    func testRunningNowGroupsDockerAndCopies() {
        let rows = RunningOverview.rows(state.items(on: .docker) + [row("docs-mcp", .safe), row("docs-mcp", .safe)])
        XCTAssertEqual(rows.map(\.title), ["docs-mcp · 2 left running", "Docker · 1 stack"])
        XCTAssertEqual(rows.last?.detail, "web-app · 3 containers")
        XCTAssertNil(rows.last?.cpu)
    }

    func testDockerReadMoreThanAnHourAgoIsLeftOut() {
        let o = RunningOverview.make(state, now: now.addingTimeInterval(2 * 3600))
        XCTAssertEqual(o.stacks, 0)
        XCTAssertFalse(o.rows.contains { $0.page == .docker })
        XCTAssertEqual(o.menuLine, "Left running · \(Fmt.bytes(1_592 * mb)) RAM · 11 processes")
    }

    func testNothingToStopHasNoMenuLine() {
        var kept = state
        kept.items.removeAll { $0.safety != .keep }
        let o = RunningOverview.make(kept)
        XCTAssertTrue(o.rows.isEmpty)
        XCTAssertNil(o.menuLine)
        XCTAssertFalse(o.isEmpty, "the sleep blocker still shows")
        XCTAssertEqual(o.ramBytes, 0)
    }

    // MARK: Store

    func testStoreKeepsDockerWhenOnlyProcessesWereRead() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        store.applyRunning(state)
        var processesOnly = state
        processesOnly.items.removeAll { $0.docker != nil }
        processesOnly.docker = nil
        store.applyRunning(processesOnly, readDocker: false)
        XCTAssertNotNil(store.runningOverview?.menuLine)
        XCTAssertEqual(store.running?.dockerAt, now, "the last Docker read's time is carried over")
        XCTAssertEqual(store.runningItems(.docker).count, 1)
        XCTAssertNotNil(store.running?.docker)
        XCTAssertFalse(store.isReadingRunning)
    }

    func testStoreSelectionDropsRowsThatAreGoneAndSafeSelectionSkipsKept() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        store.applyRunning(state)
        store.applySummaryAction(.selectSafe(2), in: .mcp)
        XCTAssertEqual(Set(store.selectedRunning(.mcp).map(\.title)), ["docs-mcp", "browser-mcp"])
        XCTAssertTrue(store.selectedRunning(.mcp).allSatisfy { $0.safety == .safe })
        XCTAssertEqual(store.runningPage(.mcp).filter, .safe)
        var fewer = state
        fewer.items.removeAll { $0.title == "browser-mcp" }
        store.applyRunning(fewer)
        XCTAssertEqual(store.selectedRunning(.mcp).map(\.title), ["docs-mcp"])
        store.requestStop(.mcp)
        XCTAssertEqual(store.stop?.items.count, 1)
        store.cancelStop()
        XCTAssertNil(store.stop)
    }

    func testStillRunningAfterAStopOffersForceStop() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        store.applyRunning(state)
        let mcp = row("browser-mcp"), dev = row("vite")
        store.finishStop([ExecutionOutcome(item: mcp, result: .failed, reason: L("Still running")),
                          ExecutionOutcome(item: dev, result: .done, reason: "")])
        XCTAssertEqual(store.stillRunning.map(\.id), [mcp.id])
        XCTAssertNotNil(store.runningReport)
        store.requestForceStop()
        XCTAssertEqual(store.stop?.force, true)
        XCTAssertEqual(store.stop?.required, [.unsavedWorkLost])
        // After a force stop nothing is offered again.
        store.cancelStop()
        store.finishStop([ExecutionOutcome(item: mcp, result: .failed, reason: L("Still running"))], forced: true)
        XCTAssertTrue(store.stillRunning.isEmpty)
    }

    /// Only Docker (or only a sleep blocker): no "0 MB · 0 processes", no "Left running" for a blocker.
    func testSummaryShowsOnlyTheFiguresThatApply() {
        var o = RunningOverview(ramBytes: 0, processes: 0, stacks: 2, cpuLastHour: nil, bootedSimulators: 0,
                                rows: [], blockers: [])
        XCTAssertEqual(o.stats.map(\.kind), [.stacks])
        XCTAssertTrue(o.showsLeftRunning)
        o.stacks = 0
        o.blockers = ["Claude has kept the Mac awake for 46 h"]
        XCTAssertTrue(o.stats.isEmpty)
        XCTAssertFalse(o.showsLeftRunning)
        o.processes = 3
        o.ramBytes = 500_000_000
        o.bootedSimulators = 1
        XCTAssertEqual(o.stats.map(\.kind), [.ram, .processes, .cpu, .simulators])
        XCTAssertTrue(o.showsLeftRunning)
        o.stacks = 1
        XCTAssertEqual(o.stats.map(\.kind), [.ram, .processes, .cpu, .stacks, .simulators], "every figure is kept")
    }

    /// The impact meter (SPEC §15.4): the heavier of CPU over the last hour and RAM decides.
    func testImpactLevelsFromCPUAndRAM() {
        XCTAssertNil(RunningImpact.of(cpu: nil, bytes: nil), "nothing known: no meter")
        XCTAssertEqual(RunningImpact.of(cpu: 0, bytes: 47_000_000), .light)
        XCTAssertEqual(RunningImpact.of(cpu: 0, bytes: 1_200_000_000), .medium)
        XCTAssertEqual(RunningImpact.of(cpu: 18 * 60, bytes: nil), .high)
        XCTAssertEqual(RunningImpact.of(cpu: 25 * 60, bytes: 310_000_000), .heavy)
        XCTAssertEqual(RunningImpact.of(cpu: 30, bytes: 5_000_000_000), .heavy, "RAM alone can make it heavy")
        XCTAssertEqual(RunningImpact.of(cpu: 60, bytes: nil), .medium, "a minute of CPU is the first step")
        let row = RunningOverview.Row(id: "r", title: "make test", detail: "", cpu: 25 * 60, bytes: 310_000_000,
                                      safety: .review, page: .sessions)
        XCTAssertEqual(row.impact, .heavy)
    }

}
