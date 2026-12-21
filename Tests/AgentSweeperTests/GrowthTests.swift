import XCTest

/// Growth watching (SPEC §9.2): the ledger, the rules, the notice policy, and the size walk.
final class GrowthTests: ScannerTestCase {
    private let gb = GrowthDetector.gb
    private let day = GrowthDetector.day
    private let th = GrowthThresholds()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func data(_ series: [String: [(Double, Int64)]], category c: Category = .worktrees, isNew: Set<String> = [],
                      now: Date) -> LedgerData {
        var d = LedgerData()
        for (id, pts) in series {
            d.items[id] = LedgerEntry(category: c.rawValue, title: id,
                                      points: pts.map { SizePoint(t: now.addingTimeInterval(-$0.0 * 3600), b: $0.1) }.sorted { $0.t < $1.t },
                                      isNew: isNew.contains(id), profile: nil)
        }
        return d
    }

    // MARK: Walk

    /// Sizes are what a file takes on disk: a sparse 3 GB file is not a big file.
    func testMeasureCountsAllocatedBytesAndBigFiles() throws {
        let dir = try env.mkdir(env.base + "/item")
        let sparse = dir + "/build/sparse.bin"
        try env.mkdir(dir + "/build")
        XCTAssertTrue(FileManager.default.createFile(atPath: sparse, contents: nil))
        let h = try FileHandle(forWritingTo: URL(fileURLWithPath: sparse))
        try h.truncate(atOffset: 3 * UInt64(gb))
        try h.close()
        try Data(count: 3_000_000).write(to: URL(fileURLWithPath: dir + "/build/real.bin"))
        try Data(count: 200_000).write(to: URL(fileURLWithPath: dir + "/small.txt"))

        let m = FS.measure(dir, bigFileMin: 1_000_000)
        XCTAssertLessThan(m.bytes, 10_000_000, "the sparse file takes almost nothing")
        XCTAssertEqual(m.bytes, FS.allocatedSize(dir))
        XCTAssertEqual(m.bigFiles.map { ($0.path as NSString).lastPathComponent }, ["real.bin"])
        XCTAssertEqual(m.children.first?.name, "build")
    }

    // MARK: Ledger

    func testLedgerKeepsHoursThenDaysFor30Days() {
        let pts = stride(from: 0.0, to: 40 * 24, by: 0.25).map { SizePoint(t: t0.addingTimeInterval(-$0 * 3600), b: 1) }
        let c = LedgerData.compact(pts, now: t0)
        XCTAssertEqual(c.filter { $0.t >= t0.addingTimeInterval(-48 * 3600) }.count, 49, "one an hour for 48 h")
        XCTAssertLessThanOrEqual(c.count, 49 + 30)
        XCTAssertGreaterThanOrEqual(c.first!.t, t0.addingTimeInterval(-30 * day))
    }

    func testFirstScanIsNotNewItems() {
        var d = LedgerData()
        d.record(.worktrees, sizes: ["a": 9 * gb], titles: [:], profiles: [:], at: t0)
        XCTAssertFalse(d.items["a"]!.isNew)
        d.record(.worktrees, sizes: ["a": 9 * gb, "b": 8 * gb], titles: ["b": "clever-gould"], profiles: [:], at: t0 + 3600)
        XCTAssertTrue(d.items["b"]!.isNew)
        XCTAssertEqual(d.items["b"]!.title, "clever-gould")
        XCTAssertTrue(GrowthDetector.afterMeasure(.worktrees, data: d, now: t0 + 3600, th: th)
            .contains { $0.kind == .newLarge && $0.itemID == "b" })
    }

    // MARK: Rules

    func testFastGrowthNewLargeAndQuietItems() {
        let d = data(["grew": [(20, 1 * gb), (1, 3 * gb), (0, 7 * gb)],
                      "steady": [(20, 20 * gb), (0, 21 * gb)],
                      "new": [(0, 6 * gb)],
                      "smallNew": [(0, 1 * gb)]],
                     isNew: ["new", "smallNew"], now: t0)
        let f = GrowthDetector.afterMeasure(.worktrees, data: d, now: t0, th: th)
        XCTAssertEqual(f.first { $0.itemID == "grew" }?.kind, .fastGrowth)
        XCTAssertEqual(f.first { $0.itemID == "grew" }?.delta, 6 * gb)
        XCTAssertEqual(f.first { $0.itemID == "new" }?.kind, .newLarge)
        XCTAssertNil(f.first { $0.itemID == "steady" })
        XCTAssertNil(f.first { $0.itemID == "smallNew" })
    }

