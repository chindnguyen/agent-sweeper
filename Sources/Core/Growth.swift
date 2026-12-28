import Foundation

// Growth watching (SPEC §9.2): a ledger of each item's size after every finished measurement, and
// pure rules that turn it into findings. Read only: nothing here changes what may be cleaned.

/// A regular file taking at least the big-file threshold on disk (allocated bytes).
struct BigFile: Codable, Equatable, Hashable {
    var path: String
    var bytes: Int64
    var modified: Date
}

/// A top-level child of an item and what it takes on disk.
struct ChildSize: Codable, Equatable, Hashable {
    var name: String
    var bytes: Int64
}

/// What one walk of an item found (`FS.measure`).
struct MeasuredSize: Equatable {
    var bytes: Int64
    var bigFiles: [BigFile] = []
    var children: [ChildSize] = []

    var profile: ItemProfile { ItemProfile(bigFiles: bigFiles, children: children) }
}

/// The latest big files and largest children of an item (detail panel, big-file rule).
struct ItemProfile: Codable, Equatable {
    var bigFiles: [BigFile] = []
    var children: [ChildSize] = []
}

/// Collects profiles while the engine measures, read once the category is done. Thread safe.
final class ProfileSink: @unchecked Sendable {
    private let lock = NSLock()
    private var profiles: [String: ItemProfile] = [:]
    let bigFileMin: Int64

    init(bigFileMin: Int64) { self.bigFileMin = bigFileMin }

    func put(_ id: String, _ p: ItemProfile) { lock.lock(); profiles[id] = p; lock.unlock() }

    /// The profiles of `ids`, removed from the sink.
    func take(_ ids: Set<String>) -> [String: ItemProfile] {
        lock.lock(); defer { lock.unlock() }
        var out: [String: ItemProfile] = [:]
        for id in ids { if let p = profiles.removeValue(forKey: id) { out[id] = p } }
        return out
    }
}

// MARK: - Ledger

struct SizePoint: Codable, Equatable {
    var t: Date
    var b: Int64
}

struct LedgerEntry: Codable, Equatable {
    var category: String
    var title: String
    var points: [SizePoint]
    /// First seen after the category had been measured before: a new item, not the first scan.
    var isNew: Bool
    var profile: ItemProfile?
    /// The big files of the measurement before the latest (nil: no earlier measurement had a profile).
    var previousBigFiles: [BigFile]? = nil
    /// Where the item was at its latest measurement: tells a cleanup in the history apart from an item
    /// removed outside the app (nil in ledgers written before it was recorded).
    var path: String? = nil
}

/// Everything the growth rules read, and what was already notified.
struct LedgerData: Codable, Equatable {
    var items: [String: LedgerEntry] = [:]
    /// Category totals after each finished measurement.
    var categories: [String: [SizePoint]] = [:]
    /// Free space per mount (from the disk monitor, every 15 minutes).
    var volumes: [String: [SizePoint]] = [:]
    var volumeNames: [String: String] = [:]
    /// Finding key → when it was last notified (per item: at most once in 7 days).
    var notified: [String: Date] = [:]
    /// When growth notifications were sent (at most 2 a day).
    var sent: [Date] = []
    /// Findings the user has opened (the menu bar line hides them).
    var seen: [String: Date] = [:]
    var lastWeekly: Date?
    var lastWeeklySafeBytes: Int64?
    /// The last re-measure after a fast drop (at most once an hour).
    var lastDropRescan: Date?
    /// Categories measured since the app also looks for temporary files (`takeTempBaseline`). Optional: ledgers
    /// written before have none.
    var tempBaselines: [String]?

    static let keepDays: Double = 30

    /// Keeps 30 days; within 48 hours the last point of each hour, before that the last of each day.
    static func compact(_ points: [SizePoint], now: Date) -> [SizePoint] {
        let cutoff = now.addingTimeInterval(-keepDays * 86_400)
        let recent = now.addingTimeInterval(-48 * 3600)
        var out: [SizePoint] = []
        var lastKey: Int?
        for p in points.sorted(by: { $0.t < $1.t }) where p.t >= cutoff {
            let key = p.t >= recent ? Int(p.t.timeIntervalSince1970 / 3600) : -Int(p.t.timeIntervalSince1970 / 86_400) - 1
            if key == lastKey { out[out.count - 1] = p } else { out.append(p) }
            lastKey = key
        }
        return out
    }

