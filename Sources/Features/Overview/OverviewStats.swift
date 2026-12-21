import Foundation

/// Numbers on the overview (screen 1/17) and in the sidebar.
struct OverviewStats {
    struct CardInfo: Identifiable {
        var id: Category { category }
        var category: Category
        var totalBytes: Int64
        var safeCount: Int
        var reviewCount: Int
        var keepCount: Int
        var selectableCount: Int
        /// Size of the items that can be selected (safe + to review): what cleaning could free.
        var selectableBytes: Int64 = 0
        var itemCount: Int
        var hasBytes: Bool

        /// "47 safe" / "22 to review" / "10 kept".
        var badge: (safety: Safety, text: String) {
            if safeCount > 0 { return (.safe, L("\(safeCount) safe")) }
            if reviewCount > 0 { return (.review, L("\(reviewCount) to review")) }
            return (.keep, L("\(keepCount) kept"))
        }

        /// The big number: total size, or the number of cleanable items for categories without sizes (worktrees).
        var headline: String { hasBytes ? Fmt.bytes(totalBytes) : "\(selectableCount)" }
    }

    let cards: [CardInfo]
    /// Safe items that the overview's one-click clean may take: not simulators (permanent, gated)
    /// and not agent data (always gated).
    let safeCleanItems: [CleanItem]
    let safeBytes: Int64
    let safeCount: Int
    let reviewCount: Int
    /// `safeBytes` split by category, largest first (the hero's stacked bar).
    let safeByCategory: [(category: Category, bytes: Int64)]

    init(scans: [Category: CategoryScan], categories: [Category]) {
        var cards: [CardInfo] = []
        var safe: [CleanItem] = []
        var all: [CleanItem] = []
        for c in categories {
            let items = scans[c]?.items ?? []
            all += items
            cards.append(CardInfo(category: c,
                                  totalBytes: items.reduce(0) { $0 + ($1.bytes ?? 0) },
                                  safeCount: items.filter { $0.safety == .safe }.count,
                                  reviewCount: items.filter { $0.safety == .review }.count,
                                  keepCount: items.filter { $0.safety == .keep }.count,
                                  selectableCount: items.filter(\.isSelectable).count,
                                  selectableBytes: items.filter(\.isSelectable).reduce(0) { $0 + ($1.bytes ?? 0) },
                                  itemCount: items.count,
                                  hasBytes: items.contains { $0.bytes != nil }))
            // The user's files are always cleaned from their own page (DESIGN §8).
            safe += items.filter { $0.safety == .safe && $0.isSelectable && c != .simulators && c != .agentData && !c.isUserFiles }
        }
        self.cards = cards
        safeCleanItems = safe
        safeBytes = safe.reduce(0) { $0 + ($1.bytes ?? 0) }
        safeCount = safe.count
        // The hero counts agent data only; the user's files have their own row (DESIGN §8).
        reviewCount = all.filter { $0.safety == .review && !$0.category.isUserFiles }.count
        safeByCategory = Dictionary(grouping: safe, by: \.category)
            .map { (category: $0.key, bytes: $0.value.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }) }
            .filter { $0.bytes > 0 }
            .sorted { $0.bytes > $1.bytes }
    }

    func card(_ c: Category) -> CardInfo? { cards.first { $0.category == c } }

    /// The sidebar's "Free up disk" figure: what the agent categories could free (safe + to review;
    /// kept items never count). The user's own files are not agent leftovers, so they stay out of it.
    var agentDiskBytes: Int64 {
        cards.filter { !$0.category.isUserFiles }.reduce(0) { $0 + $1.selectableBytes }
    }
}

/// "Cleanup history" lines: history entries grouped by run (same minute), category and action.
struct HistoryLine: Identifiable, Equatable {
    var id: String
    var date: Date
    var text: String
    var action: CleanAction.Kind?
    var result: ExecutionResult

    var actionLabel: String {
        switch action {
        case .gitWorktreeRemove: return "git worktree remove"
        case .gitWorktreePrune: return "git worktree prune"
        case .simctlDelete: return "simctl delete"
        case .simctlShutdown: return "simctl shutdown"
        case .simctlErase: return "simctl erase"
        case .processTerminate: return "SIGTERM"
        case .processKill: return "SIGKILL"
        case .dockerStop: return "docker stop"
        case .trash: return L("Trash")
        case .delete: return L("delete")
        case .none: return "—"
        }
    }

    static func lines(from entries: [HistoryEntry], limit: Int = 3) -> [HistoryLine] {
        struct Key: Hashable { var minute: Int; var category: Category; var action: CleanAction.Kind?; var result: ExecutionResult }
        var order: [Key] = []
        var buckets: [Key: [HistoryEntry]] = [:]
        for e in entries.reversed() {
            let k = Key(minute: Int(e.date.timeIntervalSince1970 / 60), category: e.category, action: e.action, result: e.result)
            if buckets[k] == nil { order.append(k) }
            buckets[k, default: []].append(e)
        }
        return order.prefix(limit).map { k in
            let es = buckets[k]!
            let bytes = es.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
            var text = "\(es.count) · \(k.category.title)"
            switch k.result {
            case .done: break
            case .skipped: text += L(" · skipped")
            case .failed: text += L(" · failed")
            }
            if bytes > 0 { text += " · \(Fmt.bytes(bytes))" }
            // No ids or folder names here: the history sheet lists every path.
            return HistoryLine(id: "\(k.minute)-\(k.category.rawValue)-\(k.action?.rawValue ?? "")-\(k.result.rawValue)",
                               date: es[0].date, text: text, action: k.action, result: k.result)
        }
    }
}
