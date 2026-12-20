import Foundation
import CoreServices

// MARK: - Free-space and category history (overview chart and card sparklines, artboard 1c)
//
// Everything here is read-only: it samples the volume's free space and remembers each scan's
// category totals. Nothing in this file touches the files it watches.

/// One sample: the startup volume's free space and, after a scan, each category's headline value
/// (bytes, or the number of cleanable items for categories without sizes).
struct TrendSample: Codable, Equatable {
    var date: Date
    var freeBytes: Int64
    var categoryValues: [String: Double]? = nil
}

/// Keeps the last 30 days of samples, in a JSON file (app) or in memory (sample data, tests).
final class TrendStore {
    static let keepDays: Double = 30
    /// A periodic sample is taken when the newest one is older than this.
    static let sampleEvery: TimeInterval = 15 * 60

    private let url: URL?
    private(set) var samples: [TrendSample]

    init(url: URL?, seed: [TrendSample] = []) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder.iso.decode([TrendSample].self, from: data) {
            samples = saved
        } else {
            samples = seed
        }
    }

    /// `~/Library/Application Support/<bundle id>/trend.json`: per bundle id, so preview and dev
    /// builds keep their own history.
    static func standard() -> TrendStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "AgentSweeper", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return TrendStore(url: dir.appendingPathComponent("trend.json"))
    }

    func append(_ s: TrendSample) {
        samples.append(s)
        let cutoff = s.date.addingTimeInterval(-Self.keepDays * 86_400)
        samples.removeAll { $0.date < cutoff }
        guard let url, let data = try? JSONEncoder.iso.encode(samples) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func needsPeriodicSample(now: Date) -> Bool {
        guard let last = samples.last else { return true }
        return now.timeIntervalSince(last.date) >= Self.sampleEvery
    }
}

private extension JSONEncoder { static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }() }
private extension JSONDecoder { static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }() }

/// Chart range picked on the overview.
enum TrendRange: String, CaseIterable, Identifiable {
    case day, week, month
    var id: String { rawValue }
    var seconds: TimeInterval {
        switch self {
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        }
    }
    var title: String {
        switch self {
        case .day: return L("24 hours")
        case .week: return L("7 days")
        case .month: return L("30 days")
        }
    }
}

enum TrendMath {
    struct Point: Equatable { var date: Date; var gb: Double }

    /// Free space in `range` up to `now`, ending with the live reading when there is one.
    static func freeSeries(_ samples: [TrendSample], live: Int64?, range: TrendRange, now: Date) -> [Point] {
        let from = now.addingTimeInterval(-range.seconds)
        var pts = samples.filter { $0.date >= from && $0.date <= now }.map { Point(date: $0.date, gb: gb($0.freeBytes)) }
        if let live { pts.append(Point(date: now, gb: gb(live))) }
        return pts
    }

    /// Change of free space over the range (newest minus oldest), nil with fewer than two points.
    static func freeChange(_ pts: [Point]) -> Double? {
        guard let a = pts.first, let b = pts.last, pts.count > 1 else { return nil }
        return b.gb - a.gb
    }

    /// Where a sample keeps a category's total: bytes and item counts apart, because a category can
    /// be sized on one scan and only counted on the next. Values stored under the bare category name
    /// (before this split) have no known unit and are not read.
    static func key(_ c: Category, bytes: Bool) -> String { c.rawValue + (bytes ? ".bytes" : ".count") }

    /// A category's headline values in one unit over the last `days` days (scan samples only), oldest first.
    static func categorySeries(_ samples: [TrendSample], _ c: Category, bytes: Bool, days: Double = 14, now: Date) -> [Double] {
        let from = now.addingTimeInterval(-days * 86_400), k = key(c, bytes: bytes)
        return samples.filter { $0.date >= from }.compactMap { $0.categoryValues?[k] }
    }

    static func gb(_ bytes: Int64) -> Double { Double(bytes) / 1_000_000_000 }

    /// The sample closest in time to `date` (chart hover), nil for an empty series.
    static func nearest(_ pts: [Point], to date: Date) -> Point? {
        pts.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

// MARK: - Watching agent folders (FSEvents)

/// Folders whose growth means a category's numbers are out of date. Only folders that exist are
/// watched; watching never reads or changes their contents.
enum WatchRoots {
    static func defaults(for c: Category, home: String = NSHomeDirectory(), projectFolders: [String] = []) -> [String] {
        let paths: [String]
        switch c {
        case .simulators: paths = ["\(home)/Library/Developer/CoreSimulator/Devices"]
        case .caches: paths = ["\(home)/.npm", "\(home)/Library/Caches/ms-playwright"]
        case .build: paths = ["\(home)/Library/Developer/Xcode/DerivedData"]
        case .sessions: paths = ["\(home)/.claude/projects"]
        case .worktrees: paths = projectFolders
        case .agentData: paths = []
        // Not watched: watching Downloads or the Desktop must not happen before the user turns them on.
        case .installers, .screenshots: paths = []
        // Processes are read by snapshots (SPEC §15.6), not by watching folders.
        case .processes: paths = []
        }
        return paths.filter { FileManager.default.fileExists(atPath: $0) }
    }
}

/// Calls back (on the main queue) with the category whose folders changed. Events are coalesced
/// by FSEvents' latency, so a long build reports every few seconds, not per file.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let roots: [(Category, String)]
    private let onChange: (Category) -> Void

    init?(roots: [Category: [String]], latency: TimeInterval = 3, onChange: @escaping (Category) -> Void) {
        self.roots = roots.flatMap { c, ps in ps.map { (c, $0) } }
        self.onChange = onChange
        guard !self.roots.isEmpty else { return nil }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            me.handle(Array(list.prefix(count)))
        }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, self.roots.map(\.1) as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
    }

    private func handle(_ paths: [String]) {
        var hit = Set<Category>()
        for p in paths {
            for (c, root) in roots where p == root || p.hasPrefix(root + "/") { hit.insert(c) }
        }
        hit.forEach(onChange)
    }

    deinit {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }
}
