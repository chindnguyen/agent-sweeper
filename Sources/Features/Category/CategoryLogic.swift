import Foundation

// MARK: - Filter & grouping options

/// Header filter (DESIGN §4): Safe / To review / Kept / All.
enum ItemFilter: String, CaseIterable, Identifiable {
    case safe, review, keep, all
    /// Simulators page only: Booted devices (with who holds them and the Shut down button).
    case running
    var id: String { rawValue }

    /// Segments shown on a page: "Running" only on Simulators, and only when something runs.
    static func segments(for category: Category, items: [CleanItem]) -> [ItemFilter] {
        let base: [ItemFilter] = [.safe, .review, .keep, .all]
        guard category == .simulators, items.contains(where: { $0.simulator?.booted == true }) else { return base }
        return base + [.running]
    }

    var title: String {
        switch self {
        case .safe: return L("Safe")
        case .review: return L("To review")
        case .keep: return L("Kept")
        case .all: return L("All")
        case .running: return L("Running")
        }
    }

    func matches(_ item: CleanItem) -> Bool {
        switch self {
        case .safe: return item.safety == .safe
        case .review: return item.safety == .review
        case .keep: return item.safety == .keep
        case .all: return true
        case .running: return item.simulator?.booted == true
        }
    }

    /// The first non-empty tier among safe → review → kept, else "All".
    static func defaultFor(_ items: [CleanItem]) -> ItemFilter {
        for f in [ItemFilter.safe, .review, .keep] where items.contains(where: f.matches) { return f }
        return .all
    }
}

/// "Group by" menu (SPEC §6).
enum GroupBy: String, CaseIterable, Identifiable {
    case repo, folder, none
    var id: String { rawValue }

    var title: String {
        switch self {
        case .repo: return L("Repo")
        case .folder: return L("Folder")
        case .none: return L("No grouping")
        }
    }

    /// Repo for worktrees, simulators, sessions and build cache; folder for caches and agent data;
    /// app (installers) or month (screenshots) for the user's files, which use the folder slot.
    static func defaultFor(_ c: Category) -> GroupBy {
        switch c {
        case .caches, .agentData, .installers, .screenshots: return .folder
        default: return .repo
        }
    }

    /// Choices in the "Group by" menu: the user's files have no repo.
    static func options(for c: Category) -> [GroupBy] { c.isUserFiles ? [.folder, .none] : allCases }

    /// "Folder" reads "App" on Installers and "Month" on Screenshots.
    func title(for c: Category) -> String {
        guard self == .folder else { return title }
        switch c {
        case .installers: return L("App")
        case .screenshots: return L("Month")
        default: return title
        }
    }
}

// MARK: - Folder grouping

enum FolderGrouping {
    /// Where an item belongs when grouping by folder and the provider gave no hint:
    /// `~/.npm/…` → npm, `~/Library/Caches/ms-playwright/…` → Playwright,
    /// `~/Library/Application Support/<App>/…` → <App>, `~/.agent-browser*` → agent-browser,
    /// `~/.codeium` + `~/.windsurf` → Codeium / Windsurf, other `~/.<name>` → Name.
    static func defaultHint(for item: CleanItem, home: String) -> FolderHint {
        let path = item.path
        if item.id == XcodeExportFiles.itemID {
            let dir = (path as NSString).deletingLastPathComponent
            return FolderHint(id: "dir:" + dir, title: L("Xcode export leftovers"), subtitle: dir)
        }
        if item.category == .agentData, ClaudeTempFiles.folder(path) != nil {
            let root = ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            return FolderHint(id: "dir:" + root, title: L("Claude Code temporary files"), subtitle: root)
        }
        guard path.hasPrefix(home + "/") else {
            let parent = (path as NSString).deletingLastPathComponent
            return FolderHint(id: "dir:" + parent, title: (parent as NSString).lastPathComponent, subtitle: parent)
        }
        let rel = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        func hint(_ comps: Int, _ title: String) -> FolderHint {
            let dir = home + "/" + rel.prefix(comps).joined(separator: "/")
            return FolderHint(id: "dir:" + dir, title: title, subtitle: Fmt.abbreviate(dir, home: home))
        }
        guard let first = rel.first else { return hint(0, "~") }
        if first.hasPrefix(".agent-browser") {
            return FolderHint(id: "dir:agent-browser", title: "agent-browser", subtitle: "~/.agent-browser*")
        }
        if first == ".codeium" || first == ".windsurf" {
            return FolderHint(id: "dir:codeium", title: "Codeium / Windsurf", subtitle: "~/.codeium · ~/.windsurf")
        }
        if first == "Library", rel.count >= 3 {
            switch rel[1] {
            case "Application Support": return hint(3, rel[2])
            case "Caches": return hint(3, rel[2] == "ms-playwright" ? "Playwright" : rel[2])
            case "Developer" where rel.count >= 4 && rel[2] == "Xcode": return hint(4, rel[3])
            default: return hint(3, rel[2])
            }
        }
        return hint(1, prettyName(first))
    }

