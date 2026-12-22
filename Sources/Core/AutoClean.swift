import Foundation

// MARK: - Automatic cleaning (SPEC §9)
//
// Pure pieces, each testable with a fake clock:
//   CleanScheduleSpec   reads `autoClean.schedule` ("weekly:sun@02:00", "daily@02:00")
//   AutoCleanConfig     the settings that drive it
//   AutoCleanSelector   which scanned items an automatic run may touch
//   AutoCleanScheduler  whether a run is due now (schedule slot, low space, reclaimable size)
//   AutoCleanRun        one run: scan → plan → 60 s notice (cancellable) → rescan → Executor(.auto) → result
// The app glue (timers, wake, notifications) lives in AutoCleanController.

/// A parsed `autoClean.schedule` value.
struct CleanScheduleSpec: Equatable {
    enum Repeat: Equatable {
        case daily
        /// Calendar weekday: 1 = Sunday … 7 = Saturday.
        case weekly(weekday: Int)
    }

    var rule: Repeat
    var hour: Int
    var minute: Int

    static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /// "daily@02:00" or "weekly:sun@02:00"; nil for anything else (the schedule is then off).
    init?(_ raw: String) {
        let parts = raw.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let time = parts[1].split(separator: ":")
        guard time.count == 2, let h = Int(time[0]), let m = Int(time[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        hour = h
        minute = m
        let head = parts[0]
        if head == "daily" {
            rule = .daily
        } else if head.hasPrefix("weekly:"), let i = Self.weekdays.firstIndex(of: String(head.dropFirst("weekly:".count))) {
            rule = .weekly(weekday: i + 1)
        } else {
            return nil
        }
    }

    private var components: DateComponents {
        var c = DateComponents(hour: hour, minute: minute, second: 0)
        if case .weekly(let d) = rule { c.weekday = d }
        return c
    }

    /// The first slot strictly after `date`.
    func nextSlot(after date: Date, calendar: Calendar) -> Date? {
        calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime, direction: .forward)
    }

    /// The latest slot at or before `date`.
    func previousSlot(atOrBefore date: Date, calendar: Calendar) -> Date? {
        calendar.nextDate(after: date.addingTimeInterval(1), matching: components, matchingPolicy: .nextTime, direction: .backward)
    }
}

/// Settings that drive automatic cleaning, read once per evaluation.
struct AutoCleanConfig: Equatable {
    var enabled: Bool
    var freeBelowGB: Int?
    var reclaimAboveGB: Int?
    /// Raw `autoClean.schedule` (nil = off).
    var scheduleRaw: String?
    var categories: Set<Category>
    var graceSeconds: Int

    var schedule: CleanScheduleSpec? { scheduleRaw.flatMap(CleanScheduleSpec.init) }

    init(enabled: Bool, freeBelowGB: Int? = nil, reclaimAboveGB: Int? = nil, scheduleRaw: String? = nil,
         categories: Set<Category> = [.caches, .build], graceSeconds: Int = AppSettings.minimumGraceSeconds) {
        self.enabled = enabled
        self.freeBelowGB = freeBelowGB
        self.reclaimAboveGB = reclaimAboveGB
        self.scheduleRaw = scheduleRaw
        self.categories = categories.subtracting(AutoCleanSelector.neverAuto)
        self.graceSeconds = max(AppSettings.minimumGraceSeconds, graceSeconds)
    }

    init(settings s: AppSettings) {
        self.init(enabled: s.autoCleanEnabled, freeBelowGB: s.autoCleanFreeBelowGB, reclaimAboveGB: s.autoCleanReclaimAboveGB,
                  scheduleRaw: s.autoCleanSchedule, categories: s.effectiveAutoCleanCategories, graceSeconds: s.autoCleanGraceSeconds)
    }
}

// MARK: - Selection

/// What an automatic run may touch (SPEC §4.7, §9). The Executor applies the same rule again.
enum AutoCleanSelector {
    /// Categories that are never cleaned automatically, whatever is stored.
    static let neverAuto: Set<Category> = AppSettings.neverAutoClean

