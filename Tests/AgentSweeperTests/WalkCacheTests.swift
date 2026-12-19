import XCTest

/// A scripted FSEvents log: `changes` is what the next replay reports (nil = the log cannot say).
final class FakeChangeFeed: FolderChangeFeed, @unchecked Sendable {
    private let lock = NSLock()
    private var _id: UInt64 = 100
    private var _changes: [FolderChange]? = []
    private var _replays = 0
    var untracked: Set<String> = []

    var id: UInt64 { get { lock.lock(); defer { lock.unlock() }; return _id } set { lock.lock(); _id = newValue; lock.unlock() } }
    var changes: [FolderChange]? { get { lock.lock(); defer { lock.unlock() }; return _changes } set { lock.lock(); _changes = newValue; lock.unlock() } }
    var replays: Int { lock.lock(); defer { lock.unlock() }; return _replays }

    func currentEventID() -> UInt64 { id }
    func volumeID(_ path: String) -> String? { untracked.contains(path) ? nil : "VOL" }
    func changes(under paths: [String], since: UInt64) -> [FolderChange]? {
        lock.lock(); defer { lock.unlock() }
        _replays += 1
        return _changes?.filter { $0.eventID > since }
    }
}

final class WalkCacheTests: XCTestCase {
    var env: TestEnv!
    var feed: FakeChangeFeed!

    override func setUpWithError() throws {
        env = try TestEnv()
        feed = FakeChangeFeed()
    }

    override func tearDown() { env.cleanup() }

    private func cache(maxAge: TimeInterval = 3 * 86_400, file: URL? = nil) -> WalkCache {
        WalkCache(fileURL: file, feed: feed, maxAge: maxAge)
    }

    private func stored(_ c: WalkCache, _ id: String, _ paths: [String], bytes: Int64 = 10, mark: UInt64 = 100,
                        bigFileMin: Int64? = nil, profile: ItemProfile? = nil, now: Date = Date()) {
        c.store(id, category: .caches, paths: paths, bytes: bytes, bigFileMin: bigFileMin, profile: profile, mark: mark, now: now)
    }

