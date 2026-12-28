import XCTest

/// Non-view logic of the UI: filtering, grouping, selection, footer action, confirmation gates,
/// formatting, overview totals, and the guarantee that sample data can never reach the disk.
final class UILogicTests: XCTestCase {
    private var savedLanguage: Any?

    override func setUp() {
        savedLanguage = UserDefaults.standard.object(forKey: SettingsKey.language)
        UserDefaults.standard.set("en", forKey: SettingsKey.language)
    }

    override func tearDown() {
        UserDefaults.standard.set(savedLanguage, forKey: SettingsKey.language)
    }

    private let home = "/Users/x"

    private func item(_ id: String, _ safety: Safety, category: Category = .caches, repo: String? = nil,
                      bytes: Int64 = 1_000_000, action: CleanAction? = nil, path: String? = nil, reason: String = "r") -> CleanItem {
        let p = path ?? "\(home)/.npm/_npx/\(id)"
        return CleanItem(id: id, category: category, title: id, path: p, repoPath: repo, safety: safety, reason: reason,
                         bytes: bytes, lastUsed: nil, action: safety == .keep ? nil : (action ?? .delete([p])))
    }

    // MARK: Filter

    /// Listed before sized: the sidebar must not show an item count as the category's headline.
    func testMeasuringSizesUntilTheSizesArrive() {
        var a = ScanAssembler(home: home, repoIndex: RepoIndex(repos: []))
        var x = item("x", .safe); x.bytes = nil
        var y = item("y", .safe); y.bytes = nil
        XCTAssertEqual(a.apply(.items(.sessions, [x, y]))?.measuringSizes, true)
        let sized = a.apply(.sizes(.sessions, ["x": 10, "y": 20]))
        XCTAssertEqual(sized?.measuringSizes, false)
        XCTAssertEqual(sized?.items.compactMap(\.bytes), [10, 20])

        var b = ScanAssembler(home: home, repoIndex: RepoIndex(repos: []))
        _ = b.apply(.items(.caches, [x]))
        XCTAssertEqual(b.apply(.finished(.caches))?.measuringSizes, false, "a size that never comes ends it too")
    }

    /// Last scan's sizes show at once (no spinner); the new measurement replaces them and is kept.
    func testSizeCacheShowsLastSizesUntilMeasured() {
        let cache = SizeCache(directory: nil)
        cache.replace(.sessions, with: ["x": 5, "gone": 7])
        var a = ScanAssembler(home: home, repoIndex: RepoIndex(repos: []), cache: cache)
        var x = item("x", .safe); x.bytes = nil
        var y = item("y", .safe); y.bytes = nil
        let first = a.apply(.items(.sessions, [x, y]))
        XCTAssertEqual(first?.items.first?.bytes, 5, "cached")
        XCTAssertEqual(first?.measuringSizes, true, "y has no size yet")
        _ = a.apply(.sizes(.sessions, ["x": 10, "y": 20]))
        let done = a.apply(.finished(.sessions))
        XCTAssertEqual(done?.items.compactMap(\.bytes), [10, 20])
        a.storeSizes(.sessions)
        XCTAssertEqual(cache.size("x", in: .sessions), 10)
        XCTAssertNil(cache.size("gone", in: .sessions), "no longer listed: forgotten")

        var b = ScanAssembler(home: home, repoIndex: RepoIndex(repos: []), cache: cache)
        let next = b.apply(.items(.sessions, [x, y]))
        XCTAssertEqual(next?.measuringSizes, false, "every size known from the last scan")
        XCTAssertEqual(next?.items.compactMap(\.bytes), [10, 20])
    }

    func testDefaultFilterPicksFirstNonEmptyTier() {
        XCTAssertEqual(ItemFilter.defaultFor([item("a", .safe), item("b", .review)]), .safe)
        XCTAssertEqual(ItemFilter.defaultFor([item("a", .keep), item("b", .review)]), .review)
        XCTAssertEqual(ItemFilter.defaultFor([item("a", .keep)]), .keep)
        XCTAssertEqual(ItemFilter.defaultFor([]), .all)
    }

    func testCounts() {
        let c = CategoryGrouping.counts([item("a", .safe), item("b", .safe), item("c", .review), item("d", .keep)])
        XCTAssertEqual(c[.safe], 2); XCTAssertEqual(c[.review], 1); XCTAssertEqual(c[.keep], 1); XCTAssertEqual(c[.all], 4)
    }

    // MARK: Grouping

    func testRepoGroupingFiltersRowsAndDropsGroupsWithNoMatch() {
        let scan = CategoryScan(category: .simulators, items: [
            item("s1", .review, category: .simulators, repo: "/r/demo-app"),
            item("s2", .keep, category: .simulators, repo: "/r/demo-app"),
            item("k1", .keep, category: .simulators),
            item("k2", .keep, category: .simulators),
        ], noRepoTitle: "No repo")
        let review = CategoryGrouping.groups(for: scan, filter: .review, groupBy: .repo, home: home)
        XCTAssertEqual(review.map(\.title), ["demo-app"], "an all-kept group is not under To review")
        XCTAssertEqual(review[0].rows.map(\.id), ["s1"], "rows follow the filter")
        XCTAssertEqual(review[0].allItems.count, 2)
        XCTAssertEqual(CategoryGrouping.groups(for: scan, filter: .safe, groupBy: .repo, home: home), [])
        let kept = CategoryGrouping.groups(for: scan, filter: .keep, groupBy: .repo, home: home)
        XCTAssertEqual(kept.map { $0.rows.map(\.id) }, [["s2"], ["k1", "k2"]])

        let groups = CategoryGrouping.groups(for: scan, filter: .all, groupBy: .repo, home: home)
        XCTAssertEqual(groups.map(\.title), ["demo-app", "No repo"])
        let state = PageState(category: .simulators, items: scan.items)
        XCTAssertFalse(state.isCollapsed(groups[0], at: 0), "the first three groups start open")
        XCTAssertTrue(state.isCollapsed(groups[0], at: PageState.openByDefault), "later groups start collapsed")
        var seeded = state
        XCTAssertTrue(seeded.seedDefaults(groups))
        XCTAssertFalse(seeded.seedDefaults(groups), "nothing new the second time")
        XCTAssertFalse(seeded.isCollapsed(groups[0], at: 5), "the start state does not follow a later re-sort")
        var closed = state
        closed.collapsed[groups[0].id] = true
        XCTAssertTrue(closed.isCollapsed(groups[0], at: 0), "closing a group is remembered")
        XCTAssertFalse(closed.allExpanded(groups))
        closed.setCollapsed(groups, false)
        XCTAssertTrue(closed.allExpanded(groups), "Expand all")
        closed.setCollapsed(groups, true)
        XCTAssertTrue(closed.isCollapsed(groups[0], at: 0) && closed.isCollapsed(groups[1], at: 1), "Collapse all")
    }