    /// Why an item may not be cleaned automatically, or nil when it may.
    static func refusal(_ item: CleanItem, categories: Set<Category>) -> String? {
        guard let action = item.action else { return L("No action") }
        // SPEC §4 invariant 18: nothing that runs is ever stopped automatically.
        if action.isRunningAction || item.category.isRunning { return L("Running processes are never stopped automatically") }
        // The user's files only ever go to the Trash, automatic or not.
        if item.category.isUserFiles, action.kind != .trash { return L("Your files only go to the Trash") }
        switch action.kind {
        case .simctlShutdown: return L("Auto clean never shuts down simulators")
        case .simctlErase: return L("Auto clean never erases simulators")
        case .delete: break
        // Permanent beyond caches: only in a category the user turned on separately, with a confirmation.
        case .gitWorktreeRemove where item.category == .worktrees: break
        case .simctlDelete where item.category == .simulators: break
        // The single exception for the user's files: old screenshots go to the Trash, with their own
        // switch (`screenshots.autoTrash`). Never `delete`, never installers.
        case .trash where item.category == .screenshots && action.paths == [item.path]: break
        default: return L("Auto clean only deletes caches")
        }
        guard item.safety == .safe else { return L("Auto clean only touches safe items") }
        guard !neverAuto.contains(item.category), categories.contains(item.category) else {
            return item.category == .screenshots ? L("Automatic Trash for screenshots is off")
                                                 : L("Category not enabled for auto clean")
        }
        return nil
    }

    static func isEligible(_ item: CleanItem, categories: Set<Category>) -> Bool {
        item.isSelectable && refusal(item, categories: categories) == nil
    }

    static func select(_ items: [CleanItem], categories: Set<Category>) -> [CleanItem] {
        items.filter { isEligible($0, categories: categories) }
    }
}

// MARK: - Scheduling

/// Why a run started.
enum AutoCleanReason: Equatable {
    case schedule(Date)
    case lowSpace(freeBytes: Int64)
    case reclaimable(bytes: Int64)
}

/// What the scheduler remembers between launches (`autoclean-state.json` in the data folder).
struct AutoCleanState: Codable, Equatable {
    /// Last run started or cancelled; condition triggers wait `conditionCooldown` after it.
    var lastAttempt: Date?
    /// Schedule slots at or before this date are used up (run, cancelled, or before the schedule was set).
    var scheduleAnchor: Date?
    /// The setting the anchor belongs to ("on|weekly:sun@02:00"); a change resets the anchor.
    var anchorKey: String?

    mutating func markAttempt(_ now: Date) {
        lastAttempt = now
        scheduleAnchor = now
    }
}

struct AutoCleanScheduler {
    var calendar: Calendar = .current
    /// A met condition (low space, large reclaim) does not start another run sooner than this after
    /// the last run or cancel, so a disk that stays full does not prompt every 15 minutes.
    var conditionCooldown: TimeInterval = 6 * 3600

    static let gb: Int64 = 1_000_000_000

    private func key(_ config: AutoCleanConfig) -> String {
        (config.enabled ? "on|" : "off|") + (config.scheduleRaw ?? "")
    }

    /// Whether a run is due now. Turning auto clean on or changing the schedule never fires a slot
    /// that is already past; a slot missed while the Mac slept fires once on the next evaluation.
    /// - Parameters:
    ///   - allowed: `AppEnvironment.autoCleanAllowed` (false in the dev build: never due).
    ///   - freeBytes: lowest free space among the watched volumes, if known.
    ///   - reclaimableBytes: size of what a run would clean right now, if known.
    func evaluate(_ config: AutoCleanConfig, state: inout AutoCleanState, now: Date, allowed: Bool,
                  freeBytes: Int64?, reclaimableBytes: Int64?) -> AutoCleanReason? {
        let k = key(config)
        if state.anchorKey != k {
            state.anchorKey = k
            state.scheduleAnchor = now
        }
        guard allowed, config.enabled, !config.categories.isEmpty else { return nil }

        if let spec = config.schedule, let slot = spec.previousSlot(atOrBefore: now, calendar: calendar),
           slot > (state.scheduleAnchor ?? .distantPast) {
            return .schedule(slot)
        }

        if let last = state.lastAttempt, now.timeIntervalSince(last) < conditionCooldown { return nil }
        if let limit = config.freeBelowGB, let free = freeBytes, free < Int64(limit) * Self.gb {
            return .lowSpace(freeBytes: free)
        }
        if let limit = config.reclaimAboveGB, let bytes = reclaimableBytes, bytes > Int64(limit) * Self.gb {
            return .reclaimable(bytes: bytes)
        }
        return nil
    }

