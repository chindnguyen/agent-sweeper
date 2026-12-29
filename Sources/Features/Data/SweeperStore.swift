import Foundation
import SwiftUI
import AppKit

enum Route: Hashable {
    case overview
    case category(Category)
    /// A page of the Running group (SPEC §15.4).
    case running(RunningPage)
}

/// Per-page UI state: filter, grouping, selection, which groups are collapsed / fully shown.
struct PageState: Equatable {
    var filter: ItemFilter
    var groupBy: GroupBy
    var selection: Selection
    /// User overrides of the default (the first 3 groups and the "No grouping" list open, others collapsed).
    var collapsed: [String: Bool] = [:]
    /// Groups showing every row instead of the first `rowLimit`.
    var expanded: Set<String> = []
    /// Item whose detail panel is open (one per page); a row click toggles it.
    var detail: String?
    /// Active column sort, always shown on its header; starts at the category's default.
    var sort: ColumnSort

    static let rowLimit = 6
    /// Groups open when a page is first shown (DESIGN §4).
    static let openByDefault = 3

    static func startsCollapsed(_ g: DisplayGroup, at index: Int) -> Bool {
        g.kind != .flat && index >= openByDefault
    }

    init(category: Category, items: [CleanItem]) {
        filter = ItemFilter.defaultFor(items)
        groupBy = GroupBy.defaultFor(category)
        selection = Selection()  // nothing is picked until the user ticks it (SPEC §3)
        sort = ColumnSort.defaultFor(category)
    }

    /// The first `openByDefault` groups start open, the rest collapsed; the single group of
    /// "No grouping" always starts open (DESIGN §4). A group's start state is fixed the first time it
    /// shows (`seedDefaults`), so re-sorting (the Running pages' refresh, a filter change) never opens
    /// or closes a group by itself; what the user opens or closes is kept.
    func isCollapsed(_ g: DisplayGroup, at index: Int) -> Bool {
        collapsed[g.id] ?? PageState.startsCollapsed(g, at: index)
    }

    /// Records the start state of groups seen for the first time; false when nothing was new.
    mutating func seedDefaults(_ groups: [DisplayGroup]) -> Bool {
        var changed = false
        for (i, g) in groups.enumerated() where collapsed[g.id] == nil {
            collapsed[g.id] = PageState.startsCollapsed(g, at: i)
            changed = true
        }
        return changed
    }

    /// True when every group shown is open (the toolbar then offers "Collapse all").
    func allExpanded(_ groups: [DisplayGroup]) -> Bool {
        groups.enumerated().allSatisfy { !isCollapsed($0.element, at: $0.offset) }
    }

    /// Expand all / Collapse all for the groups shown.
    mutating func setCollapsed(_ groups: [DisplayGroup], _ value: Bool) {
        for g in groups { collapsed[g.id] = value }
    }
}

/// A manual clean while it runs (SPEC §9.3): the progress card at the top of the page, which turns
/// into the result banner or the "Reclaimed" card when the Executor returns.
struct CleanProgress: Equatable {
    var total: Int
    /// Size of everything that was confirmed (the bar's end).
    var totalBytes: Int64
    /// Items the Executor has finished (done, skipped or failed).
    var finished = 0
    var done = 0
    var skipped = 0
    var failed = 0
    /// Bytes of the `done` items so far.
    var bytes: Int64 = 0
    /// The item being checked again and cleaned right now.
    var currentCategory: Category?
    var currentTitle: String?
    var dryRun = false

    init(items: [CleanItem]) {
        total = items.count
        totalBytes = items.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
    }

    /// The Executor is about to run `item` (`outcome` nil) or finished it.
    mutating func note(_ index: Int, _ item: CleanItem, _ outcome: ExecutionOutcome?) {
        currentCategory = item.category
        currentTitle = item.title
        guard let outcome else { return }
        finished = index + 1
        dryRun = dryRun || outcome.dryRun
        switch outcome.result {
        case .done: done += 1; if !item.category.isRunning { bytes += max(0, item.bytes ?? 0) }   // RAM is not disk freed
        case .skipped: skipped += 1
        case .failed: failed += 1
        }
    }

    var fraction: Double { total == 0 ? 1 : Double(finished) / Double(total) }
}

/// Outcome of one clean, shown as a banner after the Executor returns.
struct CleanReport: Equatable {
    var done: Int
    var skipped: Int
    var failed: Int
    var bytes: Int64
    /// A few "title: reason" lines for skipped/failed items.
    var notes: [String]

    /// True for a simulator shutdown report ("Shut down 1 · skipped 0 · failed 0").
    var shutdown = false
    /// True for stopped processes or containers ("Stopped 2 · skipped 0 · failed 1").
    var stop = false
    /// True for an erased simulator ("Erased 1 · skipped 0 · failed 0 · 25.1 GB").
    var erase = false
    /// Dev build: nothing was run, only recorded.
    var dryRun = false

