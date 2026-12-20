import Foundation

/// Words for growth findings (notifications, the overview card, the menu bar line).
enum GrowthCopy {
    /// What an item is, in a sentence: "worktree", "simulator"…
    static func kindName(_ f: GrowthFinding) -> String {
        switch f.category {
        case .worktrees: return L("worktree")
        case .simulators: return L("simulator")
        case .caches: return L("cache")
        case .build: return "DerivedData"
        case .sessions: return L("session history")
        case .agentData: return L("agent folder")
        case .installers: return L("installer")
        case .screenshots: return L("screenshot")
        case .processes: return L("process")
        case nil: return ""
        }
    }

    /// "Worktree clever-gould-e8ad6d", or the category name for a category's growth.
    static func name(_ f: GrowthFinding) -> String {
        if f.kind == .categoryGrowth, let c = f.category { return CategoryCopy.title(c) }
        if f.kind == .driveDrop { return f.title }
        let k = kindName(f)
        guard !k.isEmpty else { return f.title }
        return k.prefix(1).uppercased() + k.dropFirst() + " " + f.title
    }

    /// "+8.7 GB / 24 h" (the label on a row).
    static func label(_ f: GrowthFinding) -> String {
        f.window <= GrowthDetector.day ? L("+\(Fmt.bytes(f.delta)) / 24 h") : "+" + Fmt.bytes(f.delta)
    }
}

/// What the UI shows of growth watching; published on the store so every view that has the store
/// can read it.
struct GrowthState {
    /// Findings of the last 24 hours, newest run first.
    var recent: [GrowthFinding] = []
    /// The items that grew most in 7 days.
    var growers: [GrowthFinding] = []
    /// A drive that lost free space fast in the last 24 hours.
    var drop: GrowthFinding?
    var seen: Set<String> = []
    /// At least two finished measurements: enough to show a trend.
    var hasTrend = false

    /// The finding shown on an item's row ("+8.7 GB / 24 h").
    func finding(for itemID: String) -> GrowthFinding? {
        recent.first { $0.itemID == itemID && $0.kind != .bigFile }
    }

    /// Findings not opened yet (menu bar line).
    var unseen: [GrowthFinding] { recent.filter { !seen.contains($0.key) && $0.kind != .categoryGrowth } }
}

/// Growth watching (SPEC §9.2): runs the rules when a category finishes measuring and after every
/// disk check, keeps what the UI shows, and posts at most two notices a day. Read only.
@MainActor
final class GrowthMonitor: ObservableObject {
    /// Findings of the last 24 hours (row labels, the menu bar line), newest run first.
    @Published private(set) var recent: [GrowthFinding] = [] { didSet { publish() } }
    /// The items that grew most in 7 days (overview card).
    @Published private(set) var growers: [GrowthFinding] = [] { didSet { publish() } }
    /// A drive that lost free space fast in the last 24 hours.
    @Published private(set) var drop: GrowthFinding? { didSet { publish() } }
    /// Opened or viewed findings (hidden from the menu bar line).
    @Published private(set) var seen: Set<String> = [] { didSet { publish() } }

    private let store: SweeperStore
    private let settings: AppSettings
    private let environment: AppEnvironment
    private let post: (AppNotification) -> Void
    /// True while a disk alert is showing: the drive notice already says the drive is filling up.
    var diskAlertShowing: () -> Bool = { false }
    private let now: () -> Date

    private var pending: [GrowthFinding] = []
    private var dropCheckPending = false

    init(store: SweeperStore, settings: AppSettings, environment: AppEnvironment,
         now: @escaping () -> Date = Date.init, post: @escaping (AppNotification) -> Void) {
        self.store = store
        self.settings = settings
        self.environment = environment
        self.now = now
        self.post = post
        if let d = store.provider.ledger?.snapshot { seen = Set(d.seen.keys) }
        store.onOpenGrowth = { [weak self] id, c in self?.open(itemID: id, category: c) }
        refresh()
    }

    private func publish() {
        let measured = ledger?.snapshot.categories.values.contains { $0.count >= 2 } ?? false
        store.growth = GrowthState(recent: recent, growers: growers, drop: drop, seen: seen, hasTrend: measured)
    }

    private var ledger: SizeLedger? { store.provider.ledger }

    // MARK: Events

    /// A category finished measuring (its sizes are in the ledger): run the item rules.
    func categoryComplete(_ c: Category) {
        guard let ledger else { return }
        let t = now()
        let found = GrowthDetector.afterMeasure(c, data: ledger.snapshot, now: t, th: settings.growthThresholds)
        recent.removeAll { f in found.contains { $0.key == f.key } }
        recent.insert(contentsOf: found, at: 0)
        pending += found
        refresh()
    }

    /// A scan ended: notify what it found (one notice), and the drive drop it was started for.
    func scanCompleted() {
        guard let ledger else { return }
        var batch = pending
        pending = []
        if dropCheckPending {
            dropCheckPending = false
            for mount in ledger.snapshot.volumes.keys {
                if let d = GrowthDetector.driveDrop(mount: mount, data: ledger.snapshot, now: now(), th: settings.growthThresholds) {
                    drop = d
                    batch.insert(d, at: 0)
                }
            }
        }
        notify(batch)
    }