    /// `.npm` → npm, `.ollama` → Ollama, `.hermes` → Hermes.
    static func prettyName(_ dirName: String) -> String {
        let n = dirName.hasPrefix(".") ? String(dirName.dropFirst()) : dirName
        if n == "npm" || n.isEmpty { return n }
        return n.prefix(1).uppercased() + n.dropFirst()
    }
}

// MARK: - Display groups

/// One group card on a category page.
struct DisplayGroup: Identifiable, Equatable {
    enum Kind: Equatable { case repo, folder, noRepo, flat }
    var id: String
    var kind: Kind
    var title: String
    var repo: RepoInfo?
    /// Meta line for non-repo groups (mono when it is a path).
    var subtitle: String?
    /// Rows shown under the current filter.
    var rows: [CleanItem]
    /// Every item of the group (for totals and the badge).
    var allItems: [CleanItem]
    /// True when nothing in the group matches the filter and it is shown only as context
    /// (kept groups under the Safe/To review filters).
    var isContext: Bool

    var totalBytes: Int64 { allItems.reduce(0) { $0 + ($1.bytes ?? 0) } }
    /// Size of the rows shown under the current filter: what the header's amount reports.
    var shownBytes: Int64 { rows.reduce(0) { $0 + ($1.bytes ?? 0) } }
    /// Items of the group the current filter hides (none for a context group, which shows them all).
    var filteredOut: [CleanItem] {
        let shown = Set(rows.map(\.id))
        return allItems.filter { !shown.contains($0.id) }
    }
    var selectableRows: [CleanItem] { rows.filter(\.isSelectable) }
    var hasSelectable: Bool { !selectableRows.isEmpty }

    /// Badge on the right of the header: "126 safe", "22 to review", "6 kept".
    var badge: (safety: Safety, text: String) {
        let safe = allItems.filter { $0.safety == .safe }.count
        let review = allItems.filter { $0.safety == .review }.count
        let keep = allItems.filter { $0.safety == .keep }.count
        if safe > 0 { return (.safe, L("\(safe) safe")) }
        if review > 0 { return (.review, L("\(review) to review")) }
        return (.keep, L("\(keep) kept"))
    }

    /// Why the whole group is kept, shown next to the title: "Claude is open", "Cursor is open".
    /// Only when every item is kept for the same short reason; nil otherwise.
    var status: String? {
        guard !allItems.isEmpty, allItems.allSatisfy({ $0.safety == .keep }) else { return nil }
        let reasons = Set(allItems.map(\.reason))
        guard reasons.count == 1, let r = reasons.first, !r.isEmpty, r.count <= 24 else { return nil }
        return r
    }
}

enum CategoryGrouping {
    /// Builds the group cards for a page.
    ///
    /// - Rows are the items matching `filter`; groups with no matching row are dropped, except that
    ///   under Safe / To review, groups made only of kept items stay at the end as context, starting collapsed
    ///   (as in the design: "No repo · 22 kept", "Cursor is open").
    static func groups(for scan: CategoryScan, filter: ItemFilter, groupBy: GroupBy, home: String) -> [DisplayGroup] {
        let buckets = bucket(scan, groupBy: groupBy, home: home)
        var main: [DisplayGroup] = []
        var context: [DisplayGroup] = []
        for var g in buckets {
            g.rows = g.allItems.filter(filter.matches)
            if !g.rows.isEmpty {
                main.append(g)
            } else if (filter == .safe || filter == .review), g.allItems.allSatisfy({ $0.safety == .keep }) {
                g.rows = g.allItems
                g.isContext = true
                context.append(g)
            }
        }
        return main + context
    }