    init(outcomes: [ExecutionOutcome], shutdown: Bool = false, stop: Bool = false, erase: Bool = false) {
        self.shutdown = shutdown
        self.stop = stop
        self.erase = erase
        dryRun = outcomes.contains(where: \.dryRun)
        done = outcomes.filter { $0.result == .done }.count
        skipped = outcomes.filter { $0.result == .skipped }.count
        failed = outcomes.filter { $0.result == .failed }.count
        // A stopped process frees memory, not disk (SPEC §4 invariant 20): never counted as freed.
        bytes = outcomes.filter { $0.result == .done && !$0.item.category.isRunning }.reduce(0) { $0 + ($1.item.bytes ?? 0) }
        notes = outcomes.filter { $0.result != .done }.prefix(4).map { "\($0.item.title): \($0.reason)" }
    }

    var summary: String {
        let tail = dryRun ? L(" · dry run, nothing changed") : ""
        if shutdown { return L("Shut down \(done) · skipped \(skipped) · failed \(failed)") + tail }
        if stop { return L("Stopped \(done) · skipped \(skipped) · failed \(failed)") + tail }
        if erase {
            return L("Erased \(done) · skipped \(skipped) · failed \(failed)") + (bytes > 0 ? " · \(Fmt.bytes(bytes))" : "") + tail
        }
        return tail.isEmpty ? plainSummary : plainSummary + tail
    }

    private var plainSummary: String {
        L("Cleaned \(done) · skipped \(skipped) · failed \(failed)")
            + (bytes > 0 ? " · \(Fmt.bytes(bytes))" : "")
    }
}

@MainActor
final class SweeperStore: ObservableObject {
    let provider: ScanProvider
    var now: () -> Date

    @Published var route: Route = .overview {
        // A row waiting to be shown belongs to its page: leaving that page drops it.
        didSet { if let t = scrollTarget, route != .category(t.category) { scrollTarget = nil } }
    }

    /// The Settings popup over the main window (DESIGN §4). Changes save at once; the rescans they
    /// need run when it closes (`onSettingsClosed`).
    @Published private(set) var showingSettings = false
    var onSettingsClosed: (() -> Void)?

    func closeSettings() {
        guard showingSettings else { return }
        showingSettings = false
        onSettingsClosed?()
        // The Running settings may have changed (on/off, thresholds): read again, or forget.
        if runningEnabled { refreshRunning() } else {
            running = nil
            if case .running = route { route = .overview }
        }
    }

    /// Settings changed the project folders: rescan everything.
    func scanSettingsSaved() { rescan() }
    @Published private(set) var scans: [Category: CategoryScan] = [:] { didSet { cachedOverview = nil } }
    /// `overview` is read by every redraw of the window and the menu: computed once per scan change.
    private var cachedOverview: OverviewStats?
    @Published private(set) var scanning: Set<Category> = []
    /// True from the start of a scan until its `.completed` event.
    @Published private(set) var isScanning = false
    /// Categories of the current scan that have not reported `.finished` yet.
    @Published private(set) var pendingScan: Set<Category> = []
    private var scanTotal = 0
    @Published private(set) var lastScan: Date?
    /// When each category's list was last read: a partial rescan moves `lastScan` without reading them all.
    private(set) var scannedAt: [Category: Date] = [:]
    @Published private(set) var disk: DiskStatus?
    @Published private(set) var history: [HistoryEntry] = []
    @Published var pages: [Category: PageState] = [:]
    /// The confirmation sheet being shown, if any.
    @Published var confirm: ConfirmModel?
    /// The "Shut down simulator?" sheet, if shown. Separate from `confirm`: a shutdown is not a clean.
    @Published var shutdown: ShutdownModel?
    /// The "Erase <device>?" sheet, if shown. Separate from `confirm`: an erase is not a clean.
    @Published var erase: EraseModel?
    @Published private(set) var isCleaning = false
    /// The manual clean running now, item by item (nil when none runs).
    @Published private(set) var cleanProgress: CleanProgress?
    @Published var report: CleanReport?
    /// The "Reclaimed X GB" card (SPEC §9.3) after a manual clean of 5 GB or more; it stands in for
    /// the result banner on the Overview until closed, the next scan finishes or the app quits.
    @Published private(set) var share: ShareSummary?
    /// Whether to offer the card at all (`share.prompt`, wired by the app).
    var sharePromptEnabled: () -> Bool = { true }
    /// "Don't suggest sharing again" on the card: turns `share.prompt` off (wired by the app).
    var onDisableSharePrompt: (() -> Void)?
    /// Counts scans, so the card outlives the rescan its own clean starts but not the next one.
    private var scanGeneration = 0
    private var shareGeneration = 0
    /// Free space when the last scan finished, for "−1.2 GB since 09:48".
    @Published private(set) var diskAtScan: DiskStatus?
    /// Categories whose folders changed after their last scan, with when that was first noticed.
    @Published private(set) var changed: [Category: Date] = [:]
    /// Free-space samples and per-scan category totals (overview chart and sparklines).
    @Published private(set) var trendSamples: [TrendSample] = []
    @Published var trendRange: TrendRange = .week
    /// Cleanup history sheet: open, and which run (minute) to scroll to.
    @Published private(set) var showingHistory = false
    @Published private(set) var historyFocus: Int?