    /// Growth counts from the lowest point in 24 hours (and the point before them), not older ones.
    func testGrowthWindow() {
        let pts = [SizePoint(t: t0 - 30 * 3600, b: 1 * gb), SizePoint(t: t0 - 10 * 3600, b: 5 * gb), SizePoint(t: t0, b: 6 * gb)]
        XCTAssertEqual(GrowthDetector.growth(pts, window: day, now: t0), 5 * gb, "the point before the window starts it")
        XCTAssertEqual(GrowthDetector.growth(Array(pts.suffix(2)), window: day, now: t0), 1 * gb)
        XCTAssertEqual(GrowthDetector.growth([SizePoint(t: t0, b: 9 * gb)], window: day, now: t0), 0)
    }

    /// Unusual: 3× the usual daily growth and ≥ 2 GB, with a week of history; not before.
    func testUnusualNeedsAWeek() {
        var series: [(Double, Int64)] = (1...10).map { (Double($0) * 24, Int64(100 - $0) * gb / 10) }   // +0.1 GB a day
        series.append((0, 10 * gb + 3 * gb))   // +3 GB today
        let f = GrowthDetector.afterMeasure(.caches, data: data(["yarn": series], category: .caches, now: t0), now: t0, th: th)
        XCTAssertEqual(f.first?.kind, .unusual)
        let short = [(48.0, 9 * gb), (24, 10 * gb), (0, 13 * gb)]
        XCTAssertTrue(GrowthDetector.afterMeasure(.caches, data: data(["yarn": short], category: .caches, now: t0), now: t0, th: th).isEmpty)
    }

    func testBigFileIsNewOrGrewAGigabyte() {
        var d = LedgerData()
        let f1 = BigFile(path: "/w/build/log.txt", bytes: 3 * gb, modified: t0)
        d.record(.simulators, sizes: ["s": 10 * gb], titles: [:], profiles: ["s": ItemProfile(bigFiles: [f1])], at: t0)
        XCTAssertTrue(GrowthDetector.afterMeasure(.simulators, data: d, now: t0, th: th).isEmpty, "first measurement: no baseline")
        let f2 = BigFile(path: "/w/build/core", bytes: 6 * gb, modified: t0)
        var grown = f1; grown.bytes = 3 * gb + gb / 2
        d.record(.simulators, sizes: ["s": 16 * gb], titles: [:], profiles: ["s": ItemProfile(bigFiles: [f2, grown])], at: t0 + 3600)
        let files = GrowthDetector.afterMeasure(.simulators, data: d, now: t0 + 3600, th: th).filter { $0.kind == .bigFile }
        XCTAssertEqual(files.map { $0.bigFile?.path }, ["/w/build/core"], "log.txt grew only 0.5 GB")
    }

    func testCategoryGrowth() {
        var d = LedgerData()
        d.categories["caches"] = [SizePoint(t: t0 - 3600 * 5, b: 40 * gb), SizePoint(t: t0, b: 52 * gb)]
        XCTAssertTrue(GrowthDetector.afterMeasure(.caches, data: d, now: t0, th: th).contains { $0.kind == .categoryGrowth })
    }

    /// 12 GB in 8 hours is a 24-hour drop; the causes are the items that grew most then.
    func testDriveDrop() {
        var d = data(["clever-gould": [(9, 0), (2, 8 * gb + gb / 2)], "tiny": [(9, 1), (2, gb / 10)]], isNew: ["clever-gould"], now: t0)
        for (h, free) in [(9.0, 33), (6, 30), (4, 26), (0, 21)] {
            d.recordFree(mount: "/Volumes/External", name: "External", bytes: Int64(free) * gb, at: t0.addingTimeInterval(-h * 3600))
        }
        let drop = GrowthDetector.driveDrop(mount: "/Volumes/External", data: d, now: t0, th: th)
        XCTAssertEqual(drop?.window, day)
        XCTAssertEqual(drop?.delta, 12 * gb)
        XCTAssertEqual(drop?.causes.map(\.itemID), ["clever-gould"])
        d.recordFree(mount: "/Volumes/External", name: "External", bytes: 10 * gb, at: t0 + 1800)
        XCTAssertEqual(GrowthDetector.driveDrop(mount: "/Volumes/External", data: d, now: t0 + 1800, th: th)?.window, 3600)
    }

    // MARK: Notices