    /// The header counts what the filter shows; what it hides is named under the rows.
    func testGroupHeaderFollowsTheFilterAndNamesHiddenItems() {
        let scan = CategoryScan(category: .simulators, items: [
            item("r1", .review, category: .simulators, repo: "/r/huapp", bytes: 3_000_000_000),
            item("k1", .keep, category: .simulators, repo: "/r/huapp", bytes: 9_000_000_000),
            item("k2", .keep, category: .simulators, repo: "/r/huapp", bytes: 1_000_000_000),
            item("o1", .keep, category: .simulators),
        ], noRepoTitle: "No repo")
        let review = CategoryGrouping.groups(for: scan, filter: .review, groupBy: .repo, home: home)
        XCTAssertEqual(review[0].rows.map(\.id), ["r1"])
        XCTAssertEqual(review[0].shownBytes, 3_000_000_000)
        XCTAssertEqual(review[0].filteredOut.map(\.id), ["k1", "k2"])
        let amount = CategoryCopy.groupAmount(.simulators, review[0])
        XCTAssertEqual(amount, "1 simulator · " + Fmt.groupBytes(3_000_000_000))
        let line = CategoryCopy.filteredOutLine(review[0])
        XCTAssertEqual(line, "Not shown here: 2 kept · " + Fmt.groupBytes(10_000_000_000))
        XCTAssertEqual(review.count, 1, "the all-kept group is hidden")

        let all = CategoryGrouping.groups(for: scan, filter: .all, groupBy: .repo, home: home)
        XCTAssertEqual(CategoryCopy.groupAmount(.simulators, all[0]), "3 simulators · " + Fmt.groupBytes(13_000_000_000))
        XCTAssertNil(CategoryCopy.filteredOutLine(all[0]), "nothing hidden under All")
    }

    /// Every page follows the same rule: a folder-grouped page shows the size of its shown rows.
    func testFolderGroupHeaderFollowsTheFilterOnEveryPage() {
        let scan = CategoryScan(category: .caches, items: [
            item("a", .safe, bytes: 2_000_000), item("b", .review, bytes: 5_000_000),
        ])
        let safe = CategoryGrouping.groups(for: scan, filter: .safe, groupBy: .folder, home: home)
        XCTAssertEqual(CategoryCopy.groupAmount(.caches, safe[0]), Fmt.groupBytes(2_000_000))
        XCTAssertEqual(CategoryCopy.filteredOutLine(safe[0]), "Not shown here: 1 to review · " + Fmt.groupBytes(5_000_000))
    }

    /// A page with only kept items shows nothing under Safe and To review, however it is grouped.
    func testKeptOnlyPageIsEmptyUnderSafeAndToReview() {
        let scan = CategoryScan(category: .worktrees, items: [
            item("k1", .keep, category: .worktrees, repo: "/r/demo-app"),
            item("k2", .keep, category: .worktrees, repo: "/r/web-app"),
        ])
        for groupBy in GroupBy.allCases {
            for filter in [ItemFilter.safe, .review] {
                XCTAssertEqual(CategoryGrouping.groups(for: scan, filter: filter, groupBy: groupBy, home: home), [],
                               "\(filter) by \(groupBy)")
            }
            for filter in [ItemFilter.keep, .all] {
                XCTAssertEqual(CategoryGrouping.groups(for: scan, filter: filter, groupBy: groupBy, home: home).flatMap(\.rows).count, 2)
            }
        }
        XCTAssertEqual(ItemFilter.defaultFor(scan.items), .keep, "the page opens on what it has")
    }