    /// Opens the history sheet, scrolled to the run at `date` when given (chart marker, card row).
    func openHistory(at date: Date? = nil) {
        historyFocus = date.map(CleanupRun.minute(of:))
        showingHistory = true
    }

    func closeHistory() { showingHistory = false }
    /// Whether the live reading is running (the overview shows LIVE only then).
    @Published private(set) var isLive = false

    private var scanTask: Task<Void, Never>?
    private let trend: TrendStore
    private var liveTimer: Timer?
    private var watcher: AnyObject?

    init(provider: ScanProvider, now: @escaping () -> Date = Date.init) {
        self.provider = provider
        self.now = now
        trend = provider.makeTrendStore()
        trendSamples = trend.samples
    }

    // MARK: Live (free space every few seconds, folder watching)

    static let liveInterval: TimeInterval = 5

    /// Starts the live reading of free space and the folder watch (main window open).
    func startLive() {
        guard liveTimer == nil else { return }
        isLive = true
        let t = Timer(timeInterval: Self.liveInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickLive() }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
        watcher = provider.watchChanges(categories) { [weak self] c in
            Task { @MainActor in self?.noteChange(c) }
        }
    }

    static func visiblyDifferent(_ a: DiskStatus?, _ b: DiskStatus?) -> Bool {
        guard let a, let b else { return (a == nil) != (b == nil) }
        let step: Int64 = 50_000_000
        if a.name != b.name || a.totalBytes != b.totalBytes || a.others.map(\.name) != b.others.map(\.name) { return true }
        if abs(a.freeBytes - b.freeBytes) >= step { return true }
        return zip(a.others, b.others).contains { abs($0.freeBytes - $1.freeBytes) >= step }
    }