    mutating func compact(now: Date) {
        for (id, var e) in items {
            e.points = Self.compact(e.points, now: now)
            if e.points.isEmpty { items[id] = nil } else { items[id] = e }
        }
        for (k, v) in categories { categories[k] = Self.compact(v, now: now) }
        for (k, v) in volumes { volumes[k] = Self.compact(v, now: now) }
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        notified = notified.filter { $0.value > weekAgo }
        seen = seen.filter { $0.value > weekAgo }
        sent = sent.filter { $0 > now.addingTimeInterval(-86_400) }
    }

    /// After a category finished measuring: each item's size, the category total.
    mutating func record(_ c: Category, sizes: [String: Int64], titles: [String: String],
                         paths: [String: String] = [:], profiles: [String: ItemProfile], at now: Date) {
        let measuredBefore = !(categories[c.rawValue] ?? []).isEmpty
        let baseline = takeTempBaseline(c, sizes: sizes)
        if let baseline, baseline > 0 {
            categories[c.rawValue] = categories[c.rawValue]?.map { SizePoint(t: $0.t, b: $0.b + baseline) }
        }
        for (id, b) in sizes {
            if var e = items[id] {
                e.points.append(SizePoint(t: now, b: b))
                e.title = titles[id] ?? e.title
                e.path = paths[id] ?? e.path
                if let p = profiles[id] {
                    e.previousBigFiles = e.profile?.bigFiles
                    e.profile = p
                }
                items[id] = e
            } else {
                items[id] = LedgerEntry(category: c.rawValue, title: titles[id] ?? (id as NSString).lastPathComponent,
                                        points: [SizePoint(t: now, b: b)],
                                        isNew: measuredBefore && !(baseline != nil && Self.isTempItem(id)), profile: profiles[id],
                                        path: paths[id])
            }
        }
        categories[c.rawValue, default: []].append(SizePoint(t: now, b: sizes.values.reduce(0, +)))
        compact(now: now)
    }

    mutating func recordFree(mount: String, name: String, bytes: Int64, at now: Date) {
        volumes[mount, default: []].append(SizePoint(t: now, b: bytes))
        volumeNames[mount] = name
        volumes[mount] = Self.compact(volumes[mount] ?? [], now: now)
    }
}

/// The ledger on disk (`<data folder>/ledger.json`), or in memory (tests, `--scan-json`).
final class SizeLedger: @unchecked Sendable {
    let fileURL: URL?
    private let lock = NSLock()
    private var data: LedgerData

    init(directory: URL? = AppEnvironment.current.dataDirectory) {
        fileURL = directory?.appendingPathComponent("ledger.json")
        if let url = fileURL, let raw = try? Data(contentsOf: url),
           let d = try? JSONDecoder.ledger.decode(LedgerData.self, from: raw) {
            data = d
        } else {
            data = LedgerData()
        }
    }

    var snapshot: LedgerData { lock.lock(); defer { lock.unlock() }; return data }

    func update(_ change: (inout LedgerData) -> Void) {
        lock.lock()
        change(&data)
        let copy = data
        lock.unlock()
        guard let url = fileURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let raw = try? JSONEncoder.ledger.encode(copy) { try? raw.write(to: url, options: .atomic) }
    }
}

private extension JSONEncoder {
    static let ledger: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
}
private extension JSONDecoder {
    static let ledger: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()
}

// MARK: - Findings

enum GrowthKind: String, Codable {
    case fastGrowth, newLarge, unusual, bigFile, categoryGrowth, driveDrop
}

struct GrowthFinding: Identifiable, Equatable {
    var kind: GrowthKind
    var category: Category?
    var itemID: String?
    var title: String
    /// How much it grew (drive drop: how much free space was lost).
    var delta: Int64
    /// Its size now (drive drop: free space now).
    var bytes: Int64
    var window: TimeInterval
    var date: Date
    var bigFile: BigFile? = nil
    var topChild: ChildSize? = nil
    /// Drive drops: the items that grew most in that time.
    var causes: [GrowthFinding] = []