    func testNoticePolicy() {
        let f = GrowthFinding(kind: .fastGrowth, category: .worktrees, itemID: "a", title: "a", delta: 6 * gb,
                              bytes: 9 * gb, window: day, date: t0)
        var g = f; g.itemID = "b"
        var d = LedgerData()
        XCTAssertEqual(GrowthDetector.toNotify([f, g], data: d, muted: [:], now: t0).count, 2)
        XCTAssertEqual(GrowthDetector.toNotify([f, g], data: d, muted: ["item|a": t0 + day], now: t0).map(\.itemID), ["b"])
        d.notified["item|a"] = t0 - 6 * day
        XCTAssertEqual(GrowthDetector.toNotify([f], data: d, muted: [:], now: t0).count, 0, "once in 7 days")
        d.notified = [:]
        d.sent = [t0 - 3600, t0 - 7200]
        XCTAssertTrue(GrowthDetector.toNotify([f], data: d, muted: [:], now: t0).isEmpty, "two a day")
    }

    func testNotificationText() throws {
        let f = GrowthFinding(kind: .newLarge, category: .worktrees, itemID: "/p/clever-gould", title: "clever-gould",
                              delta: 8_700_000_000, bytes: 8_700_000_000, window: day, date: t0,
                              topChild: ChildSize(name: "build", bytes: 7_100_000_000))
        let n = try XCTUnwrap(AppNotification.growth([f], environment: AppEnvironment(bundleID: "x", info: [:], environment: [:])))
        XCTAssertEqual(n.kind, .growth)
        XCTAssertTrue(n.title.contains("clever-gould"))
        XCTAssertTrue(n.body.contains("build"))
        XCTAssertEqual(n.info["item"], "/p/clever-gould")
        XCTAssertEqual(n.info["key"], "item|/p/clever-gould")
    }

    /// The overview card lists only items that grew at least 1 GB in the window.
    func testTopGrowersHideSmallGrowth() {
        let d = data(["big": [(48, 1 * gb), (1, 4 * gb)], "small": [(48, 1 * gb), (1, 1 * gb + 90_000_000)]], now: t0)
        XCTAssertEqual(GrowthDetector.topGrowers(d, window: 7 * day, now: t0, limit: 5).map(\.itemID), ["big"])
        XCTAssertEqual(GrowthDetector.topGrowers(d, window: 7 * day, now: t0, limit: 5, minBytes: 0).count, 2)
    }

    /// What the UI reads: the row label, the unseen findings, the menu bar line.
    func testStateAndMenuLine() {
        let a = GrowthFinding(kind: .fastGrowth, category: .worktrees, itemID: "a", title: "clever-gould", delta: 8 * gb,
                              bytes: 9 * gb, window: day, date: t0)
        var b = a; b.itemID = "b"; b.title = "yarn"; b.delta = 6 * gb; b.category = .caches
        let cat = GrowthFinding(kind: .categoryGrowth, category: .caches, itemID: nil, title: "c", delta: 11 * gb,
                                bytes: 40 * gb, window: day, date: t0)
        var state = GrowthState(recent: [a, b, cat])
        XCTAssertEqual(state.finding(for: "a")?.delta, 8 * gb)
        XCTAssertNil(state.finding(for: "z"))
        XCTAssertEqual(state.unseen.map(\.itemID), ["a", "b"], "a category's growth is not a menu line")
        let many = GrowthCopy.menuLine(state.unseen) ?? ""
        XCTAssertTrue(many.contains("clever-gould") && many.contains("2"), many)
        state.seen = [b.key]
        let one = GrowthCopy.menuLine(state.unseen) ?? ""
        XCTAssertTrue(one.hasPrefix("+") && one.contains("clever-gould"), one)
        state.seen = [a.key, b.key]
        XCTAssertNil(GrowthCopy.menuLine(state.unseen))
        XCTAssertEqual(GrowthCopy.label(a), L("+\(Fmt.bytes(8 * gb)) / 24 h"))
    }

    /// The engine notes big files while it measures, in the same walk.
    func testEngineFillsProfiles() async throws {
        let w = try env.mkdir(env.base + "/w")
        try Data(count: 2_000_000).write(to: URL(fileURLWithPath: w + "/big.bin"))
        var engine = ScanEngine(scanners: [])
        engine.profiles = ProfileSink(bigFileMin: 1_000_000)
        let item = CleanItem(id: w, category: .worktrees, title: "w", path: w, repoPath: nil, safety: .review, reason: "",
                             bytes: nil, lastUsed: nil, action: nil)
        let sizes = await engine.measure([item])
        XCTAssertGreaterThan(sizes[w] ?? 0, 1_900_000)
        XCTAssertEqual(engine.profiles?.take([w])[w]?.bigFiles.count, 1)
    }

    // MARK: Fast growth rows of items that are gone

