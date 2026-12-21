import XCTest

/// The three-column page summary (Problem / What you get / What to do): its content for every
/// category and state, and the guarantee that its button never selects a kept item.
@MainActor
final class PageSummaryTests: XCTestCase {
    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = nil }

    private let home = "/Users/x"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ id: String, _ safety: Safety, _ c: Category = .caches, bytes: Int64? = 1_000_000_000,
                      reason: String = "Regenerates by itself", repo: String? = nil) -> CleanItem {
        let p = "\(home)/x/\(id)"
        return CleanItem(id: id, category: c, title: id, path: p, repoPath: repo, safety: safety, reason: reason,
                         bytes: bytes, lastUsed: nil, action: safety == .keep ? nil : (c.isUserFiles || c == .sessions ? .trash([p]) : .delete([p])))
    }

    private func ready(_ state: PageSummaryState, file: StaticString = #filePath, line: UInt = #line) throws -> PageSummary {
        guard case .ready(let s) = state else { XCTFail("not ready: \(state)", file: file, line: line); throw XCTSkip() }
        return s
    }

    // MARK: States

    func testScanningShowsPlaceholdersAndNoNumbers() {
        let items = [item("a", .safe)]
        XCTAssertEqual(PageSummaryBuilder.build(category: .caches, items: items, scanning: true), .loading)
    }

    func testTurnedOffCategoryHasNoSummary() {
        XCTAssertEqual(PageSummaryBuilder.build(category: .installers, items: [], scanning: false, enabled: false), .hidden)
    }

    func testEmptyPageShowsOnlyTheProblemColumn() throws {
        for c in Category.allCases {
            let s = try ready(PageSummaryBuilder.build(category: c, items: [], scanning: false))
            XCTAssertEqual(s.problem.title, "Nothing found", "\(c)")
            XCTAssertNil(s.gain, "\(c)")
            XCTAssertNil(s.action, "\(c)")
            XCTAssertNil(s.button, "\(c)")
        }
    }

    func testWithSafeItemsTheButtonSelectsThem() throws {
        let items = [item("a", .safe), item("b", .safe), item("c", .review), item("d", .keep)]
        let s = try ready(PageSummaryBuilder.build(category: .caches, items: items, scanning: false))
        XCTAssertEqual(s.button, .selectSafe(2))
        XCTAssertEqual(s.button?.title, "Select 2 safe")
        XCTAssertEqual(s.action?.title, "Clean the safe caches")
        XCTAssertEqual(s.action?.detail, "Caches of apps that are open right now are kept.")
        XCTAssertEqual(s.gain?.title, "\(Fmt.bytes(2_000_000_000)) back now, up to \(Fmt.bytes(3_000_000_000)) after review")
    }

    func testOnlySafeItemsGiveAnApproximateGain() throws {
        let s = try ready(PageSummaryBuilder.build(category: .build, items: [item("a", .safe, .build), item("k", .keep, .build)], scanning: false))
        XCTAssertEqual(s.gain?.title, "≈ \(Fmt.bytes(1_000_000_000)) of SSD back")
        XCTAssertEqual(s.gain?.detail, "Xcode rebuilds it the next time you build.")
    }

    func testOnlyReviewOffersReviewAndSelectsNothing() throws {
        let items = [item("a", .review, .agentData), item("b", .review, .agentData), item("k", .keep, .agentData)]
        let s = try ready(PageSummaryBuilder.build(category: .agentData, items: items, scanning: false))
        XCTAssertEqual(s.button, .review(2))
        XCTAssertEqual(s.gain?.title, "Up to \(Fmt.bytes(2_000_000_000)) after review")
        XCTAssertEqual(s.action?.title, "Review each folder")
        XCTAssertEqual(s.action?.detail, "Nothing here is marked safe for you.")
    }

    func testOnlyKeptShowsKeptAndTheLastCleanup() throws {
        let items = [item("a", .keep, .worktrees, reason: "Has changes", repo: "/r1"),
                     item("b", .keep, .worktrees, reason: "Has changes", repo: "/r2")]
        let run = now.addingTimeInterval(-3600)
        let history = [
            HistoryEntry(date: run, category: .worktrees, path: "/r1/w1", action: .gitWorktreeRemove, bytes: 1_000, result: .done, reason: "", trigger: .manual),
            HistoryEntry(date: run.addingTimeInterval(-60), category: .worktrees, path: "/r1/w2", action: .gitWorktreeRemove, bytes: 2_000, result: .done, reason: "", trigger: .manual),
            HistoryEntry(date: run.addingTimeInterval(-60), category: .worktrees, path: "/r1/w3", action: .gitWorktreeRemove, bytes: nil, result: .failed, reason: "", trigger: .manual),
            // An older run, more than ten minutes before: not part of the last cleanup.
            HistoryEntry(date: run.addingTimeInterval(-86_400), category: .worktrees, path: "/r1/w4", action: .gitWorktreeRemove, bytes: 9_000, result: .done, reason: "", trigger: .manual),
            HistoryEntry(date: run, category: .caches, path: "/c", action: .delete, bytes: 9_000, result: .done, reason: "", trigger: .manual),
        ]
        let s = try ready(PageSummaryBuilder.build(category: .worktrees, items: items, scanning: false, history: history, now: now))
        XCTAssertEqual(s.problem.title, "2 agent worktrees across 2 repos")
        XCTAssertEqual(s.problem.detail, "Most common: Has changes (2)")
        XCTAssertEqual(s.gain?.title, "Nothing to clean right now")
        XCTAssertEqual(s.gain?.detail, "Last cleanup \(Fmt.dayTime(run, now: now)): 2 worktrees, \(Fmt.bytes(3_000)).")
        XCTAssertEqual(s.button, .showKept(2))
        XCTAssertEqual(s.action?.title, "Finish or discard the kept work")
    }

    /// Dry runs (dev build) cleaned nothing; an automatic run next to a manual one is not merged into it.
    func testLastCleanupIgnoresDryRunsAndKeepsTriggersApart() {
        let t = now.addingTimeInterval(-600)
        var dry = HistoryEntry(date: now, category: .caches, path: "/a", action: .delete, bytes: 5, result: .done, reason: "", trigger: .manual)
        dry.dryRun = true
        let history = [dry,
                       HistoryEntry(date: t, category: .caches, path: "/b", action: .delete, bytes: 1_000, result: .done, reason: "", trigger: .manual),
                       HistoryEntry(date: t.addingTimeInterval(-60), category: .caches, path: "/c", action: .delete, bytes: 9_000, result: .done, reason: "", trigger: .auto)]
        XCTAssertEqual(PageSummaryBuilder.lastCleanup(.caches, history: history, now: now),
                       "Last cleanup \(Fmt.dayTime(t, now: now)): 1 item, \(Fmt.bytes(1_000)).")
    }

    func testOneItemReadsSingular() throws {
        let s = try ready(PageSummaryBuilder.build(category: .sessions, items: [item("a", .safe, .sessions)], scanning: false))
        XCTAssertEqual(s.problem.title, "1 transcript folder takes \(Fmt.bytes(1_000_000_000))")
    }

    func testNoHistoryMeansNoLastCleanupLine() throws {
        let s = try ready(PageSummaryBuilder.build(category: .caches, items: [item("k", .keep)], scanning: false))
        XCTAssertNil(s.gain?.detail)
    }

    /// Worktree sizes may not be measured yet: count what can go instead of "0 bytes".
    func testUnmeasuredSafeItemsAreCounted() throws {
        let items = [item("a", .safe, .worktrees, bytes: nil, reason: "Merged", repo: "/r"), item("b", .safe, .worktrees, bytes: nil, reason: "Merged", repo: "/r")]
        let s = try ready(PageSummaryBuilder.build(category: .worktrees, items: items, scanning: false))
        XCTAssertEqual(s.gain?.title, "2 worktrees to clean")
        XCTAssertEqual(s.problem.title, "2 agent worktrees")
    }

    // MARK: Problem reason

    func testMainReasonComesFromTheMostActionableTierAndIgnoresDetails() {
        let items = [
            item("k1", .keep, reason: "Claude is open"), item("k2", .keep, reason: "Claude is open"), item("k3", .keep, reason: "Claude is open"),
            item("s1", .safe, reason: "Worktree deleted · /a"), item("s2", .safe, reason: "Folder no longer exists · /b"),
            item("s3", .safe, reason: "Worktree deleted · /c"),
        ]
        let r = PageSummaryBuilder.mainReason(items)
        XCTAssertEqual(r?.reason, "Worktree deleted")
        XCTAssertEqual(r?.count, 2)
    }

    func testMainReasonTieGoesToTheFirstSeen() {
        let r = PageSummaryBuilder.mainReason([item("a", .safe, reason: "B"), item("b", .safe, reason: "A")])
        XCTAssertEqual(r?.reason, "B")
    }

    // MARK: Every category

    func testEveryCategoryHasItsOwnWording() throws {
        var actions: Set<String> = []
        for c in Category.allCases {
            let s = try ready(PageSummaryBuilder.build(category: c, items: [item("a", .safe, c), item("b", .keep, c)], scanning: false))
            XCTAssertFalse(s.problem.title.isEmpty)
            XCTAssertNotNil(s.gain?.detail, "\(c) says what cleaning costs")
            XCTAssertNotNil(s.action?.detail, "\(c) states its safety rule")
            actions.insert(s.action!.title)
        }
        XCTAssertEqual(actions.count, Category.allCases.count, "one action per category")
    }

    func testSummaryStringsAreTranslated() throws {
        L10n.override = .vi
        let s = try ready(PageSummaryBuilder.build(category: .caches, items: [item("a", .safe)], scanning: false))
        XCTAssertEqual(s.button?.title, "Chọn 1 mục an toàn")
        XCTAssertEqual(s.action?.title, "Dọn các cache an toàn")
    }

    // MARK: The button

    func testSelectSafeSelectsOnlySafeItemsAndShowsTheSafeFilter() {
        let provider = SampleScanProvider(stepDelay: 0)
        let store = SweeperStore(provider: provider)
        store.load(provider.allScans(), at: now)
        for c in Category.agentCategories {
            let items = store.scan(c).items
            let safe = items.filter { $0.safety == .safe && $0.isSelectable }
            store.update(c) { $0.filter = .keep }
            store.applySummaryAction(.selectSafe(safe.count), in: c)
            let selected = store.selectedItems(c)
            XCTAssertEqual(Set(selected.map(\.id)), Set(safe.map(\.id)), "\(c)")
            XCTAssertFalse(selected.contains { $0.safety != .safe }, "\(c): never a kept or to-review item")
            XCTAssertEqual(store.page(c).filter, .safe)
        }
    }

    /// "Select N safe" replaces the selection: a to-review item picked before is dropped, so the
    /// footer never acts on something the Safe filter hides.
    func testSelectSafeReplacesAnEarlierSelection() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        let c = Category.caches
        let safe = item("s", .safe, c), review = item("r", .review, c)
        store.load([CategoryScan(category: c, items: [safe, review])], at: now)
        store.update(c) { $0.selection.toggle(review) }
        XCTAssertEqual(store.selectedItems(c).map(\.id), ["r"])
        store.applySummaryAction(.selectSafe(1), in: c)
        XCTAssertEqual(store.selectedItems(c).map(\.id), ["s"])
        XCTAssertEqual(store.page(c).filter, .safe)
    }

    /// A group may be collapsed, so showing an item (a growth notice's View) opens its group and,
    /// past the row limit, shows every row of it.
    func testFocusOpensTheItemsGroup() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        let c = Category.caches
        let items = (0..<8).map { item("i\($0)", .safe, c) }
        store.load([CategoryScan(category: c, items: items)], at: now)
        let groups = store.groups(c)
        let target = groups.flatMap(\.rows).last!
        let group = groups.first { $0.rows.contains { $0.id == target.id } }!
        store.update(c) { $0.collapsed[group.id] = true }   // the user closed it
        store.focus(itemID: target.id, in: c)
        XCTAssertFalse(store.page(c).isCollapsed(group, at: 0))
        XCTAssertEqual(store.page(c).detail, target.id)
        let index = group.rows.firstIndex { $0.id == target.id }!
        XCTAssertEqual(store.page(c).expanded.contains(group.id), index >= PageState.rowLimit)
    }

    func testNoGroupingListStartsOpen() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        let c = Category.caches
        store.load([CategoryScan(category: c, items: [item("a", .safe, c)])], at: now)
        store.update(c) { $0.groupBy = GroupBy.none }
        let groups = store.groups(c)
        XCTAssertEqual(groups.map(\.kind), [.flat])
        XCTAssertFalse(store.page(c).isCollapsed(groups[0], at: PageState.openByDefault))
    }

    func testReviewAndShowKeptOnlyChangeTheFilter() {
        let provider = SampleScanProvider(stepDelay: 0)
        let store = SweeperStore(provider: provider)
        store.load(provider.allScans(), at: now)
        store.applySummaryAction(.review(3), in: .agentData)
        XCTAssertEqual(store.page(.agentData).filter, .review)
        XCTAssertTrue(store.selectedItems(.agentData).isEmpty)
        store.applySummaryAction(.showKept(3), in: .worktrees)
        XCTAssertEqual(store.page(.worktrees).filter, .keep)
        XCTAssertTrue(store.selectedItems(.worktrees).isEmpty)
    }
}