    /// When the next schedule slot falls (for a timer); nil when nothing is scheduled.
    func nextScheduledDate(_ config: AutoCleanConfig, after now: Date, allowed: Bool) -> Date? {
        guard allowed, config.enabled, let spec = config.schedule else { return nil }
        return spec.nextSlot(after: now, calendar: calendar)
    }
}

// MARK: - One run

/// The plan announced in the 60-second notice.
struct AutoCleanPlan: Equatable {
    var items: [CleanItem]
    var bytes: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    var ids: Set<String> { Set(items.map(\.id)) }

    /// "Caches & downloads (12), Xcode build cache (3)"
    var summary: String {
        var order: [Category] = []
        var counts: [Category: Int] = [:]
        for i in items {
            if counts[i.category] == nil { order.append(i.category) }
            counts[i.category, default: 0] += 1
        }
        order.sort { (Category.allCases.firstIndex(of: $0) ?? 0) < (Category.allCases.firstIndex(of: $1) ?? 0) }
        return order.map { "\($0.title) (\(L10n.number(counts[$0]!, L10n.current)))" }.joined(separator: ", ")
    }

    /// Everything in the plan rebuilds itself (only cache deletes).
    var onlyCaches: Bool { items.allSatisfy { $0.action?.kind == .delete } }

    /// Old screenshots moved to the Trash, plus (maybe) cache deletes: nothing is lost for good.
    var onlyCachesAndTrash: Bool {
        items.allSatisfy { $0.action?.kind == .delete || ($0.category == .screenshots && $0.action?.kind == .trash) }
    }
}

/// Phase of the current automatic run, for the menu bar.
enum AutoCleanPhase: Equatable {
    case idle
    case preparing
    case countdown(deadline: Date, plan: AutoCleanPlan)
    case running(plan: AutoCleanPlan)
}

/// Result of one run.
enum AutoCleanResult: Equatable {
    case notAllowed
    case nothingToClean
    case cancelled
    /// The 60-second notice could not be shown (notifications not allowed): nothing was cleaned.
    case noticeUnavailable
    /// Another clean was running (the command line, another copy of the app): nothing was cleaned.
    case busy
    case finished(done: Int, skipped: Int, failed: Int, bytes: Int64, dryRun: Bool)
}

/// Everything a run touches, injected so tests drive it with a fake clock and fake executor.
struct AutoCleanDependencies {
    /// Scans the categories and returns every item found (fresh scan, not a cache).
    var scan: (Set<Category>) async -> [CleanItem]
    /// Runs the Executor with `trigger: .auto`; nil = another clean is running, nothing was touched.
    var execute: ([CleanItem]) async -> [ExecutionOutcome]?
    /// Waits for the grace period; returns early if the run was cancelled.
    var sleep: (TimeInterval) async -> Void
    var now: () -> Date
    var notifier: Notifying
    var environment: AppEnvironment
    /// Free space after the run, for the result notification (lowest watched volume).
    var freeSpace: @MainActor () -> (name: String, bytes: Int64)? = { nil }
    /// Read again after the notice: turning automatic cleaning off cancels a pending run.
    var stillEnabled: @MainActor () -> Bool = { true }
}

/// One automatic run, start to end (SPEC §9). Cancel any time before the Executor starts.
@MainActor
final class AutoCleanRun {
    let config: AutoCleanConfig
    let reason: AutoCleanReason
    let deps: AutoCleanDependencies
    private(set) var phase: AutoCleanPhase = .idle { didSet { onPhase?(phase) } }
    private(set) var isCancelled = false
    var onPhase: ((AutoCleanPhase) -> Void)?