    private static func bucket(_ scan: CategoryScan, groupBy: GroupBy, home: String) -> [DisplayGroup] {
        switch groupBy {
        case .none:
            return scan.items.isEmpty ? [] : [DisplayGroup(id: "all", kind: .flat, title: scan.category.title, repo: nil,
                                                           subtitle: nil, rows: [], allItems: scan.items, isContext: false)]
        case .repo:
            return ItemGroup.byRepo(scan.items, repos: scan.repos).map { g in
                if let repo = g.repo {
                    return DisplayGroup(id: g.id, kind: .repo, title: repo.name, repo: repo,
                                        subtitle: scan.groupNotes[repo.path], rows: [], allItems: g.items, isContext: false)
                }
                return DisplayGroup(id: g.id, kind: .noRepo, title: scan.noRepoTitle ?? g.title, repo: nil,
                                    subtitle: scan.noRepoSubtitle, rows: [], allItems: g.items, isContext: false)
            }
        case .folder:
            var order: [String] = []
            var hints: [String: FolderHint] = [:]
            var items: [String: [CleanItem]] = [:]
            for item in scan.items {
                let h = scan.folderHints[item.id] ?? FolderGrouping.defaultHint(for: item, home: home)
                if items[h.id] == nil { order.append(h.id); hints[h.id] = h }
                items[h.id, default: []].append(item)
            }
            return order.map { id in
                let h = hints[id]!
                return DisplayGroup(id: "folder:" + id, kind: .folder, title: h.title, repo: nil, subtitle: h.subtitle,
                                    rows: [], allItems: items[id]!, isContext: false)
            }
        }
    }

    static func counts(_ items: [CleanItem]) -> [ItemFilter: Int] {
        var c: [ItemFilter: Int] = [:]
        for f in ItemFilter.allCases { c[f] = items.filter(f.matches).count }
        return c
    }
}

// MARK: - Selection

/// Selected item ids of one page. `keep` items (and items without an action) can never enter it.
struct Selection: Equatable {
    private(set) var ids: Set<String> = []

    var isEmpty: Bool { ids.isEmpty }
    func contains(_ item: CleanItem) -> Bool { ids.contains(item.id) }

    /// Selects or deselects one item. Returns false (and changes nothing) for a non-selectable item.
    @discardableResult
    mutating func toggle(_ item: CleanItem) -> Bool {
        guard item.isSelectable else { ids.remove(item.id); return false }
        if ids.contains(item.id) { ids.remove(item.id) } else { ids.insert(item.id) }
        return true
    }

    mutating func set(_ items: [CleanItem], selected: Bool) {
        for item in items {
            if selected, item.isSelectable { ids.insert(item.id) } else { ids.remove(item.id) }
        }
    }

    /// Checkbox state of a group: on when every selectable row is selected.
    func state(of group: DisplayGroup) -> CheckState {
        let sel = group.selectableRows
        guard !sel.isEmpty else { return .off }
        let n = sel.filter { ids.contains($0.id) }.count
        return n == 0 ? .off : (n == sel.count ? .on : .mixed)
    }

    /// Group checkbox: selects every selectable row of the group, or clears them when all are on.
    mutating func toggle(group: DisplayGroup) {
        set(group.selectableRows, selected: state(of: group) != .on)
    }

    /// Drops ids that are no longer selectable items of `items` (after a rescan).
    mutating func prune(to items: [CleanItem]) {
        let ok = Set(items.filter(\.isSelectable).map(\.id))
        ids.formIntersection(ok)
    }

    /// The selected items, in scan order, re-checked as selectable.
    func items(in all: [CleanItem]) -> [CleanItem] {
        all.filter { ids.contains($0.id) && $0.isSelectable }
    }
}

// MARK: - Footer action

/// The footer's main button: label and color follow the consequence (DESIGN §4).
struct FooterAction: Equatable {
    enum Style: Equatable { case accent, danger }
    var title: String
    var style: Style
    var opensSheet: Bool

    static func make(category: Category, selected: [CleanItem]) -> FooterAction {
        let n = selected.count
        let kinds = Set(selected.compactMap { $0.action?.kind })
        if category == .simulators || kinds.contains(.simctlDelete) {
            return FooterAction(title: L("Delete \(n) simulator\(n == 1 ? "" : "s")…"), style: .danger, opensSheet: true)
        }
        if category == .worktrees, kinds != [.trash] {   // what is left of a worktree goes to the Trash
            return FooterAction(title: n == 0 ? L("Remove worktrees") : L("Remove \(n) worktree\(n == 1 ? "" : "s")…"),
                                style: .accent, opensSheet: true)
        }
        if kinds == [.trash] || (kinds.isEmpty && (category == .sessions || category == .agentData)) {
            return FooterAction(title: L("Move \(n) item\(n == 1 ? "" : "s") to Trash…"), style: .accent, opensSheet: true)
        }
        return FooterAction(title: L("Delete \(n) item\(n == 1 ? "" : "s")…"), style: .accent, opensSheet: true)
    }
}