    /// One key per thing (item, file, category, drive): what "once in 7 days" and "Ignore" count.
    var key: String {
        switch kind {
        case .bigFile: return "file|" + (bigFile?.path ?? "")
        case .categoryGrowth: return "cat|" + (category?.rawValue ?? "")
        case .driveDrop: return "drive|" + title + "|" + (window <= 3600 ? "1h" : "24h")
        default: return "item|" + (itemID ?? "")
        }
    }

    var id: String { kind.rawValue + "|" + key }

    /// The id muting uses ("Ignore this item"): the item for an item or one of its files.
    var muteKey: String { itemID.map { "item|" + $0 } ?? key }
}

struct GrowthThresholds: Equatable {
    var itemBytes: Int64 = 5 * GrowthDetector.gb
    var bigFileBytes: Int64 = 2 * GrowthDetector.gb
    var categoryBytes: Int64 { itemBytes * 2 }
    var driveDropBytes: Int64 = 10 * GrowthDetector.gb
    var unusualMinBytes: Int64 = 2 * GrowthDetector.gb
}

enum GrowthDetector {
    static let gb: Int64 = 1_000_000_000
    static let day: TimeInterval = 86_400

    /// Growth over `window` ending at the last point: last − the lowest point in the window, counting
    /// the last point before the window as its start. 0 with fewer than two points.
    static func growth(_ points: [SizePoint], window: TimeInterval, now: Date) -> Int64 {
        guard let last = points.last else { return 0 }
        let start = now.addingTimeInterval(-window)
        var inWindow = points.filter { $0.t >= start }
        if let before = points.last(where: { $0.t < start }) { inWindow.insert(before, at: 0) }
        guard inWindow.count >= 2, let low = inWindow.dropLast().map(\.b).min() else { return 0 }
        return max(0, last.b - low)
    }

    /// Daily growth of each of the `days` days before the last 24 hours (from the day points).
    static func dailyGrowths(_ points: [SizePoint], days: Int, now: Date) -> [Int64] {
        var out: [Int64] = []
        for d in 1...days {
            let end = now.addingTimeInterval(-Double(d) * day)
            let pts = points.filter { $0.t <= end }
            guard let a = pts.last(where: { $0.t <= end.addingTimeInterval(-day) }), let b = pts.last, b.t > a.t else { continue }
            out.append(max(0, b.b - a.b))
        }
        return out
    }