    func stopLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        watcher = nil
        isLive = false
    }

    /// One live tick: re-read free space, and keep a sample every 15 minutes for the chart.
    func tickLive() {
        let fresh = provider.diskStatus()
        // Publishing redraws the whole window: only when the change can be seen (≥ 50 MB).
        if Self.visiblyDifferent(fresh, disk) { disk = fresh }
        if let d = fresh, trend.needsPeriodicSample(now: now()) { record(TrendSample(date: now(), freeBytes: d.freeBytes)) }
    }

    /// A watched folder changed. Ignored while that category is being scanned or a clean runs
    /// (our own writes), and for categories never scanned.
    func noteChange(_ c: Category) {
        guard !isPending(c), !isCleaning, scans[c] != nil, changed[c] == nil else { return }
        changed[c] = now()
    }

    private func record(_ sample: TrendSample) {
        trend.append(sample)
        trendSamples = trend.samples
    }

    /// Per category for the trend: the cleanable count always, the byte total when sizes are known.
    private func categoryValues() -> [String: Double] {
        var out: [String: Double] = [:]
        // Only categories measured to the end: a total read while sizes are still coming in made the
        // trend jump (simulators 9.5 → 139 GB in minutes) and would look like growth.
        for card in overview.cards where !isPending(card.category) && !isMeasuring(card.category) {
            out[TrendMath.key(card.category, bytes: false)] = Double(card.selectableCount)
            if card.hasBytes { out[TrendMath.key(card.category, bytes: true)] = Double(card.totalBytes) }
        }
        return out
    }

    /// Agent categories in sidebar order, then the user's files (DESIGN §8).
    var categories: [Category] { Self.agentOrder + Category.fileCategories }
    static let agentOrder: [Category] = [.simulators, .caches, .sessions, .build, .worktrees, .agentData]

    /// Off categories are not scanned; the user's files start off (SPEC §13).
    func isEnabled(_ c: Category) -> Bool { provider.enabledCategories.contains(c) }

    /// Growth watching (SPEC §9.2): a category finished measuring / a scan ended (wired by the app).
    var onCategoryComplete: ((Category) -> Void)?
    var onScanCompleted: (() -> Void)?
    /// A read of what runs landed (battery mode evaluates it).
    var onRunningApplied: (() -> Void)?
    /// The row opened from a growth notice or the overview: highlighted for a few seconds.
    @Published var highlighted: String?
    /// What growth watching found (SPEC §9.2), kept current by `GrowthMonitor`.
    @Published var growth = GrowthState()
    /// Opens a growth finding (wired to `GrowthMonitor.open`, which also marks it seen).
    var onOpenGrowth: ((String?, Category?) -> Void)?

    func openGrowth(itemID: String?, category: Category?) {
        if let h = onOpenGrowth { h(itemID, category); return }
        guard let c = category else { return }
        route = .category(c)
        if let id = itemID { focus(itemID: id, in: c) }
    }

    /// What became of a Fast growth item that the latest scan of its category no longer lists.
    enum GoneStatus: Equatable {
        /// Moved to the Trash by Agent Sweeper.
        case trashed
        /// Cleaned by Agent Sweeper (deleted, `git worktree remove`, `simctl delete`…).
        case cleaned
        /// Removed outside the app.
        case gone
    }

    /// nil while the item is listed, while it is not known yet (no finished scan of its category, or
    /// one that could not read its list), or when its folder is still there (an unplugged project
    /// drive, a folder no longer scanned). While a rescan runs, the last finished scan decides.
    func goneStatus(itemID: String, category c: Category) -> GoneStatus? {
        guard let s = scans[c], s.complete, s.problem == nil, !s.items.contains(where: { $0.id == itemID }) else { return nil }
        let entry = provider.ledger?.snapshot.items[itemID]
        if let path = entry?.path, FS.exists(path) { return nil }
        let since = entry?.points.last?.t ?? .distantPast
        if let path = entry?.path,
           let h = history.last(where: { $0.category == c && $0.path == path && $0.result == .done
                                         && $0.dryRun != true && $0.date >= since }) {
            return h.action == .trash ? .trashed : .cleaned
        }
        return .gone
    }

    /// An item's size history from the ledger (detail chart), with its latest profile.
    func growthHistory(_ itemID: String) -> (points: [SizePoint], profile: ItemProfile?) {
        guard let e = provider.ledger?.snapshot.items[itemID] else { return ([], nil) }
        return (e.points, e.profile)
    }

    /// Shows an item: every filter off, its group open with all its rows, its detail open, the page
    /// scrolled to it and the row highlighted for a few seconds.
    func focus(itemID: String, in c: Category) {
        guard isEnabled(c) else { return }   // an off category is never scanned: nothing to show
        update(c) { p in
            p.detail = itemID
            p.filter = .all
        }
        let title = (growth.growers + growth.recent).first { $0.itemID == itemID }?.title
            ?? scan(c).items.first { $0.id == itemID }?.title ?? ""
        scrollTarget = ScrollTarget(category: c, itemID: itemID, title: title)
        // Not listed yet (its scan is running): the page reveals it when the scan lists it.
        if scan(c).items.contains(where: { $0.id == itemID }) { reveal(itemID: itemID, in: c) }
    }

    /// Opens the item's group with all its rows and highlights the row. Run again by the page when it
    /// scrolls, since before the category's first scan there is no group to open yet.
    func reveal(itemID: String, in c: Category) {
        // Its group may be collapsed: open it, and show all its rows if it sits past the limit.
        if let g = groups(c).first(where: { $0.rows.contains { $0.id == itemID } }) {
            let index = g.rows.firstIndex { $0.id == itemID } ?? 0
            update(c) { p in
                p.collapsed[g.id] = false
                if index >= PageState.rowLimit { p.expanded.insert(g.id) }
            }
        }
        highlighted = itemID
        highlightToken += 1
        let token = highlightToken
        // Only the latest reveal clears it, so a second reveal gets its full few seconds.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.highlightToken == token { self?.highlighted = nil }
        }
    }
    private var highlightToken = 0

    /// Row the category page scrolls to once it is on screen (set by `focus`, cleared by the page).
    struct ScrollTarget: Equatable {
        var category: Category
        var itemID: String
        /// Shown while the page waits for the scan that lists the item.
        var title: String
    }
    @Published var scrollTarget: ScrollTarget?

    /// Whether a scroll target that `c` has not listed yet may still appear: a scan of `c` is running
    /// or has not completed it. Otherwise the item is gone, or nothing is going to scan it (the
    /// category is off), so the page drops the target instead of waiting for good.
    func awaitsScan(_ c: Category) -> Bool {
        isPending(c) || (isScanning && !scan(c).complete)
    }

    /// Opens Settings on a tab (wired by the app; nil in tests and snapshots).
    var onOpenSettings: ((SettingsTab?) -> Void)?

    /// Shows the Settings popup; nil keeps the tab it was last on.
    func openSettings(_ tab: SettingsTab? = nil) {
        onOpenSettings?(tab)
        showingSettings = true
    }

    /// "Turn on and scan" on an off page (screen 21): turns the category on and scans it. This is
    /// the first time the app reads its folder, so macOS may ask for access now.
    func enable(_ c: Category) {
        provider.setEnabled(c, true)
        categoryToggled(c, on: true)
    }

    /// Opening a category page: an enabled category with no results and nothing scanning it (its
    /// results were dropped, or its scan never ran) is scanned now rather than shown as "Nothing found".
    func ensureScanned(_ c: Category) {
        guard isEnabled(c), scans[c] == nil, !isPending(c), !isCleaning, lastScan != nil else { return }
        if isScanning { rescan() } else { rescan(c) }
    }

    /// A category was turned on or off (here or in Settings): scan it, or forget its results.
    func categoryToggled(_ c: Category, on: Bool) {
        objectWillChange.send()
        if on {
            if isScanning { rescan() } else { rescan(c) }
        } else {
            scans[c] = nil
            pages[c] = nil
            changed[c] = nil
            scannedAt[c] = nil
            pendingScan.remove(c)
            scanning.remove(c)
        }
    }

    // MARK: Scanning

    /// Rescans `only` (every category when nil). A partial rescan while a full scan runs becomes a full one.
    func rescan(only: [Category]? = nil) {
        let cats = (only == nil || isScanning) ? categories : only!
        scanTask?.cancel()
        beginScan(cats)
        disk = provider.diskStatus()
        history = provider.recentHistory()
        let stream = provider.scan(categories: cats)
        scanTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                self.apply(event)
            }
        }
    }

    /// Rescans one category (the card's "Rescan this" after its folders changed).
    func rescan(_ c: Category) {
        guard !isScanning else { return }
        scanTask?.cancel()
        beginScan([c])
        let stream = provider.scan(categories: [c])
        scanTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                // A one-category rescan keeps the overall "scanned at" time of the last full scan.
                if case .completed = event { self.finishPartialScan(); continue }
                self.apply(event)
            }
        }
    }

    private func finishPartialScan() {
        scanFinishedForShare()
        scanning.removeAll()
        pendingScan.removeAll()
        isScanning = false
        scanTotal = 0
    }

    /// Marks a scan of `cats` as running (called by `rescan`; tests and snapshots call it directly).
    func beginScan(_ cats: [Category]) {
        scanGeneration += 1
        isScanning = true
        pendingScan = Set(cats)
        scanTotal = cats.count
    }

    /// Whether `c` is being (re)scanned right now; its numbers may be stale until it finishes.
    func isPending(_ c: Category) -> Bool { scanning.contains(c) || pendingScan.contains(c) }

    /// Listed but sizes not measured yet: the headline would be an item count, so show a spinner.
    func isMeasuring(_ c: Category) -> Bool { scans[c]?.measuringSizes ?? false }

    /// Categories finished out of the current scan, for the progress bar.
    var scanProgress: (done: Int, total: Int) {
        let total = max(scanTotal, pendingScan.count)
        return (total - pendingScan.count, total)
    }

    /// Applies one scan event (also used by tests and snapshots to load data synchronously).
    func apply(_ event: UIScanEvent) {
        switch event {
        case .started(let c):
            scanning.insert(c)
            isScanning = true
        case .finished(let scan):
            scanning.remove(scan.category)
            pendingScan.remove(scan.category)
            changed[scan.category] = nil
            scans[scan.category] = scan
            scannedAt[scan.category] = now()
            if var page = pages[scan.category] {
                page.selection.prune(to: scan.items)
                pages[scan.category] = page
            } else {
                pages[scan.category] = PageState(category: scan.category, items: scan.items)
            }
            if scan.complete { onCategoryComplete?(scan.category) }
        case .completed(let date):
            scanning.removeAll()
            pendingScan.removeAll()
            isScanning = false
            scanTotal = 0
            lastScan = date
            disk = provider.diskStatus()
            diskAtScan = disk
            scanFinishedForShare()
            if let d = disk { record(TrendSample(date: date, freeBytes: d.freeBytes, categoryValues: categoryValues())) }
            // SPEC §15.6: a snapshot of what runs with each scan (Docker only on its page).
            if runningEnabled { refreshRunning() } else { running = nil }
            onScanCompleted?()
        }
    }

    func load(_ scans: [CategoryScan], at date: Date) {
        disk = provider.diskStatus()
        history = provider.recentHistory()
        for s in scans { apply(.finished(s)) }
        apply(.completed(date))
    }

    // MARK: Page helpers

    func scan(_ c: Category) -> CategoryScan { scans[c] ?? CategoryScan(category: c, items: []) }

    func page(_ c: Category) -> PageState {
        pages[c] ?? PageState(category: c, items: scan(c).items)
    }

    func update(_ c: Category, _ change: (inout PageState) -> Void) {
        var p = page(c)
        change(&p)
        pages[c] = p
    }

    /// Fixes the start state (open/collapsed) of groups shown for the first time on a page.
    func seedGroupDefaults(_ c: Category) {
        var p = page(c)
        if p.seedDefaults(groups(c)) { pages[c] = p }
    }

    func groups(_ c: Category) -> [DisplayGroup] {
        let p = page(c)
        let groups = CategoryGrouping.groups(for: scan(c), filter: p.filter, groupBy: p.groupBy, home: provider.displayHome)
        return groups.map { g in var g = g; g.rows = p.sort.sorted(g.rows); return g }
    }

    func selectedItems(_ c: Category) -> [CleanItem] { page(c).selection.items(in: scan(c).items) }

    var overview: OverviewStats {
        if let o = cachedOverview { return o }
        let o = OverviewStats(scans: scans, categories: categories)
        cachedOverview = o
        return o
    }

    /// The button of a page summary. "Select N safe" shows the Safe filter and makes the selection
    /// exactly the cleanable `safe` items (never a kept one); "Review N" and "Show N kept" only change
    /// the filter.
    func applySummaryAction(_ action: PageSummary.Action, in c: Category) {
        let items = scan(c).items
        update(c) { page in
            switch action {
            case .selectSafe:
                // Replaces the selection: anything picked before (to review, hidden by the filter) is dropped.
                page.filter = .safe
                page.selection.set(items, selected: false)
                page.selection.set(items.filter { $0.safety == .safe }, selected: true)
            case .review:
                page.filter = .review
            case .showKept:
                page.filter = .keep
            case .quitAndReopen:
                break
            }
        }
    }

    // MARK: Cleaning (every path goes through the provider's Executor)

    func requestClean(_ c: Category) {
        let items = selectedItems(c)
        // Not while this category is being rescanned: the selection may be about to change.
        guard !items.isEmpty, !isPending(c) else { return }
        confirm = ConfirmModel(items: items)
    }

    /// "Clean N safe items" on the overview: safe items without a confirmation gate.
    func requestSafeClean() {
        let items = overview.safeCleanItems
        guard !items.isEmpty, !isScanning else { return }
        confirm = ConfirmModel(items: items)
    }

    func cancelConfirm() { confirm = nil }

    /// Runs the confirmed items through the Executor off the main thread, then rescans.
    func runConfirmed() {
        guard let model = confirm, model.canConfirm, !isCleaning else { return }
        let items = model.items.filter(\.isSelectable)
        confirm = nil
        guard !items.isEmpty else { return }
        isCleaning = true
        // The previous result makes way for the progress card.
        report = nil
        share = nil
        cleanProgress = CleanProgress(items: items)
        let before = provider.diskStatus()
        let executor = provider.makeExecutor()
        let start = CleanProgress(items: items)
        let startedAt = Date()
        let minimum = Self.minimumProgressTime
        let lock = cleanLock
        let source = provider
        let suggestsSharing = sharePromptEnabled()
        Task.detached(priority: .userInitiated) { [weak self] in
            // The Executor runs items one by one on this thread; each step sends a copy of the
            // running totals to the main actor, which keeps only the newest one.
            var running = start
            let clean = {
                executor.execute(items, trigger: .manual) { index, item, outcome in
                    running.note(index, item, outcome)
                    let snapshot = running
                    Task { @MainActor in self?.showProgress(snapshot) }
                }
            }
            let outcomes = lock.map { url in
                ProcessLock.tryRun(at: url, clean)
                    ?? executor.execute(items, trigger: .manual, skipAll: L("Another clean is running"))
            } ?? clean()
            // The progress card stays at least this long, so a quick clean (or a dry run) does not
            // just flash it.
            let left = minimum - Date().timeIntervalSince(startedAt)
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
            // Only the share card needs the whole history.
            let history = suggestsSharing ? source.allHistory() : nil
            await self?.finishClean(outcomes, freeBefore: before, history: history)
        }
    }

    /// Shared with automatic cleaning and the command line, so two never clean at once; nil = no lock (tests).
    var cleanLock: URL?

    static let minimumProgressTime: TimeInterval = 1.2

    private func showProgress(_ p: CleanProgress) {
        guard isCleaning, let current = cleanProgress else { return }
        if p.finished > current.finished || (p.finished == current.finished && p.currentTitle != current.currentTitle) {
            cleanProgress = p
        }
    }

    /// `freeBefore`: free space read right before the Executor ran (for the share card). `history`: the whole
    /// history, already read off the main thread.
    func finishClean(_ outcomes: [ExecutionOutcome], freeBefore: DiskStatus?, history all: [HistoryEntry]? = nil) {
        isCleaning = false
        cleanProgress = nil
        report = CleanReport(outcomes: outcomes)
        share = sharePromptEnabled()
            ? ShareSummary.make(outcomes: outcomes, trigger: .manual, before: freeBefore,
                                after: provider.diskStatus(), history: all ?? provider.allHistory())
            : nil
        rescan()
        // The rescan this clean starts keeps the card; the one after it removes it.
        shareGeneration = scanGeneration
    }

    // MARK: Sharing after a cleanup (SPEC §9.3)

    func dismissShare() { share = nil }

    /// "Don't suggest sharing again": the card goes away and `share.prompt` turns off.
    func disableSharePrompt() {
        share = nil
        onDisableSharePrompt?()
    }

    private func scanFinishedForShare() {
        // The banner it stood in for goes with it.
        if share != nil, scanGeneration != shareGeneration { share = nil; report = nil }
    }

    // MARK: Shutting simulators down (manual only, through the Executor)

    /// "Shut down…" on a Booted row. Not tied to the selection: kept rows stay unselectable.
    func requestShutdown(_ items: [CleanItem]) {
        let model = ShutdownModel(items: items)
        guard !model.items.isEmpty, !isCleaning, !isPending(.simulators) else { return }
        shutdown = model
    }

    func cancelShutdown() { shutdown = nil }

    /// Runs the confirmed shutdowns (trigger manual), then rescans the Simulators category.
    func runShutdown() {
        guard let model = shutdown, model.canConfirm, !isCleaning else { return }
        let requests = model.requests
        shutdown = nil
        guard !requests.isEmpty else { return }
        isCleaning = true
        let executor = provider.makeExecutor()
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcomes = executor.execute(requests, trigger: .manual)
            await self?.finishShutdown(outcomes)
        }
    }

    func finishShutdown(_ outcomes: [ExecutionOutcome]) {
        isCleaning = false
        // A newer result: the share card of an earlier clean makes way for the shutdown banner, and
        // must not take that banner with it when the scan after it finishes.
        share = nil
        report = CleanReport(outcomes: outcomes, shutdown: true)
        rescan(only: [.simulators])
    }

    // MARK: Erasing a simulator's data (manual only, through the Executor)

    /// "Erase data…" in a simulator's detail panel. Not tied to the selection: kept rows stay unselectable.
    func requestErase(_ item: CleanItem) {
        guard let model = EraseModel(item: item), !isCleaning, !isPending(.simulators) else { return }
        erase = model
    }

    func cancelErase() { erase = nil }

    /// Runs the confirmed erase (trigger manual), then rescans the Simulators category.
    func runErase() {
        guard let model = erase, model.canConfirm, !isCleaning, let request = model.request else { return }
        erase = nil
        isCleaning = true
        let executor = provider.makeExecutor()
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcomes = executor.execute([request], trigger: .manual)
            await self?.finishErase(outcomes)
        }
    }

    func finishErase(_ outcomes: [ExecutionOutcome]) {
        isCleaning = false
        share = nil
        report = CleanReport(outcomes: outcomes, erase: true)
        rescan(only: [.simulators])
    }

    // MARK: Running processes (SPEC §15): read on demand, stopped only through the Executor

    /// The last read of what runs; nil before the first read or while the group is off.
    @Published private(set) var running: RunningState?
    @Published private(set) var isReadingRunning = false
    @Published var runningPages: [RunningPage: RunningPageState] = [:]
    /// The "Stop N processes?" sheet, if shown.
    @Published var stop: StopModel?
    /// Processes that did not quit within 10 s after the last stop: the banner offers "Force stop…".
    @Published private(set) var stillRunning: [CleanItem] = []
    /// The result of the last stop, shown on the Running pages.
    @Published var runningReport: CleanReport?
    /// "Quit and reopen <app>…" waiting for its confirmation.
    @Published var reopenApp: KnownApp?
    @Published var isReopening = false
    /// What the last "Quit and reopen" did.
    @Published var reopenNote: String?
    /// The last "Quit and reopen" did not quit or reopen the app.
    @Published var reopenFailed = false
    private var runningTimer: Timer?
    private var runningTimerPage: RunningPage?
    /// A read asked for while another was in flight (true: with Docker); run when that one lands.
    private var queuedRunningRead: Bool?

    /// SPEC §15.6: every 10 s, only while a Running page is visible.
    static let runningInterval: TimeInterval = 10

    var runningEnabled: Bool { provider.processesEnabled }

    func runningItems(_ page: RunningPage) -> [CleanItem] {
        running?.items(on: page, groupBy: runningPages[page]?.groupBy ?? .session) ?? []
    }

    /// The Overview card and the menu bar line; nil while the group is off or nothing was read yet.
    var runningOverview: RunningOverview? {
        guard runningEnabled, let running else { return nil }
        let booted = scan(.simulators).items.filter { $0.simulator?.booted == true }.count
        return RunningOverview.make(running, bootedSimulators: booted, now: now())
    }

    func runningPage(_ page: RunningPage) -> RunningPageState {
        runningPages[page] ?? RunningPageState(page: page, items: runningItems(page))
    }

    /// Fixes the start state of Running groups shown for the first time (see `PageState.seedDefaults`).
    func seedRunningGroupDefaults(_ page: RunningPage) {
        var s = runningPage(page)
        if s.seedDefaults(runningGroups(page)) { updateRunning(page) { $0 = s } }
    }

    func updateRunning(_ page: RunningPage, _ change: (inout RunningPageState) -> Void) {
        var s = runningPage(page)
        change(&s)
        runningPages[page] = s
    }

    func runningGroups(_ page: RunningPage) -> [DisplayGroup] {
        let s = runningPage(page)
        return RunningGrouping.groups(runningItems(page), page: page, filter: s.filter, groupBy: s.groupBy,
                                      home: provider.displayHome)
    }

    func selectedRunning(_ page: RunningPage) -> [CleanItem] {
        runningPage(page).selection.items(in: runningItems(page))
    }

    /// Reads what runs, off the main thread. Docker is read only when `docker` is passed (the Docker
    /// page opening, its Refresh, a Docker stop), never by the 10 s timer or a scan, so the app does
    /// not keep a resting Docker VM awake (SPEC §15.8): the last Docker answer is kept otherwise.
    /// A read asked for while one is in flight runs right after it instead of being dropped.
    func refreshRunning(docker: Bool = false) {
        guard runningEnabled else { running = nil; queuedRunningRead = nil; return }
        guard !isReadingRunning else {
            queuedRunningRead = (queuedRunningRead ?? false) || docker
            return
        }
        isReadingRunning = true
        let provider = self.provider
        Task.detached(priority: .utility) { [weak self] in
            let state = provider.readRunning(docker: docker)
            await self?.applyRunning(state, readDocker: docker)
        }
    }

    /// A read finished (also used by tests and snapshots to load rows synchronously).
    func applyRunning(_ state: RunningState?, readDocker: Bool = true) {
        isReadingRunning = false
        defer {
            if let docker = queuedRunningRead {
                queuedRunningRead = nil
                refreshRunning(docker: docker)
            }
        }
        // The group was turned off while this read was in flight.
        guard runningEnabled, var state else { running = nil; onRunningApplied?(); return }
        if readDocker { state.dockerAt = state.docker == nil ? nil : state.at }
        if !readDocker, let old = running {
            // Docker was not asked this time: keep the stacks and the answer of the last time it was.
            state.items += old.items.filter { $0.docker != nil }
            state.docker = old.docker
            state.dockerAt = old.dockerAt
            if state.problem == nil, case .noAnswer? = old.docker { state.problem = old.problem }
        }
        running = state
        for page in RunningPage.allCases {
            let items = state.items(on: page)
            if var s = runningPages[page] {
                s.selection.prune(to: items)
                runningPages[page] = s
            }
        }
        onRunningApplied?()
    }

    /// A Running page became visible: read now, then every 10 s while it stays visible.
    func runningPageShown(_ page: RunningPage) {
        runningTimerPage = page
        refreshRunning(docker: page == .docker)
        guard runningTimer == nil else { return }
        let t = Timer(timeInterval: Self.runningInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.runningTimerPage != nil, !self.isCleaning, self.stop == nil else { return }
                self.refreshRunning()   // processes only: Docker is never polled
            }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        runningTimer = t
    }

    func runningPageHidden() {
        runningTimer?.invalidate()
        runningTimer = nil
        runningTimerPage = nil
    }

    /// The button of a Running page summary, as on the disk pages.
    func applySummaryAction(_ action: PageSummary.Action, in page: RunningPage) {
        let items = runningItems(page)
        updateRunning(page) { s in
            switch action {
            case .selectSafe:
                s.filter = .safe
                s.selection.set(items, selected: false)
                s.selection.set(items.filter { $0.safety == .safe }, selected: true)
            case .review: s.filter = .review
            case .showKept: s.filter = .keep
            case .quitAndReopen: break
            }
        }
        if case .quitAndReopen(let name) = action, canReopen, let app = AppRelaunch.app(named: name) { reopenApp = app }
    }

    /// Not while a reopen or a stop is under way, or the stop sheet is open.
    var canReopen: Bool { !isReopening && !isCleaning && stop == nil }

    /// "Quit and reopen <app>…": confirmed, then the app is asked to quit (as with ⌘Q) and opened again.
    func confirmReopen(_ app: KnownApp) {
        reopenApp = nil
        guard canReopen else { return }
        isReopening = true
        reopenNote = nil
        // The dev build never quits an app, even with real actions in a fake HOME (SPEC §4 invariant 21).
        let dryRun = AppEnvironment.current.isDev || AppEnvironment.current.actionGate.isDryRun
        Task { @MainActor in
            let outcome = await AppRelaunch.quitAndReopen(app, dryRun: dryRun)
            if outcome == .reopened {
                // The app starts its servers again over a few seconds.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                refreshRunning(docker: false)
            }
            isReopening = false
            reopenFailed = outcome == .didNotQuit || outcome == .couldNotOpen
            reopenNote = AppRelaunch.text(outcome, app: app.displayName)
        }
    }

    /// "Stop N processes…": the confirmation sheet for the selection of `page`.
    func requestStop(_ page: RunningPage) {
        let model = StopModel(items: selectedRunning(page))
        guard !model.items.isEmpty, !isCleaning else { return }
        stop = model
    }

    /// "Force stop…" on the banner after processes did not quit within 10 s.
    func requestForceStop() {
        let model = StopModel(items: stillRunning, force: true)
        guard !model.items.isEmpty, !isCleaning else { return }
        stop = model
    }

    func cancelStop() { stop = nil }

    /// Runs the confirmed stops through the Executor (trigger manual), then reads again.
    func runStop() {
        guard let model = stop, model.canConfirm, !isCleaning else { return }
        let requests = model.requests
        stop = nil
        guard !requests.isEmpty else { return }
        isCleaning = true
        runningReport = nil
        let executor = provider.makeExecutor()
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcomes = executor.execute(requests, trigger: .manual)
            await self?.finishStop(outcomes, forced: model.force)
        }
    }

    func finishStop(_ outcomes: [ExecutionOutcome], forced: Bool = false) {
        isCleaning = false
        runningReport = CleanReport(outcomes: outcomes, stop: true)
        // SIGTERM left these running: offer SIGKILL, never without asking (SPEC §15.3).
        stillRunning = forced ? [] : outcomes.filter {
            $0.result == .failed && $0.item.process != nil && $0.reason == L("Still running")
        }.map(\.item)
        for page in RunningPage.allCases { updateRunning(page) { $0.selection = Selection() } }
        history = provider.recentHistory()
        refreshRunning(docker: outcomes.contains { $0.item.docker != nil })
    }

    // MARK: Finder / browser (read-only)

    func revealInFinder(_ paths: [String]) {
        let urls = paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { NSSound.beep(); return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    /// Opens an agent session in its app (SPEC §15.2 a). Only the links the app builds itself, for the
    /// schemes of the apps that hold sessions; nothing is sent to the session.
    func openSession(_ link: SessionLink) {
        guard let url = URL(string: link.url), let scheme = url.scheme,
              scheme == "claude" || SessionLinks.editorSchemes.values.contains(scheme) else { NSSound.beep(); return }
        NSWorkspace.shared.open(url)
    }

    func openRemote(_ display: String) {
        guard let url = URL(string: "https://" + display) else { return }
        NSWorkspace.shared.open(url)
    }
}