    nonisolated static let pendingID = "autoclean.pending"
    nonisolated static let doneID = "autoclean.done"

    init(config: AutoCleanConfig, reason: AutoCleanReason, deps: AutoCleanDependencies) {
        self.config = config
        self.reason = reason
        self.deps = deps
    }

    /// "Cancel this time": nothing runs; the pending notice is withdrawn.
    func cancel() {
        guard !isCancelled else { return }
        if case .running = phase { return }   // the Executor already started; it re-checks every item
        isCancelled = true
        phase = .idle
        deps.notifier.withdraw(id: Self.pendingID)
    }

    var plan: AutoCleanPlan? {
        switch phase {
        case .countdown(_, let p), .running(let p): return p
        default: return nil
        }
    }

    func run() async -> AutoCleanResult {
        defer { phase = .idle }
        // The dev build never cleans automatically, whoever calls this.
        guard deps.environment.autoCleanAllowed, config.enabled else { return .notAllowed }
        let cats = config.categories
        phase = .preparing
        let first = AutoCleanPlan(items: AutoCleanSelector.select(await deps.scan(cats), categories: cats))
        if isCancelled { return .cancelled }
        guard !first.items.isEmpty else { return .nothingToClean }

        // Never clean without a notice the user can see and cancel.
        guard await deps.notifier.canAlert() else { return .noticeUnavailable }
        if isCancelled || !deps.stillEnabled() { return .cancelled }

        let grace = TimeInterval(config.graceSeconds)
        phase = .countdown(deadline: deps.now().addingTimeInterval(grace), plan: first)
        deps.notifier.post(.autoCleanPending(plan: first, seconds: config.graceSeconds, environment: deps.environment))
        await deps.sleep(grace)
        if isCancelled { return .cancelled }   // cancel() already withdrew the notice
        if !deps.stillEnabled() { cancel(); return .cancelled }

        // Rescan: only items announced in the notice and still eligible now.
        let fresh = AutoCleanSelector.select(await deps.scan(cats), categories: cats).filter { first.ids.contains($0.id) }
        if isCancelled { return .cancelled }   // cancel() already withdrew the notice
        if !deps.stillEnabled() { cancel(); return .cancelled }
        deps.notifier.withdraw(id: Self.pendingID)
        guard !fresh.isEmpty else { return .nothingToClean }
        let plan = AutoCleanPlan(items: fresh)
        phase = .running(plan: plan)
        guard let outcomes = await deps.execute(plan.items) else { return .busy }
        let done = outcomes.filter { $0.result == .done }
        let bytes = done.reduce(Int64(0)) { $0 + ($1.item.bytes ?? 0) }
        let dryRun = outcomes.contains(where: \.dryRun)
        let result = AutoCleanResult.finished(done: done.count,
                                              skipped: outcomes.filter { $0.result == .skipped }.count,
                                              failed: outcomes.filter { $0.result == .failed }.count,
                                              bytes: bytes, dryRun: dryRun)
        deps.notifier.post(.autoCleanDone(plan: AutoCleanPlan(items: done.map(\.item)), bytes: bytes, attempted: outcomes.count,
                                          dryRun: dryRun, free: deps.freeSpace(), environment: deps.environment))
        return result
    }
}

// MARK: - State file

/// Reads and writes `AutoCleanState` in the app's data folder (per bundle id: the dev build never
/// shares it with the installed app).
struct AutoCleanStateStore {
    let url: URL

    init(directory: URL = AppEnvironment.current.dataDirectory) {
        url = directory.appendingPathComponent("autoclean-state.json")
    }

    func load() -> AutoCleanState {
        guard let data = try? Data(contentsOf: url) else { return AutoCleanState() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(AutoCleanState.self, from: data)) ?? AutoCleanState()
    }

    func save(_ s: AutoCleanState) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(s) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