    func testKeepFilterDropsGroupsWithoutKeptItems() {
        let scan = CategoryScan(category: .caches, items: [item("a", .safe), item("b", .keep, path: "/Users/x/Library/Caches/foo/b")])
        let groups = CategoryGrouping.groups(for: scan, filter: .keep, groupBy: .folder, home: home)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].rows.map(\.id), ["b"])
    }

    func testFolderGroupingUsesHintsThenDefaults() {
        let a = item("a", .safe, path: "/Users/x/.npm/_cacache")
        let b = item("b", .safe, path: "/Users/x/.npm/_npx/123")
        let c = item("c", .safe, path: "/Users/x/Library/Caches/ms-playwright/chromium-1")
        let d = item("d", .safe, path: "/Users/x/Library/Application Support/Claude/Cache")
        let e = item("e", .review, category: .agentData, path: "/Users/x/.agent-browser-pixel-lab")
        let f = item("f", .review, category: .agentData, path: "/Users/x/.windsurf")
        let hinted = item("h", .safe, path: "/Users/x/.npm/_npx/999")
        let scan = CategoryScan(category: .caches, items: [a, b, c, d, e, f, hinted],
                                folderHints: ["h": FolderHint(id: "custom", title: "Custom", subtitle: nil)])
        let groups = CategoryGrouping.groups(for: scan, filter: .all, groupBy: .folder, home: home)
        XCTAssertEqual(groups.map(\.title), ["npm", "Playwright", "Claude", "agent-browser", "Codeium / Windsurf", "Custom"])
        XCTAssertEqual(groups[0].rows.map(\.id), ["a", "b"])
        XCTAssertEqual(groups[0].subtitle, "~/.npm")
        XCTAssertEqual(groups[1].subtitle, "~/Library/Caches/ms-playwright")
    }

    func testNoGroupingIsOneFlatGroup() {
        let scan = CategoryScan(category: .build, items: [item("a", .safe), item("b", .keep)])
        let groups = CategoryGrouping.groups(for: scan, filter: .all, groupBy: .none, home: home)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .flat)
        XCTAssertEqual(groups[0].rows.count, 2)
    }

    func testGroupByDefaults() {
        XCTAssertEqual(GroupBy.defaultFor(.caches), .folder)
        XCTAssertEqual(GroupBy.defaultFor(.agentData), .folder)
        for c in [Category.worktrees, .simulators, .sessions, .build] { XCTAssertEqual(GroupBy.defaultFor(c), .repo) }
    }

    func testGroupBadge() {
        func g(_ items: [CleanItem]) -> DisplayGroup {
            DisplayGroup(id: "g", kind: .folder, title: "g", repo: nil, subtitle: nil, rows: items, allItems: items)
        }
        XCTAssertEqual(g([item("a", .safe), item("b", .review)]).badge.text, "1 safe")
        XCTAssertEqual(g([item("a", .review), item("b", .keep)]).badge.text, "1 to review")
        // An app-open group: the reason moves next to the title, the badge counts.
        let open = g([item("a", .keep, reason: "Cursor is open"), item("b", .keep, reason: "Cursor is open")])
        XCTAssertEqual(open.badge.text, "2 kept")
        XCTAssertEqual(open.status, "Cursor is open")
        XCTAssertEqual(g([item("a", .keep, reason: "x"), item("b", .keep, reason: "y")]).badge.text, "2 kept")
        XCTAssertNil(g([item("a", .keep, reason: "x"), item("b", .keep, reason: "y")]).status)
        XCTAssertNil(g([item("a", .safe, reason: "x"), item("b", .keep, reason: "x")]).status, "only when the whole group is kept")
    }

    // MARK: Selection

    func testKeepItemsCanNeverBeSelected() {
        var s = Selection()
        let kept = item("k", .keep)
        XCTAssertFalse(s.toggle(kept))
        XCTAssertFalse(s.contains(kept))
        s.set([kept], selected: true)
        XCTAssertTrue(s.isEmpty)
        // Even a kept item that somehow carries an action stays unselectable.
        var sneaky = kept
        sneaky.action = .delete([kept.path])
        XCTAssertFalse(sneaky.isSelectable)
        XCTAssertFalse(s.toggle(sneaky))
        XCTAssertTrue(s.items(in: [sneaky]).isEmpty)
        // An item without an action is not selectable either.
        var noAction = item("n", .safe)
        noAction.action = nil
        XCTAssertFalse(s.toggle(noAction))
    }

    func testGroupCheckboxSelectsOnlySelectableRows() {
        let rows = [item("a", .safe), item("b", .review), item("k", .keep)]
        let g = DisplayGroup(id: "g", kind: .folder, title: "g", repo: nil, subtitle: nil, rows: rows, allItems: rows)
        var s = Selection()
        XCTAssertEqual(s.state(of: g), .off)
        s.toggle(group: g)
        XCTAssertEqual(s.ids, ["a", "b"])
        XCTAssertEqual(s.state(of: g), .on)
        s.toggle(rows[0])
        XCTAssertEqual(s.state(of: g), .mixed)
        s.toggle(group: g)
        XCTAssertEqual(s.state(of: g), .on)
        s.toggle(group: g)
        XCTAssertTrue(s.isEmpty)
    }

    func testAllKeptGroupCheckboxDoesNothing() {
        let rows = [item("k1", .keep), item("k2", .keep)]
        let g = DisplayGroup(id: "g", kind: .noRepo, title: "g", repo: nil, subtitle: nil, rows: rows, allItems: rows)
        var s = Selection()
        s.toggle(group: g)
        XCTAssertTrue(s.isEmpty)
        XCTAssertEqual(s.state(of: g), .off)
    }

    @MainActor
    func testNothingIsSelectedByDefault() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        store.apply(.finished(CategoryScan(category: .caches, items: [item("a", .safe), item("b", .review), item("k", .keep)])))
        XCTAssertTrue(store.selectedItems(.caches).isEmpty)
        store.requestClean(.caches)
        XCTAssertNil(store.confirm)
    }

    /// Fast growth / a growth notice opens the item where it can be seen: no filter, its group open
    /// with every row (the item is past the first six here), its detail open, scrolled to and highlighted.
    @MainActor
    func testFocusOpensTheItemsGroupAndScrollsToIt() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        var items = (1...8).map { item("s\($0)", .safe, bytes: Int64(100 - $0)) }
        items.append(item("k", .keep, bytes: 1))
        store.apply(.finished(CategoryScan(category: .caches, items: items)))
        let start = store.page(.caches)
        XCTAssertNotEqual(start.filter, .all, "kept item hidden by the default filter")
        if let g = store.groups(.caches).first {
            store.update(.caches) { $0.collapsed[g.id] = true }
        }

        store.focus(itemID: "k", in: .caches)
        let page = store.page(.caches)
        XCTAssertEqual(page.filter, .all)
        XCTAssertEqual(page.detail, "k")
        let g = store.groups(.caches).first { $0.rows.contains { $0.id == "k" } }
        XCTAssertNotNil(g)
        if let g {
            XCTAssertFalse(page.isCollapsed(g, at: 0))
            XCTAssertTrue(page.expanded.contains(g.id), "shows every row, not the first \(PageState.rowLimit)")
        }
        XCTAssertEqual(store.scrollTarget, .init(category: .caches, itemID: "k", title: "k"))
        XCTAssertEqual(store.highlighted, "k")
    }

    /// Opened before the category's first scan: no group yet. `reveal`, run by the page when the scan
    /// lands, opens it then.
    @MainActor
    func testRevealOpensTheGroupOnceTheScanArrives() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        store.focus(itemID: "k", in: .caches)
        XCTAssertTrue(store.page(.caches).expanded.isEmpty, "nothing scanned yet")
        XCTAssertEqual(store.scrollTarget?.itemID, "k")
        XCTAssertNil(store.highlighted, "highlighted when the scan lists it, not before")

        var items = (1...8).map { item("s\($0)", .safe, bytes: Int64(100 - $0)) }
        items.append(item("k", .keep, bytes: 1))
        store.apply(.finished(CategoryScan(category: .caches, items: items)))
        XCTAssertEqual(store.page(.caches).filter, .all, "kept from the click")
        store.reveal(itemID: "k", in: .caches)
        let g = store.groups(.caches).first { $0.rows.contains { $0.id == "k" } }
        XCTAssertNotNil(g)
        if let g { XCTAssertTrue(store.page(.caches).expanded.contains(g.id)) }
        XCTAssertEqual(store.highlighted, "k")

        store.route = .category(.simulators)
        XCTAssertNil(store.scrollTarget, "leaving the page drops the row it was waiting for")
    }

    /// The page waits for an item only while a scan may still list it: not when nothing scans the
    /// category (it would say "opens here when the scan finishes" for good), nor after the scan is done.
    @MainActor
    func testAwaitsScanOnlyWhileAScanMayListTheItem() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        store.focus(itemID: "k", in: .caches)
        XCTAssertFalse(store.awaitsScan(.caches), "no scan running: nothing will list it")

        store.beginScan([.caches])
        XCTAssertTrue(store.awaitsScan(.caches))
        let others = (1...3).map { item("s\($0)", .safe, bytes: 10) }
        store.apply(.finished(CategoryScan(category: .caches, items: others)))
        XCTAssertTrue(store.awaitsScan(.caches), "listed, sizes still coming: not complete yet")
        var done = CategoryScan(category: .caches, items: others)
        done.complete = true
        store.apply(.finished(done))
        XCTAssertFalse(store.awaitsScan(.caches), "the scan is done and the item is not in it")
        store.apply(.completed(Date()))
        XCTAssertFalse(store.awaitsScan(.build), "a scan of other categories ended without it")
    }

    func testPruneDropsItemsThatBecameKept() {
        var s = Selection()
        s.set([item("a", .safe), item("b", .review)], selected: true)
        s.prune(to: [item("a", .keep), item("b", .review)])
        XCTAssertEqual(s.ids, ["b"])
    }

    func testColumnSortCyclesAndOrders() {
        // every page starts sorted: largest first, worktrees longest idle first
        XCTAssertEqual(ColumnSort.defaultFor(.simulators), ColumnSort(column: .size, ascending: false))
        XCTAssertEqual(ColumnSort.defaultFor(.sessions), ColumnSort(column: .size, ascending: false))
        XCTAssertEqual(ColumnSort.defaultFor(.worktrees), ColumnSort(column: .idle, ascending: false))
        XCTAssertEqual(PageState(category: .caches, items: []).sort, ColumnSort(column: .size, ascending: false))
        // clicking the active column toggles its direction; another column starts at its natural direction
        let s1 = ColumnSort.defaultFor(.caches)
        let s2 = ColumnSort.next(after: s1, clicking: .size)
        XCTAssertEqual(s2, ColumnSort(column: .size, ascending: true))
        XCTAssertEqual(ColumnSort.next(after: s2, clicking: .size), s1)
        XCTAssertEqual(ColumnSort.next(after: s1, clicking: .name), ColumnSort(column: .name, ascending: true))
        XCTAssertEqual(ColumnSort.next(after: s1, clicking: .lastUsed), ColumnSort(column: .lastUsed, ascending: false))

        func item(_ t: String, _ b: Int64?, _ d: Double?, _ s: Safety) -> CleanItem {
            CleanItem(id: t, category: .caches, title: t, path: "/x/\(t)", repoPath: nil, safety: s, reason: "",
                      bytes: b, lastUsed: d.map { Date(timeIntervalSince1970: $0) }, action: nil)
        }
        let items = [item("b10", 5, 300, .keep), item("a2", nil, 100, .safe), item("b9", 9, nil, .review), item("c", 1, 200, .safe)]
        let t = { (s: ColumnSort) in s.sorted(items).map(\.title) }
        XCTAssertEqual(t(.init(column: .size, ascending: false)), ["b9", "b10", "c", "a2"])     // unknown size last
        XCTAssertEqual(t(.init(column: .size, ascending: true)), ["c", "b10", "b9", "a2"])      // still last
        XCTAssertEqual(t(.init(column: .name, ascending: true)), ["a2", "b9", "b10", "c"])      // natural number order
        XCTAssertEqual(t(.init(column: .lastUsed, ascending: false)), ["b10", "c", "a2", "b9"])
        XCTAssertEqual(t(.init(column: .idle, ascending: false)), ["a2", "c", "b10", "b9"])     // oldest first
        XCTAssertEqual(t(.init(column: .safety, ascending: true)), ["a2", "c", "b9", "b10"])    // stable within a tier
    }

    // MARK: Overview trend (artboard 1c)

    func testCardTrendWording() {
        UserDefaults.standard.set("en", forKey: SettingsKey.language)
        let up = CardTrend.make(series: [112e9, 120e9], current: 140e9, hasBytes: true, category: .simulators)
        XCTAssertEqual(up?.direction, .up)
        XCTAssertEqual(up?.text, "↑ \(Fmt.bytes(28_000_000_000)) in 14 days")
        XCTAssertEqual(CardTrend.make(series: [6.5e9, 6.5e9], current: 6.5e9, hasBytes: true, category: .agentData)?.direction, .flat)
        let wt = CardTrend.make(series: [38, 30], current: 0, hasBytes: false, category: .worktrees)
        XCTAssertEqual(wt, CardTrend(direction: .down, text: "↓ 38 worktrees in 14 days"))
        XCTAssertNil(CardTrend.make(series: [], current: 5, hasBytes: true, category: .caches))
    }

    func testFreeSeriesEndsWithLiveReadingAndKeepsRange() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let samples = [TrendSample(date: now.addingTimeInterval(-8 * 86_400), freeBytes: 40_000_000_000),
                       TrendSample(date: now.addingTimeInterval(-2 * 86_400), freeBytes: 30_000_000_000),
                       TrendSample(date: now.addingTimeInterval(-3600), freeBytes: 21_000_000_000)]
        let week = TrendMath.freeSeries(samples, live: 19_800_000_000, range: .week, now: now)
        XCTAssertEqual(week.map(\.gb), [30, 21, 19.8])
        XCTAssertEqual(TrendMath.freeChange(week)!, -10.2, accuracy: 0.001)
        XCTAssertEqual(TrendMath.freeSeries(samples, live: nil, range: .day, now: now).count, 1)
    }

    @MainActor func testCleanupRunsAndOpeningHistoryAtAMarker() {
        let provider = SampleScanProvider(stepDelay: 0)
        let runs = CleanupRun.make(provider.recentHistory())
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].entries.count, 42)
        let marker = CleanupMarker.make(provider.recentHistory())[0]
        let s = SweeperStore(provider: provider)
        s.openHistory(at: marker.date)
        XCTAssertTrue(s.showingHistory)
        XCTAssertEqual(s.historyFocus, runs[0].minute, "the marker opens the history at its own run")
        s.closeHistory()
        XCTAssertFalse(s.showingHistory)
        s.openHistory()
        XCTAssertNil(s.historyFocus)
    }

    /// An enabled category whose results were dropped is scanned again when its page opens,
    /// not shown as "Nothing found" (seen once with iOS Simulators).
    @MainActor func testOpeningAnEmptyEnabledCategoryScansIt() {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.load(provider.allScans(), at: Date())
        s.ensureScanned(.simulators)
        XCTAssertFalse(s.isPending(.simulators), "results present: nothing to do")

        s.categoryToggled(.simulators, on: false)      // drops its results
        XCTAssertTrue(s.scan(.simulators).items.isEmpty)
        s.ensureScanned(.simulators)
        XCTAssertTrue(s.isPending(.simulators), "still enabled: scanned again")
    }

    func testChartHoverPicksNearestSample() {
        let t = Date(timeIntervalSince1970: 0)
        let pts = [0, 3, 6].map { TrendMath.Point(date: t.addingTimeInterval(Double($0) * 3600), gb: Double($0)) }
        XCTAssertEqual(TrendMath.nearest(pts, to: t.addingTimeInterval(4 * 3600))?.gb, 3)
        XCTAssertEqual(TrendMath.nearest(pts, to: t.addingTimeInterval(99 * 3600))?.gb, 6)
        XCTAssertNil(TrendMath.nearest([], to: t))
    }

    func testTrendStoreKeepsThirtyDaysAndSamplesEveryQuarterHour() {
        let t0 = Date(timeIntervalSince1970: 0)
        let store = TrendStore(url: nil, seed: [TrendSample(date: t0, freeBytes: 1)])
        XCTAssertFalse(store.needsPeriodicSample(now: t0.addingTimeInterval(600)))
        XCTAssertTrue(store.needsPeriodicSample(now: t0.addingTimeInterval(900)))
        store.append(TrendSample(date: t0.addingTimeInterval(31 * 86_400), freeBytes: 2))
        XCTAssertEqual(store.samples.map(\.freeBytes), [2])
    }

    func testCleanupMarkersGroupRunsByMinute() {
        UserDefaults.standard.set("en", forKey: SettingsKey.language)
        let markers = CleanupMarker.make(SampleScanProvider(stepDelay: 0).recentHistory())
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(markers[0].count, 42)
        XCTAssertEqual(markers[0].label, "cleaned 38 worktrees")
    }

    @MainActor func testFolderChangesMarkCategoriesUntilRescanned() {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.noteChange(.build)
        XCTAssertTrue(s.changed.isEmpty, "never scanned: nothing to be out of date")
        s.load(provider.allScans(), at: Date())
        s.noteChange(.build)
        XCTAssertNotNil(s.changed[.build])
        s.beginScan([.build])
        s.noteChange(.caches)
        XCTAssertNotNil(s.changed[.caches], "other categories still report changes")
        s.apply(.finished(s.scan(.build)))
        XCTAssertNil(s.changed[.build], "a fresh scan clears the mark")
        // Each completed scan leaves a sample with category totals for the sparklines.
        XCTAssertNotNil(s.trendSamples.last?.categoryValues?[TrendMath.key(.simulators, bytes: false)])
    }

    /// A category can switch between sized and counted (simulator sizes unknown on a later scan):
    /// a counted card must never subtract a byte total, which read as "↓ 142145028075 simulators".
    func testCategorySeriesKeepsBytesAndCountsApart() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let samples = [
            TrendSample(date: now.addingTimeInterval(-3 * 86_400), freeBytes: 1,
                        categoryValues: [TrendMath.key(.simulators, bytes: true): 142e9, TrendMath.key(.simulators, bytes: false): 30]),
            TrendSample(date: now.addingTimeInterval(-86_400), freeBytes: 1,
                        categoryValues: [TrendMath.key(.simulators, bytes: false): 25]),
            // Written before the split: one value of unknown unit, ignored.
            TrendSample(date: now.addingTimeInterval(-2 * 86_400), freeBytes: 1, categoryValues: [Category.simulators.rawValue: 9e9]),
        ]
        XCTAssertEqual(TrendMath.categorySeries(samples, .simulators, bytes: false, now: now), [30, 25])
        XCTAssertEqual(TrendMath.categorySeries(samples, .simulators, bytes: true, now: now), [142e9])
        UserDefaults.standard.set("en", forKey: SettingsKey.language)
        let t = CardTrend.make(series: [30, 25], current: 21, hasBytes: false, category: .simulators)
        XCTAssertEqual(t?.text, "↓ 9 simulators in 14 days")
    }

    func testScanAgeWording() {
        UserDefaults.standard.set("vi", forKey: SettingsKey.language)
        let t = Date(timeIntervalSince1970: 100_000)
        XCTAssertEqual(ScanAge.text(t, now: t.addingTimeInterval(20)), "vừa xong")
        XCTAssertEqual(ScanAge.text(t, now: t.addingTimeInterval(12 * 60)), "12 phút trước")
        XCTAssertEqual(ScanAge.text(t, now: t.addingTimeInterval(2 * 3600 + 5)), "2 giờ trước")
    }

    @MainActor func testScanProgressAndCleanBlockedWhileScanning() {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.load(provider.allScans(), at: Date())
        XCTAssertFalse(s.isScanning)
        XCTAssertNil(s.headerProgress)

        s.beginScan(s.categories)
        XCTAssertTrue(s.isScanning)
        XCTAssertEqual(s.scanProgress.done, 0)
        XCTAssertEqual(s.scanProgress.total, s.categories.count, "the sample turns every category on, your files included")
        XCTAssertTrue(s.isPending(.caches))

        s.apply(.finished(s.scan(.caches)))
        XCTAssertFalse(s.isPending(.caches))
        XCTAssertTrue(s.isPending(.sessions))
        XCTAssertEqual(s.scanProgress.done, 1)
        XCTAssertEqual(s.headerProgress ?? -1, 1.0 / Double(s.categories.count), accuracy: 0.0001)

        // No confirmation sheet while the lists are still changing.
        s.requestSafeClean()
        XCTAssertNil(s.confirm)
        s.update(.sessions) { $0.selection.set(s.scan(.sessions).items.filter(\.isSelectable), selected: true) }
        s.requestClean(.sessions)
        XCTAssertNil(s.confirm)

        s.apply(.completed(Date()))
        XCTAssertFalse(s.isScanning)
        XCTAssertFalse(s.isPending(.sessions))
        XCTAssertNil(s.headerProgress)
        s.requestSafeClean()
        XCTAssertNotNil(s.confirm)
    }

    @MainActor
    func testStoreAppliesScansAndPrunesSelectionOnRescan() {
        let store = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        store.apply(.finished(CategoryScan(category: .caches, items: [item("a", .safe), item("b", .safe)])))
        store.update(.caches) { $0.selection.set(store.scan(.caches).items, selected: true) }
        XCTAssertEqual(store.selectedItems(.caches).map(\.id), ["a", "b"])
        store.apply(.finished(CategoryScan(category: .caches, items: [item("a", .keep), item("b", .safe)])))
        XCTAssertEqual(store.selectedItems(.caches).map(\.id), ["b"])
        store.requestClean(.caches)
        XCTAssertEqual(store.confirm?.items.map(\.id), ["b"])
    }

    // MARK: Footer

    func testFooterActionFollowsConsequence() {
        let sim = item("s", .review, category: .simulators, action: .simctlDelete(udid: UUID().uuidString))
        XCTAssertEqual(FooterAction.make(category: .simulators, selected: [sim]).style, .danger)
        XCTAssertEqual(FooterAction.make(category: .simulators, selected: [sim]).title, "Delete 1 simulator…")
        let trash = item("t", .safe, category: .sessions, action: .trash(["/Users/x/a"]))
        XCTAssertEqual(FooterAction.make(category: .sessions, selected: [trash, trash]).title, "Move 2 items to Trash…")
        let left = item("l", .review, category: .worktrees, action: .trash(["/Users/x/l"]))
        XCTAssertEqual(FooterAction.make(category: .worktrees, selected: [left]).title, "Move 1 item to Trash…")
        XCTAssertFalse(ConfirmModel(items: [left]).bulkNote.contains("git-ignored"))
        XCTAssertEqual(FooterAction.make(category: .worktrees, selected: []).title, "Remove worktrees")
        XCTAssertEqual(FooterAction.make(category: .caches, selected: [item("a", .safe)]).title, "Delete 1 item…")
        XCTAssertEqual(FooterAction.make(category: .caches, selected: [item("a", .safe)]).style, .accent)
        XCTAssertTrue(FooterAction.make(category: .caches, selected: [item("a", .safe)]).title.hasSuffix("…"))
    }

    // MARK: Confirmation gates

    func testBulkSheetHasNoGateButNeedsItems() {
        var m = ConfirmModel(items: [item("a", .safe), item("t", .safe, category: .sessions, action: .trash(["/Users/x/t"]))])
        XCTAssertEqual(m.kind, .bulk)
        XCTAssertTrue(m.required.isEmpty)
        XCTAssertTrue(m.canConfirm)
        m.set(.agentRelogin, true)   // not required → ignored
        XCTAssertTrue(m.acknowledged.isEmpty)
        XCTAssertFalse(ConfirmModel(items: []).canConfirm)
    }

    func testSimulatorSheetLockedUntilAcknowledged() {
        var m = ConfirmModel(items: [item("s", .review, category: .simulators, action: .simctlDelete(udid: UUID().uuidString))])
        XCTAssertEqual(m.kind, .simulators)
        XCTAssertEqual(m.required, [.permanentSimulatorDelete])
        XCTAssertFalse(m.canConfirm, "locked until the checkbox is ticked")
        m.set(.permanentSimulatorDelete, true)
        XCTAssertTrue(m.canConfirm)
        m.set(.permanentSimulatorDelete, false)
        XCTAssertFalse(m.canConfirm)
        XCTAssertEqual(m.ackText(.permanentSimulatorDelete), "I understand this simulator will be deleted permanently")
    }

    func testAgentSheetLockedUntilAcknowledged() {
        var m = ConfirmModel(items: [item("a", .review, category: .agentData, action: .trash(["/Users/x/.agent-browser"]))])
        XCTAssertEqual(m.kind, .agentData)
        XCTAssertFalse(m.canConfirm)
        m.set(.agentRelogin, true)
        XCTAssertTrue(m.canConfirm)
    }

    func testMixedSelectionNeedsEveryGate() {
        var m = ConfirmModel(items: [item("s", .review, category: .simulators, action: .simctlDelete(udid: UUID().uuidString)),
                                     item("a", .review, category: .agentData, action: .trash(["/Users/x/.ollama"]))])
        XCTAssertEqual(m.required, [.permanentSimulatorDelete, .agentRelogin])
        m.set(.permanentSimulatorDelete, true)
        XCTAssertFalse(m.canConfirm)
        m.set(.agentRelogin, true)
        XCTAssertTrue(m.canConfirm)
    }

    func testConfirmModelDropsKeptItems() {
        var sneaky = item("k", .keep)
        sneaky.action = .delete([sneaky.path])
        let m = ConfirmModel(items: [sneaky, item("a", .safe)])
        XCTAssertEqual(m.items.map(\.id), ["a"])
        XCTAssertFalse(ConfirmModel(items: [sneaky]).canConfirm)
    }

    /// Squash-merged and detached worktrees name no branch in their action: theirs is never deleted.
    func testBranchNoteSaysWhatIsDeleted() {
        func wt(_ id: String, _ branch: String?) -> CleanItem {
            item(id, .safe, category: .worktrees, action: .gitWorktreeRemove(repo: "/r", path: "/w/\(id)", branch: branch))
        }
        func fate(_ items: [CleanItem], on: Bool = true) -> ConfirmModel.BranchFate {
            ConfirmModel(items: items, deletesMergedBranches: on).branchFate
        }
        XCTAssertEqual(fate([wt("a", "x")], on: false), .kept)
        XCTAssertEqual(fate([wt("a", "x"), wt("b", "y")]), .deleted)
        XCTAssertEqual(fate([wt("a", nil)]), .kept)
        XCTAssertEqual(fate([wt("a", "x"), wt("b", nil), item("c", .safe)]), .someDeleted)
        XCTAssertEqual(ConfirmModel.Consequence.worktree.note(branches: .someDeleted), "Some branches deleted · .env, node_modules lost")
    }

    func testBulkSectionsGroupByConsequence() {
        let m = ConfirmModel(items: [
            item("cacache", .safe, path: "/Users/x/.npm/_cacache"),
            item("npx1", .safe, path: "/Users/x/.npm/_npx/1"),
            item("t1", .safe, category: .sessions, repo: "/r/app", action: .trash(["/Users/x/.claude/projects/a"])),
            item("t2", .safe, category: .sessions, repo: "/r/app", action: .trash(["/Users/x/.claude/projects/b"])),
        ])
        let sections = m.bulkSections(home: home)
        XCTAssertEqual(sections.map(\.consequence), [.delete, .trash])
        XCTAssertEqual(sections[0].lines.count, 1, "both npm items share the ~/.npm folder")
        XCTAssertEqual(sections[0].bytes, 2_000_000)
        XCTAssertEqual(sections[1].lines.first?.subtitle, "app 2")
        XCTAssertFalse(m.bulkNote.contains("Trash"), "said once, in the line under the title")
        XCTAssertEqual(m.trashBytes, 2_000_000)
        XCTAssertEqual(m.reclaimLine, "You'll get back about 2 MB now, 2 MB more when you empty the Trash.")
        XCTAssertEqual(ConfirmModel(items: [item("only", .safe)]).reclaimLine, "You'll get back about 1 MB now.")
        XCTAssertEqual(m.confirmTitle, "Clean 4 MB")
    }

    // MARK: Formatting

    func testByteFormattingFollowsLanguage() {
        XCTAssertEqual(Fmt.bytes(30_200_000_000, vietnamese: true), "30,2 GB")
        XCTAssertEqual(Fmt.bytes(30_200_000_000, vietnamese: false), "30.2 GB")
        XCTAssertEqual(Fmt.bytes(140_000_000_000, vietnamese: false), "140 GB")
        XCTAssertEqual(Fmt.bytes(442_000_000, vietnamese: false), "442 MB")
        XCTAssertEqual(Fmt.bytes(1_000_000_000, vietnamese: true), "1,0 GB")
        XCTAssertEqual(Fmt.bytes(0), "0 MB")
        XCTAssertEqual(Fmt.bytes(nil), "—")
        XCTAssertEqual(Fmt.groupBytes(600_000_000, vietnamese: true), "0,6 GB")
        XCTAssertEqual(Fmt.groupBytes(13_000_000, vietnamese: true), "13 MB")
        XCTAssertEqual(Fmt.diskBytes(20_000_000_000), "20 GB")
        XCTAssertEqual(Fmt.diskBytes(50_200_000_000), "50 GB")
    }

    func testRelativeDates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(Fmt.relative(now, now: now, vietnamese: true), "Hôm nay")
        XCTAssertEqual(Fmt.relative(now.addingTimeInterval(-86_400), now: now, vietnamese: false), "Yesterday")
        XCTAssertEqual(Fmt.relative(now.addingTimeInterval(-2 * 86_400), now: now, vietnamese: true), "2 ngày trước")
        XCTAssertEqual(Fmt.relative(now.addingTimeInterval(-92 * 86_400), now: now, vietnamese: true), "3 tháng trước")
        XCTAssertEqual(Fmt.relative(now.addingTimeInterval(-730 * 86_400), now: now, vietnamese: false), "2 years ago")
        XCTAssertEqual(Fmt.relative(nil), "—")
        XCTAssertEqual(Fmt.idle(now.addingTimeInterval(-17 * 86_400), now: now, vietnamese: true), "17 ngày")
        XCTAssertEqual(Fmt.abbreviate("/Users/x/.npm", home: "/Users/x"), "~/.npm")
        XCTAssertEqual(Fmt.abbreviate("/Users/xy/.npm", home: "/Users/x"), "/Users/xy/.npm")
    }

    // MARK: Overview

    func testOverviewTotalsMatchTheDesign() {
        let sample = SampleScanProvider(stepDelay: 0)
        let scans = Dictionary(uniqueKeysWithValues: sample.allScans().map { ($0.category, $0) })
        let stats = OverviewStats(scans: scans, categories: Category.allCases)
        XCTAssertEqual(stats.safeCount, 279, "47 caches + 229 sessions + 3 build")
        XCTAssertEqual(stats.reviewCount, 29, "22 simulators + 7 agent data")
        XCTAssertEqual(Fmt.bytes(stats.safeBytes, vietnamese: true), "30,2 GB")
        XCTAssertTrue(stats.safeCleanItems.allSatisfy { $0.category != .simulators && $0.category != .agentData })
        XCTAssertEqual(stats.card(.simulators)?.itemCount, 44)
        XCTAssertEqual(stats.card(.simulators)?.badge.text, "22 to review")
        XCTAssertEqual(stats.card(.worktrees)?.headline, Fmt.bytes(stats.card(.worktrees)!.totalBytes), "sized like the others")
        XCTAssertEqual(stats.card(.worktrees)?.badge.text, "10 kept")
        XCTAssertEqual(stats.card(.sessions)?.safeCount, 229)
    }

    func testHistoryLinesGroupARun() {
        let lines = HistoryLine.lines(from: SampleScanProvider(stepDelay: 0).recentHistory())
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].text.hasPrefix("38 · "))
        XCTAssertEqual(lines[0].actionLabel, "git worktree remove")
        XCTAssertEqual(lines[1].actionLabel, "git worktree prune")
    }

    // MARK: Sample data never reaches the disk

    func testSamplePathsDoNotExist() {
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: SampleScanProvider.sampleHome))
        for scan in SampleScanProvider(stepDelay: 0).allScans() {
            for it in scan.items {
                for p in it.action?.paths ?? [] where p != it.repoPath {
                    XCTAssertTrue(p.hasPrefix(SampleScanProvider.sampleHome + "/"), "\(p) must live under the sample home")
                    XCTAssertFalse(fm.fileExists(atPath: p), p)
                }
                if it.safety == .keep { XCTAssertNil(it.action, "kept sample items carry no action: \(it.title)") }
            }
        }
    }

    func testExecutorRefusesEverySampleItem() throws {
        let env = try TestEnv()
        defer { env.cleanup() }
        final class NeverRunner: CommandRunning {
            var calls = 0
            func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
                calls += 1
                return ShellResult(out: "", err: "refused in test", code: 1)
            }
        }
        let ops = RecordingFileOps()
        let runner = NeverRunner()
        // The real HOME as policy root: the same allowlist the app would use.
        let executor = Executor(policy: ExecutorPolicy(home: NSHomeDirectory(), projectFolders: [SampleScanProvider.sources]),
                                rechecker: DefaultRechecker(idleDays: 7, runner: runner),
                                runningApps: FakeRunningApps(), history: env.history, runner: runner, fileOps: ops, isRoot: { false })
        let items = SampleScanProvider(stepDelay: 0).allScans().flatMap(\.items)
        let outcomes = executor.execute(items, trigger: .manual)
        XCTAssertEqual(outcomes.count, items.count)
        XCTAssertTrue(outcomes.allSatisfy { $0.result == .skipped }, outcomes.filter { $0.result != .skipped }.map(\.item.title).joined(separator: ", "))
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertFalse(runner.calls > 0 && outcomes.contains { $0.result == .done })
    }

    func testShortPathStartsAtTheProjectFolder() {
        let home = "/Users/me"
        XCTAssertEqual(Fmt.shortPath("/Volumes/External/code/pixel-lab/.claude/worktrees/storefront-sdk-setup-ba0e17",
                                     project: "/Volumes/External/code/pixel-lab", home: home),
                       "…/pixel-lab/.claude/worktrees/storefront-sdk-setup-ba0e17")
        XCTAssertEqual(Fmt.shortPath("/Users/me/code/app/.claude/worktrees/x", project: "/Users/me/code/app", home: home),
                       "…/app/.claude/worktrees/x")
        XCTAssertEqual(Fmt.shortPath("/Users/me/app/.claude/worktrees/x", project: "/Users/me/app", home: home),
                       "~/app/.claude/worktrees/x", "a project right in home is already short")
        XCTAssertEqual(Fmt.shortPath("/Users/me/.npm/_cacache", project: nil, home: home), "~/.npm/_cacache")
        XCTAssertEqual(Fmt.shortPath("/opt/other/x", project: "/Volumes/External/code/pixel-lab", home: home), "/opt/other/x")
    }

    func testDeletedTagReplacesTheReasonInTheRow() {
        let item = CleanItem(id: "t", category: .sessions, title: "rpg-luong-a", path: "/Users/me/.claude/projects/x",
                             repoPath: "/Volumes/External/code/coffee-shop", safety: .safe,
                             reason: "Worktree deleted · /Volumes/External/code/coffee-shop/.claude/worktrees/rpg-luong-a",
                             bytes: nil, lastUsed: nil, action: .trash(["/Users/me/.claude/projects/x"]), tag: "Deleted")
        XCTAssertEqual(RowLine.detail(item, detail: nil, home: "/Users/me"), "…/coffee-shop/.claude/worktrees/rpg-luong-a")
        var untagged = item; untagged.tag = nil
        XCTAssertEqual(RowLine.detail(untagged, detail: nil, home: "/Users/me"),
                       "Worktree deleted · …/coffee-shop/.claude/worktrees/rpg-luong-a")
    }

    func testGitProviderAndRepoName() {
        XCTAssertEqual(GitProvider(remote: "github.com/acme/flowkit"), .github)
        XCTAssertEqual(GitProvider(remote: "gitlab.com/a/b"), .gitlab)
        XCTAssertEqual(GitProvider(remote: "gitlab.example.org/a/b"), .gitlab)
        XCTAssertEqual(GitProvider(remote: "bitbucket.org/team/repo"), .bitbucket)
        XCTAssertEqual(GitProvider(remote: "git.example.com/a/b"), .other)
        XCTAssertEqual(GitProvider.repoName("github.com/acme/flowkit"), "flowkit")
        XCTAssertEqual(GitProvider.repoName("bitbucket.org/team/repo.git"), "repo")
    }

    func testWorktreeTableHasSizeAndNoRepeatedStatus() {
        XCTAssertEqual(CategoryCopy.columns(.worktrees).map(\.0), [.name, .reason, .size, .idle, .safety])
        let item = CleanItem(id: "w", category: .worktrees, title: "fervent-wu", path: "/r/.claude/worktrees/fervent-wu",
                             repoPath: "/r", safety: .safe, reason: "Clean, merged", bytes: 1, lastUsed: nil, action: nil)
        XCTAssertEqual(RowLine.detail(item, detail: nil, home: "/Users/me", reasonColumn: true), "", "no branch: no line")
        XCTAssertEqual(RowLine.detail(item, detail: "claude/x", home: "/Users/me", reasonColumn: true), "claude/x")
    }

    @MainActor func testClosingSettingsRunsItsRescans() {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.load(provider.allScans(), at: Date())
        var closed = 0
        s.onSettingsClosed = { closed += 1 }
        s.openSettings()
        XCTAssertTrue(s.showingSettings)
        s.closeSettings()
        s.closeSettings()
        XCTAssertFalse(s.showingSettings)
        XCTAssertEqual(closed, 1, "once per close")
    }
    /// Category page header: when that category was last read, tinted once it is old or changed.
    func testCategoryScanNote() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(CategoryCopy.scanNote(scannedAt: nil, changed: false, now: now), "never scanned")
        let fresh = CategoryCopy.scanNote(scannedAt: now.addingTimeInterval(-12 * 60), changed: false, now: now)
        XCTAssertEqual(fresh?.text, "Scanned 12 min ago")
        XCTAssertEqual(fresh?.stale, false)
        XCTAssertEqual(CategoryCopy.scanNote(scannedAt: now.addingTimeInterval(-31 * 60), changed: false, now: now)?.stale, true,
                       "past 30 minutes")
        let changed = CategoryCopy.scanNote(scannedAt: now.addingTimeInterval(-60), changed: true, now: now)
        XCTAssertEqual(changed?.text, "Scanned 1 min ago · changed since")
        XCTAssertEqual(changed?.stale, true)
    }

    /// A partial rescan dates only the categories it read, with the store's clock.
    @MainActor func testScannedAtUsesTheStoreClockPerCategory() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let s = SweeperStore(provider: SampleScanProvider(stepDelay: 0), now: { clock })
        s.apply(.finished(CategoryScan(category: .caches, items: [])))
        clock = clock.addingTimeInterval(600)
        s.apply(.finished(CategoryScan(category: .build, items: [])))
        XCTAssertEqual(s.scannedAt[.caches], Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(s.scannedAt[.build], clock)
        XCTAssertNil(s.scannedAt[.worktrees])
        s.categoryToggled(.caches, on: false)
        XCTAssertNil(s.scannedAt[.caches], "a category turned off has no scan time")
    }
}