    /// A Fast growth item the latest finished scan no longer lists gets a status badge (and is not
    /// opened): cleaned or trashed by the app (from the history, by its path), or removed outside it.
    @MainActor func testGoneStatusOfFastGrowthItems() {
        let ledger = SizeLedger(directory: nil)
        let measured = t0.addingTimeInterval(-3600)
        ledger.update { d in
            for id in ["present", "cleaned", "trashed", "gone", "dry"] {
                d.items[id] = LedgerEntry(category: Category.caches.rawValue, title: id,
                                          points: [SizePoint(t: measured, b: 6 * gb)], isNew: false, profile: nil,
                                          path: "/x/" + id)
            }
        }
        func entry(_ id: String, _ kind: CleanAction.Kind, dryRun: Bool? = nil) -> HistoryEntry {
            HistoryEntry(date: t0, category: .caches, path: "/x/" + id, action: kind, bytes: 6 * gb, result: .done,
                         reason: "", trigger: .manual, dryRun: dryRun)
        }
        // Not listed, but its folder is still there (a project drive unplugged): not gone.
        ledger.update { d in
            d.items["unplugged"] = LedgerEntry(category: Category.caches.rawValue, title: "unplugged",
                                               points: [SizePoint(t: measured, b: 6 * gb)], isNew: false, profile: nil,
                                               path: env.base)
        }
        let provider = LedgerProvider(ledger: ledger, history: [entry("cleaned", .delete), entry("trashed", .trash),
                                                                 entry("dry", .delete, dryRun: true)])
        let store = SweeperStore(provider: provider)
        let present = CleanItem(id: "present", category: .caches, title: "present", path: "/x/present", repoPath: nil,
                                safety: .safe, reason: "", bytes: 6 * gb, lastUsed: nil, action: .delete(["/x/present"]))
        var listing = CategoryScan(category: .caches, items: [present])
        store.load([listing], at: t0)
        XCTAssertNil(store.goneStatus(itemID: "cleaned", category: .caches), "not known until the scan is complete")

        listing.complete = true
        store.load([listing], at: t0)
        XCTAssertNil(store.goneStatus(itemID: "present", category: .caches))
        XCTAssertEqual(store.goneStatus(itemID: "cleaned", category: .caches), .cleaned)
        XCTAssertEqual(store.goneStatus(itemID: "trashed", category: .caches), .trashed)
        XCTAssertEqual(store.goneStatus(itemID: "gone", category: .caches), .gone)
        XCTAssertEqual(store.goneStatus(itemID: "dry", category: .caches), .gone, "a dry run cleaned nothing")
        XCTAssertNil(store.goneStatus(itemID: "unplugged", category: .caches), "its folder is still on disk")
        XCTAssertNil(store.goneStatus(itemID: "gone", category: .simulators), "no scan of that category yet")

        listing.problem = "could not read the list"
        store.load([listing], at: t0)
        XCTAssertNil(store.goneStatus(itemID: "gone", category: .caches), "a list that could not be read proves nothing")
    }

    func testLedgerKeepsEachItemsPath() {
        var d = LedgerData()
        d.record(.caches, sizes: ["a": gb], titles: ["a": "a"], paths: ["a": "/x/a"], profiles: [:], at: t0)
        XCTAssertEqual(d.items["a"]?.path, "/x/a")
        d.record(.caches, sizes: ["a": 2 * gb], titles: [:], profiles: [:], at: t0.addingTimeInterval(3600))
        XCTAssertEqual(d.items["a"]?.path, "/x/a", "kept when a measurement has no path")
    }
}

/// The sample data with a ledger and a history of its own (growth tests that go through the store).
private final class LedgerProvider: ScanProvider {
    private let base = SampleScanProvider(stepDelay: 0)
    let ledger: SizeLedger?
    private let entries: [HistoryEntry]

    init(ledger: SizeLedger, history: [HistoryEntry]) {
        self.ledger = ledger
        entries = history
    }

    var isSample: Bool { true }
    var displayHome: String { base.displayHome }
    func scan(categories: [Category]) -> AsyncStream<UIScanEvent> { base.scan(categories: categories) }
    func diskStatus() -> DiskStatus? { nil }
    func recentHistory() -> [HistoryEntry] { entries }
    func allHistory() -> [HistoryEntry] { entries }
    func makeExecutor() -> Executor { base.makeExecutor() }
    func makeTrendStore() -> TrendStore { base.makeTrendStore() }
    func watchChanges(_ categories: [Category], onChange: @escaping (Category) -> Void) -> AnyObject? { nil }
    var enabledCategories: Set<Category> { base.enabledCategories }
    func setEnabled(_ c: Category, _ on: Bool) { base.setEnabled(c, on) }
    var processesEnabled: Bool { false }
}