    func testUnchangedFolderIsReused() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let c = cache()
        stored(c, "a", [dir], bytes: 42)
        feed.id = 150
        let hits = c.reusable(["a": [dir]], bigFileMin: nil, mark: 150)
        XCTAssertEqual(hits["a"]?.bytes, 42)
    }

    func testChangeInsideTheFolderForcesAWalk() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let c = cache()
        stored(c, "a", [dir])
        feed.changes = [FolderChange(path: dir + "/deep/er", eventID: 120)]
        XCTAssertNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 150)["a"])
    }

    func testChangeBeforeTheWalkDoesNotCount() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let c = cache()
        stored(c, "a", [dir], mark: 100)
        feed.changes = [FolderChange(path: dir, eventID: 90)]
        XCTAssertNotNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 150)["a"])
    }

    func testSiblingWithTheSamePrefixDoesNotCount() throws {
        let dir = try env.mkdir(env.home + "/cache")
        try env.mkdir(env.home + "/cache-other")
        let c = cache()
        stored(c, "a", [dir])
        feed.changes = [FolderChange(path: env.home + "/cache-other", eventID: 120)]
        XCTAssertNotNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 150)["a"])
    }

    func testSubtreeRescanAboveTheFolderForcesAWalk() throws {
        let dir = try env.mkdir(env.home + "/a/b/cache")
        let c = cache()
        stored(c, "a", [dir])
        feed.changes = [FolderChange(path: env.home + "/a", eventID: 120, subtree: true)]
        XCTAssertNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 150)["a"])
        // The same folder reported without the subtree flag is only its own entries: not below it.
        feed.changes = [FolderChange(path: env.home + "/a", eventID: 120)]
        let c2 = cache()
        stored(c2, "a", [dir])
        XCTAssertNotNil(c2.reusable(["a": [dir]], bigFileMin: nil, mark: 150)["a"])
    }

    func testLogThatCannotAnswerReusesNothing() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let c = cache()
        stored(c, "a", [dir])
        feed.changes = nil
        XCTAssertTrue(c.reusable(["a": [dir]], bigFileMin: nil, mark: 150).isEmpty)
    }

    func testFolderMadeAgainIsNotTheSameFolder() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let c = cache()
        stored(c, "a", [dir])
        try FileManager.default.moveItem(atPath: dir, toPath: env.home + "/old")
        try env.mkdir(dir)
        XCTAssertNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 150)["a"])
    }

    func testUntrackedVolumeIsNeverKept() throws {
        let dir = try env.mkdir(env.home + "/cache")
        feed.untracked = [dir]
        let c = cache()
        stored(c, "a", [dir])
        XCTAssertEqual(c.count, 0)
    }

    func testOldWalkIsNotReused() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let c = cache(maxAge: 3600)
        stored(c, "a", [dir], now: Date().addingTimeInterval(-7200))
        XCTAssertNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 150)["a"])
    }

    func testDifferentFoldersOrThresholdForceAWalk() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let other = try env.mkdir(env.home + "/other")
        let c = cache()
        stored(c, "a", [dir], bigFileMin: 5, profile: ItemProfile())
        XCTAssertNil(c.reusable(["a": [dir, other]], bigFileMin: nil, mark: 150)["a"])
        XCTAssertNil(c.reusable(["a": [dir]], bigFileMin: 6, mark: 150)["a"])
        XCTAssertNotNil(c.reusable(["a": [dir]], bigFileMin: 5, mark: 150)["a"])
        // A walk kept without a profile cannot serve growth watching.
        stored(c, "b", [other])
        XCTAssertNil(c.reusable(["b": [other]], bigFileMin: 5, mark: 150)["b"])
    }

    func testReuseMovesTheCheckpointForward() throws {
        let dir = try env.mkdir(env.home + "/cache")
        let c = cache()
        stored(c, "a", [dir], mark: 100)
        XCTAssertNotNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 200)["a"])
        // A change between the walk and the last check was already ruled out; one after it counts.
        feed.changes = [FolderChange(path: dir, eventID: 150)]
        XCTAssertNotNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 300)["a"])
        feed.changes = [FolderChange(path: dir, eventID: 350)]
        XCTAssertNil(c.reusable(["a": [dir]], bigFileMin: nil, mark: 400)["a"])
    }

    func testFinishSavesAndForgetsItemsNoLongerListed() throws {
        let a = try env.mkdir(env.home + "/a"), b = try env.mkdir(env.home + "/b")
        let file = URL(fileURLWithPath: env.base + "/walks.json")
        let c = cache(file: file)
        stored(c, "a", [a]); stored(c, "b", [b])
        c.store("s", category: .sessions, paths: [b], bytes: 1, bigFileMin: nil, profile: nil, mark: 100)
        c.finish(.caches, keeping: ["a"])
        let reloaded = cache(file: file)
        XCTAssertEqual(reloaded.count, 2)   // "a" and the other category's "s"
        XCTAssertNotNil(reloaded.reusable(["a": [a]], bigFileMin: nil, mark: 150)["a"])
        XCTAssertNil(reloaded.reusable(["b": [b]], bigFileMin: nil, mark: 150)["b"])
    }

    // MARK: Engine

    func testEngineReusesUnchangedWalksAndWalksChangedOnes() async throws {
        let dir = try env.mkdir(env.home + "/cache")
        try env.write(dir + "/f", String(repeating: "x", count: 50_000))
        let item = env.pathItem(dir)
        var noSize = item; noSize.bytes = nil
        var engine = ScanEngine(scanners: [])
        engine.walks = cache()
        let first = await engine.measure([noSize], category: .caches)
        let size = try XCTUnwrap(first[item.id])
        XCTAssertGreaterThan(size, 0)
        XCTAssertEqual(feed.replays, 0)   // nothing kept yet: no replay needed

        // More data, but the log says nothing changed: the kept walk is used (proves no walk ran).
        try env.write(dir + "/g", String(repeating: "y", count: 200_000))
        feed.id = 200
        let second = await engine.measure([noSize], category: .caches)
        XCTAssertEqual(second[item.id], size)

        // The log reports the change: walked again.
        feed.changes = [FolderChange(path: dir, eventID: 250)]
        feed.id = 300
        let third = await engine.measure([noSize], category: .caches)
        XCTAssertGreaterThan(try XCTUnwrap(third[item.id]), size)
    }

    func testEngineReusedWalkStillFeedsGrowthProfiles() async throws {
        let dir = try env.mkdir(env.home + "/cache")
        try env.write(dir + "/f", String(repeating: "x", count: 50_000))
        var item = env.pathItem(dir); item.bytes = nil
        var engine = ScanEngine(scanners: [])
        engine.walks = cache()
        engine.profiles = ProfileSink(bigFileMin: 1)
        _ = await engine.measure([item], category: .caches)
        let first = try XCTUnwrap(engine.profiles?.take([item.id])[item.id])
        XCTAssertFalse(first.bigFiles.isEmpty)
        _ = await engine.measure([item], category: .caches)
        XCTAssertEqual(engine.profiles?.take([item.id])[item.id], first)
    }

    // MARK: Real FSEvents

    func testRealFSEventsReportsAWriteDeepInsideTheFolder() throws {
        let real = FSEventsFeed()
        let dir = try env.mkdir(env.home + "/watched")
        try env.mkdir(dir + "/a/b")
        let mark = real.currentEventID()
        try env.write(dir + "/a/b/new", "data")
        var seen = false
        for _ in 0..<10 where !seen {
            Thread.sleep(forTimeInterval: 0.5)
            let changes = try XCTUnwrap(real.changes(under: [dir], since: mark))
            seen = changes.contains { WalkCache.within($0.path, dir) }
        }
        XCTAssertTrue(seen)
        XCTAssertNotNil(real.volumeID(dir))
    }
}