// MARK: - Column sort

/// Sort chosen by clicking a column header. Applies to the rows inside every group; the order of
/// the groups themselves does not change.
struct ColumnSort: Equatable {
    var column: CategoryCopy.Column
    var ascending: Bool

    /// A page always has an active sort, shown on its column header: largest first, or longest
    /// idle first for worktrees (idle is what decides them; size is a column you can sort by).
    static func defaultFor(_ c: Category) -> ColumnSort {
        let cols = CategoryCopy.columns(c).map(\.0)
        let column: CategoryCopy.Column = cols.contains(.idle) ? .idle : cols.contains(.size) ? .size : .name
        return ColumnSort(column: column, ascending: naturalAscending(column))
    }

    /// Clicking another column sorts by it in its natural direction (largest, most recent, longest
    /// idle first; names A→Z; safe before review before kept); clicking the active one reverses it.
    static func next(after current: ColumnSort, clicking column: CategoryCopy.Column) -> ColumnSort {
        guard current.column == column else { return ColumnSort(column: column, ascending: naturalAscending(column)) }
        return ColumnSort(column: column, ascending: !current.ascending)
    }

    static func naturalAscending(_ c: CategoryCopy.Column) -> Bool {
        switch c {
        case .size, .lastUsed, .idle: return false
        case .name, .reason, .safety: return true
        }
    }

    /// Stable sort; items without a value (unknown size or date) always go last.
    func sorted(_ items: [CleanItem]) -> [CleanItem] {
        items.enumerated().sorted { a, b in
            switch compare(a.element, b.element) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return a.offset < b.offset
            }
        }.map(\.element)
    }

    private func compare(_ a: CleanItem, _ b: CleanItem) -> ComparisonResult {
        func optional<T: Comparable>(_ x: T?, _ y: T?) -> ComparisonResult {
            switch (x, y) {
            case (nil, nil): return .orderedSame
            case (nil, _): return .orderedDescending   // missing values last, either direction
            case (_, nil): return .orderedAscending
            case let (x?, y?): return x == y ? .orderedSame : ((x < y) == ascending ? .orderedAscending : .orderedDescending)
            }
        }
        func text(_ x: String, _ y: String) -> ComparisonResult {
            let r = x.localizedStandardCompare(y)
            return ascending || r == .orderedSame ? r : (r == .orderedAscending ? .orderedDescending : .orderedAscending)
        }
        switch column {
        case .name: return text(a.title, b.title)
        case .reason: return text(a.reason, b.reason)
        case .size: return optional(a.bytes, b.bytes)
        case .lastUsed: return optional(a.lastUsed, b.lastUsed)
        // Idle time grows as lastUsed gets older, so "longest idle first" is oldest date first.
        case .idle: return optional(a.lastUsed.map { -$0.timeIntervalSince1970 }, b.lastUsed.map { -$0.timeIntervalSince1970 })
        case .safety: return optional(Self.rank(a.safety), Self.rank(b.safety))
        }
    }

    private static func rank(_ s: Safety) -> Int {
        switch s { case .safe: return 0; case .review: return 1; case .keep: return 2 }
    }
}

/// The second line of a row: the scan detail (or reason) with paths cut to their project folder.
/// A row with a tag drops the reason's first part, which the tag already says ("Deleted").
enum RowLine {
    /// `reasonColumn`: the table already shows the reason in its own column (worktrees), so a row
    /// with no detail (no branch) leaves the line empty instead of repeating it.
    static func detail(_ item: CleanItem, detail: String?, home: String, reasonColumn: Bool = false) -> String {
        if detail == nil && reasonColumn { return "" }
        var parts = (detail ?? item.reason).components(separatedBy: " · ").filter { !$0.isEmpty }
        if item.tag != nil, parts.count > 1 { parts.removeFirst() }
        return parts.map { $0.hasPrefix("/") ? Fmt.shortPath($0, project: item.repoPath, home: home) : $0 }
            .joined(separator: " · ")
    }
}