    static func median(_ v: [Int64]) -> Int64 {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Findings for `c` right after it was measured at `now` (only items measured then count).
    static func afterMeasure(_ c: Category, data: LedgerData, now: Date, th: GrowthThresholds) -> [GrowthFinding] {
        var out: [GrowthFinding] = []
        for (id, e) in data.items where e.category == c.rawValue {
            guard let last = e.points.last, abs(last.t.timeIntervalSince(now)) < 120 else { continue }
            let top = e.profile?.children.first
            let g24 = growth(e.points, window: day, now: now)
            if e.isNew, e.points.count == 1, last.b >= th.itemBytes {
                out.append(GrowthFinding(kind: .newLarge, category: c, itemID: id, title: e.title, delta: last.b,
                                         bytes: last.b, window: day, date: now, topChild: top))
            } else if g24 >= th.itemBytes {
                out.append(GrowthFinding(kind: .fastGrowth, category: c, itemID: id, title: e.title, delta: g24,
                                         bytes: last.b, window: day, date: now, topChild: top))
            } else if g24 >= th.unusualMinBytes, let first = e.points.first, now.timeIntervalSince(first.t) >= 7 * day {
                let usual = median(dailyGrowths(e.points, days: 14, now: now))
                if g24 >= 3 * usual {
                    out.append(GrowthFinding(kind: .unusual, category: c, itemID: id, title: e.title, delta: g24,
                                             bytes: last.b, window: day, date: now, topChild: top))
                }
            }
            // Big files: new since the last measurement, or grown by ≥ 1 GB. Not on the first measurement.
            if let p = e.profile, let before = e.previousBigFiles {
                let old = Dictionary(before.map { ($0.path, $0.bytes) }, uniquingKeysWith: max)
                for f in p.bigFiles where f.bytes >= th.bigFileBytes {
                    if let o = old[f.path], f.bytes - o < gb { continue }
                    out.append(GrowthFinding(kind: .bigFile, category: c, itemID: id, title: e.title,
                                             delta: f.bytes - (old[f.path] ?? 0), bytes: f.bytes, window: day,
                                             date: now, bigFile: f))
                }
            }
        }
        if let pts = data.categories[c.rawValue] {
            let g = growth(pts, window: day, now: now)
            if g >= th.categoryBytes {
                out.append(GrowthFinding(kind: .categoryGrowth, category: c, itemID: nil, title: c.rawValue,
                                         delta: g, bytes: pts.last?.b ?? 0, window: day, date: now))
            }
        }
        return out.sorted { $0.delta > $1.delta }
    }

    /// Free space lost on a watched drive: ≥ threshold in 1 hour, else in 24 hours. The items that
    /// grew most in that time are the causes (at most 2).
    static func driveDrop(mount: String, data: LedgerData, now: Date, th: GrowthThresholds) -> GrowthFinding? {
        guard let pts = data.volumes[mount], let last = pts.last else { return nil }
        for window in [3600.0, day] {
            let start = now.addingTimeInterval(-window)
            var w = pts.filter { $0.t >= start }
            if let before = pts.last(where: { $0.t < start }) { w.insert(before, at: 0) }
            guard w.count >= 2, let high = w.dropLast().map(\.b).max() else { continue }
            let lost = high - last.b
            guard lost >= th.driveDropBytes else { continue }
            return GrowthFinding(kind: .driveDrop, category: nil, itemID: nil,
                                 title: data.volumeNames[mount] ?? (mount as NSString).lastPathComponent,
                                 delta: lost, bytes: last.b, window: window, date: now,
                                 causes: Array(topGrowers(data, window: window, now: now, limit: 2).filter { $0.delta >= gb / 2 }))
        }
        return nil
    }

    /// The items that grew most over `window` (the overview card: 7 days).
    /// Smallest growth worth a row on the overview card: below it a card full of "+9 MB" says nothing.
    static let minShownGrowth: Int64 = gb

    static func topGrowers(_ data: LedgerData, window: TimeInterval, now: Date, limit: Int,
                           minBytes: Int64 = minShownGrowth) -> [GrowthFinding] {
        var out: [GrowthFinding] = []
        for (id, e) in data.items {
            guard let c = Category(rawValue: e.category), let last = e.points.last,
                  now.timeIntervalSince(last.t) < window else { continue }
            var g = growth(e.points, window: window, now: last.t)
            // New in the window: all of it is growth.
            if e.isNew, let first = e.points.first, first.t >= now.addingTimeInterval(-window) { g = last.b }
            guard g >= max(1, minBytes) else { continue }
            out.append(GrowthFinding(kind: e.isNew && e.points.first.map { $0.t >= now.addingTimeInterval(-window) } == true ? .newLarge : .fastGrowth,
                                     category: c, itemID: id, title: e.title, delta: g, bytes: last.b,
                                     window: window, date: last.t, topChild: e.profile?.children.first))
        }
        return Array(out.sorted { $0.delta > $1.delta }.prefix(limit))
    }

    /// Which findings to notify now: not muted, not notified in 7 days, at most 2 notifications a
    /// day (all chosen findings of one run go into one notification).
    static func toNotify(_ findings: [GrowthFinding], data: LedgerData, muted: [String: Date], now: Date) -> [GrowthFinding] {
        guard data.sent.filter({ $0 > now.addingTimeInterval(-day) }).count < 2 else { return [] }
        let weekAgo = now.addingTimeInterval(-7 * day)
        var seenKeys = Set<String>()
        return findings.filter { f in
            if let until = muted[f.muteKey], until > now { return false }
            if let at = data.notified[f.key], at > weekAgo { return false }
            return seenKeys.insert(f.key).inserted
        }
    }
}