    /// Every disk check (15 minutes, on wake): free space into the ledger, the drive-drop rule, the
    /// weekly summary.
    func freeChecked(_ readings: [VolumeReading]) {
        guard let ledger else { return }
        let t = now()
        ledger.update { d in for r in readings { d.recordFree(mount: r.mount, name: r.name, bytes: r.freeBytes, at: t) } }
        let data = ledger.snapshot
        for r in readings {
            guard let d = GrowthDetector.driveDrop(mount: r.mount, data: data, now: t, th: settings.growthThresholds) else { continue }
            drop = d
            if d.window <= 3600, !store.isScanning, (data.lastDropRescan ?? .distantPast) < t.addingTimeInterval(-3600) {
                // Measure what changed again first, then name the causes (SPEC §9.2).
                ledger.update { $0.lastDropRescan = t }
                dropCheckPending = true
                let changed = Array(store.changed.keys)
                store.rescan(only: changed.isEmpty ? SweeperStore.agentOrder.filter(store.isEnabled) : changed)
                return
            } else if d.window > 3600 {
                notify([d])
            }
        }
        if let d = drop, t.timeIntervalSince(d.date) > GrowthDetector.day { drop = nil }
        weeklyIfDue(at: t)
    }

    // MARK: Notices

    private func notify(_ findings: [GrowthFinding]) {
        guard let ledger, !findings.isEmpty, settings.growthEnabled, !diskAlertShowing() else { return }
        let t = now()
        let chosen = GrowthDetector.toNotify(findings, data: ledger.snapshot, muted: settings.growthMuted, now: t)
        // A drive drop is its own notice; otherwise one notice for all items, the largest first.
        let lead = chosen.first { $0.kind == .driveDrop }
        let group = lead.map { [$0] } ?? chosen.filter { $0.kind != .bigFile }.sorted { $0.delta > $1.delta }
        let files = chosen.filter { $0.kind == .bigFile }
        guard let n = AppNotification.growth(group.isEmpty ? files : group, environment: environment) else { return }
        post(n)
        ledger.update { d in
            for f in chosen { d.notified[f.key] = t }
            d.sent.append(t)
        }
    }

    /// Sunday 10:00 (or the first check after it), when at least 20 GB is safe to clean.
    func weeklyIfDue(at t: Date) {
        guard let ledger, settings.growthWeekly, store.lastScan != nil, !store.isScanning else { return }
        let cal = Calendar.current
        guard let due = cal.nextDate(after: t.addingTimeInterval(-7 * GrowthDetector.day),
                                     matching: DateComponents(hour: 10, minute: 0, weekday: 1),
                                     matchingPolicy: .nextTime), due <= t else { return }
        let data = ledger.snapshot
        guard (data.lastWeekly ?? .distantPast) < due else { return }
        let safe = store.overview.safeBytes
        if safe >= 20 * GrowthDetector.gb, settings.growthEnabled || settings.growthWeekly {
            post(.growthWeekly(safeBytes: safe, lastWeek: data.lastWeeklySafeBytes, environment: environment))
        }
        ledger.update { $0.lastWeekly = t; $0.lastWeeklySafeBytes = safe }
    }

    // MARK: UI

    func refresh() {
        guard let ledger else { return }
        let t = now()
        let data = ledger.snapshot
        growers = GrowthDetector.topGrowers(data, window: 7 * GrowthDetector.day, now: t, limit: 5)
        recent = recent.filter { t.timeIntervalSince($0.date) < GrowthDetector.day }
        if recent.isEmpty {
            // After a relaunch: the last day's growth, from the ledger.
            recent = data.items.keys.isEmpty ? [] : Category.allCases.flatMap {
                GrowthDetector.afterMeasure($0, data: data, now: data.categories[$0.rawValue]?.last?.t ?? .distantPast,
                                            th: settings.growthThresholds)
            }.filter { t.timeIntervalSince($0.date) < GrowthDetector.day }
        }
    }

    func finding(for itemID: String) -> GrowthFinding? { store.growth.finding(for: itemID) }
    var unseen: [GrowthFinding] { store.growth.unseen }

    func markSeen(_ keys: [String]) {
        let new = keys.filter { !seen.contains($0) }
        guard !new.isEmpty else { return }
        seen.formUnion(new)
        let t = now()
        ledger?.update { d in for k in new { d.seen[k] = t } }
    }

    /// The item's page, its row highlighted and its detail open.
    func open(itemID: String?, category: Category?) {
        guard let c = category ?? itemID.flatMap({ id in ledger?.snapshot.items[id].flatMap { Category(rawValue: $0.category) } }) else {
            store.route = .overview
            return
        }
        markSeen(recent.filter { $0.itemID == itemID || ($0.itemID == nil && $0.category == c) }.map(\.key))
        store.route = .category(c)
        if let id = itemID { store.focus(itemID: id, in: c) }
    }

    /// "Ignore this item": no growth notice for it for 30 days.
    func mute(_ key: String) {
        var m = settings.growthMuted
        m[key] = now().addingTimeInterval(30 * GrowthDetector.day)
        settings.growthMuted = m
        markSeen([key])
    }

    /// Size history of an item (detail panel chart), and its latest profile.
    func history(_ itemID: String) -> (points: [SizePoint], profile: ItemProfile?) {
        guard let e = ledger?.snapshot.items[itemID] else { return ([], nil) }
        return (e.points, e.profile)
    }
}
