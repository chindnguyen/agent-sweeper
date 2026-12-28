import Foundation

// MARK: - Confirmation gates (SPEC §8)
//
// There is no "don't ask again". Cancel is always the default. Sheets 13 (simulators) and 14
// (sensitive agent data) keep the destructive button locked until the user ticks a checkbox.

enum Acknowledgement: Hashable {
    /// "I understand these N simulators will be deleted permanently."
    case permanentSimulatorDelete
    /// "I understand the agent will have to sign in again."
    case agentRelogin
}

enum ConfirmKind: Equatable {
    /// Screen 3: bulk clean grouped by consequence.
    case bulk
    /// Screen 13: permanent simulator delete.
    case simulators
    /// Screen 14: agent folders that may hold browser profiles / sign-ins.
    case agentData
}

/// What a confirmation sheet shows and whether its destructive button is unlocked.
struct ConfirmModel {
    /// Only selectable items ever reach a sheet.
    let items: [CleanItem]
    let kind: ConfirmKind
    let required: Set<Acknowledgement>
    var acknowledged: Set<Acknowledgement> = []
    /// Whether removing a worktree also deletes its merged branch (so the sheet says so).
    let deletesMergedBranches: Bool

    init(items: [CleanItem], deletesMergedBranches: Bool = AppSettings().deleteMergedBranches) {
        self.deletesMergedBranches = deletesMergedBranches
        let ok = items.filter(\.isSelectable)
        self.items = ok
        var req = Set<Acknowledgement>()
        if ok.contains(where: { $0.action?.kind == .simctlDelete }) { req.insert(.permanentSimulatorDelete) }
        // Claude Code's temporary files hold no sign-ins.
        if ok.contains(where: { $0.category == .agentData && ClaudeTempFiles.folder($0.path) == nil }) { req.insert(.agentRelogin) }
        required = req
        if req.contains(.permanentSimulatorDelete) { kind = .simulators }
        else if req.contains(.agentRelogin) { kind = .agentData }
        else { kind = .bulk }
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }

    /// The destructive button is enabled only with something to do and every gate ticked.
    var canConfirm: Bool { !items.isEmpty && acknowledged.isSuperset(of: required) }

    mutating func set(_ ack: Acknowledgement, _ on: Bool) {
        guard required.contains(ack) else { return }
        if on { acknowledged.insert(ack) } else { acknowledged.remove(ack) }
    }

    func isOn(_ ack: Acknowledgement) -> Bool { acknowledged.contains(ack) }

    func ackText(_ ack: Acknowledgement) -> String {
        switch ack {
        case .permanentSimulatorDelete:
            let n = items.filter { $0.action?.kind == .simctlDelete }.count
            return n == 1 ? L("I understand this simulator will be deleted permanently")
                : L("I understand these \(n) simulators will be deleted permanently")
        case .agentRelogin:
            return L("I understand the agent will have to sign in again")
        }
    }

    var confirmTitle: String {
        let n = items.count
        switch kind {
        case .simulators: return L("Delete \(n) simulator\(n == 1 ? "" : "s") permanently")
        case .agentData: return L("Move to Trash")
        case .bulk:
            let b = totalBytes
            return b > 0 ? L("Clean \(Fmt.bytes(b))") : L("Clean \(n) item\(n == 1 ? "" : "s")")
        }
    }

    // MARK: Bulk sections (screen 3)

    enum Consequence: Int, CaseIterable {
        case delete, trash, worktree

        var header: String {
            switch self {
            case .delete: return L("DELETED PERMANENTLY · REBUILT WHEN NEEDED")
            case .trash: return L("MOVED TO TRASH · RESTORABLE")
            case .worktree: return L("GIT WORKTREE REMOVE · IGNORED FILES ARE LOST")
            }
        }

        func note(branches: BranchFate) -> String {
            switch self {
            case .delete: return L("Deleted · rebuilt when needed")
            case .trash: return L("To Trash · restorable")
            case .worktree:
                switch branches {
                case .deleted: return L("Merged branch deleted · .env, node_modules lost")
                case .someDeleted: return L("Some branches deleted · .env, node_modules lost")
                case .kept: return L("Branch kept · .env, node_modules lost")
                }
            }
        }

        static func of(_ item: CleanItem) -> Consequence? {
            switch item.action?.kind {
            case .delete: return .delete
            case .trash: return .trash
            case .gitWorktreeRemove, .gitWorktreePrune: return .worktree
            case .simctlDelete, .simctlShutdown, .simctlErase, .processTerminate, .processKill, .dockerStop, .none: return nil
            }
        }
    }

    /// What happens to the branches of the worktrees in this clean.
    enum BranchFate { case kept, someDeleted, deleted }

    /// With Settings › "Also delete merged branches", the Executor runs `git branch -d` for the actions that
    /// name a branch; squash-merged and detached worktrees name none.
    var branchFate: BranchFate {
        guard deletesMergedBranches else { return .kept }
        let worktrees = items.filter { Consequence.of($0) == .worktree }
        let named = worktrees.filter {
            if case .gitWorktreeRemove(_, _, let branch?)? = $0.action { return !branch.isEmpty }
            return false
        }
        return named.isEmpty ? .kept : named.count == worktrees.count ? .deleted : .someDeleted
    }

    struct BulkLine: Identifiable, Equatable {
        var id: String
        var category: Category
        var title: String
        var subtitle: String
        var bytes: Int64
    }

    struct BulkSection: Identifiable, Equatable {
        var id: Int { consequence.rawValue }
        var consequence: Consequence
        var lines: [BulkLine]
        var bytes: Int64 { lines.reduce(0) { $0 + $1.bytes } }
    }

    /// Lines grouped by consequence: caches per folder, user data per category with a repo breakdown.
    func bulkSections(home: String, folderHints: [String: FolderHint] = [:], repos: [String: RepoInfo] = [:]) -> [BulkSection] {
        Consequence.allCases.compactMap { cons in
            let its = items.filter { Consequence.of($0) == cons }
            guard !its.isEmpty else { return nil }
            var lines: [BulkLine] = []
            for cat in Category.allCases {
                let catItems = its.filter { $0.category == cat }
                guard !catItems.isEmpty else { continue }
                if cons == .delete {
                    var order: [String] = []
                    var buckets: [String: (FolderHint, [CleanItem])] = [:]
                    for it in catItems {
                        let h = folderHints[it.id] ?? FolderGrouping.defaultHint(for: it, home: home)
                        if buckets[h.id] == nil { order.append(h.id); buckets[h.id] = (h, []) }
                        buckets[h.id]!.1.append(it)
                    }
                    for id in order {
                        let (h, group) = buckets[id]!
                        let title = group.count == 1 ? group[0].title : "\(h.title) · " + L("\(group.count) items")
                        let sub = group.count == 1 ? Fmt.abbreviate(group[0].path, home: home) : (h.subtitle ?? "")
                        lines.append(BulkLine(id: "\(cat.rawValue):\(id)", category: cat, title: title, subtitle: sub,
                                              bytes: group.reduce(0) { $0 + ($1.bytes ?? 0) }))
                    }
                } else {
                    let title = catItems.count == 1 ? catItems[0].title : "\(catItems.count) · \(cat.title)"
                    lines.append(BulkLine(id: cat.rawValue, category: cat, title: title,
                                          subtitle: catItems.count == 1 ? Fmt.abbreviate(catItems[0].path, home: home)
                                            : cat.isUserFiles ? Self.folderBreakdown(catItems, home: home)
                                            : Self.repoBreakdown(catItems, repos: repos),
                                          bytes: catItems.reduce(0) { $0 + ($1.bytes ?? 0) }))
                }
            }
            return BulkSection(consequence: cons, lines: lines)
        }
    }

    /// "funnel-app 126, demo-app 29, acme-cdp 23, +7 repo"
    static func repoBreakdown(_ items: [CleanItem], repos: [String: RepoInfo]) -> String {
        var counts: [String: Int] = [:]
        for it in items {
            let name = it.repoPath.map { repos[$0]?.name ?? ($0 as NSString).lastPathComponent } ?? L("no repo")
            counts[name, default: 0] += 1
        }
        let sorted = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        var s = sorted.prefix(3).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        if sorted.count > 3 { s += L(", +\(sorted.count - 3) repos") }
        return s
    }

    /// Your files by app (installers) or folder (screenshots): "Figma 2, Docker 1" / "~/Desktop 5".
    static func folderBreakdown(_ items: [CleanItem], home: String) -> String {
        var counts: [String: Int] = [:]
        for it in items {
            let key = it.file?.appName ?? Fmt.abbreviate(it.file?.folder ?? (it.path as NSString).deletingLastPathComponent, home: home)
            counts[key, default: 0] += 1
        }
        let sorted = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        var s = sorted.prefix(3).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        if sorted.count > 3 { s += ", +\(sorted.count - 3)" }
        return s
    }

    /// Bytes moved to the Trash: freed only when the Trash is emptied.
    var trashBytes: Int64 { items.filter { $0.action?.kind == .trash }.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) } }

    /// Under the bulk sheet's title: what the clean gives back now and what waits in the Trash.
    /// An estimate: items skipped at the re-check free nothing.
    var reclaimLine: String {
        let trash = trashBytes
        let now = max(0, totalBytes - trash)
        if trash == 0 { return L("You'll get back about \(Fmt.bytes(now)) now.") }
        if now == 0 { return L("You'll get back about \(Fmt.bytes(trash)) when you empty the Trash.") }
        return L("You'll get back about \(Fmt.bytes(now)) now, \(Fmt.bytes(trash)) more when you empty the Trash.")
    }

    /// The grey note under the bulk sections.
    var bulkNote: String {
        var absent: [String] = []
        if !items.contains(where: { $0.category == .simulators }) { absent.append(L("simulators")) }
        if !items.contains(where: { $0.category == .worktrees }) { absent.append(L("worktrees")) }
        if !items.contains(where: { $0.category == .agentData }) { absent.append(L("agent data")) }
        var parts: [String] = []
        // Your files alone: naming machines and worktrees that were never part of it only confuses.
        if !absent.isEmpty, !items.allSatisfy(\.category.isUserFiles) {
            let list: String
            if absent.count == 1 { list = absent[0] }
            else { list = absent.dropLast().joined(separator: ", ") + L(" or ") + absent.last! }
            parts.append(L("No \(list) in this clean."))
        }
        // What goes to the Trash is said in `reclaimLine`, under the title.
        if items.contains(where: { $0.action?.kind == .gitWorktreeRemove }) {
            parts.append(L("Removing a worktree also deletes its git-ignored files (.env, node_modules)."))
        }
        return parts.joined(separator: " ")
    }

    /// Worktrees with files found nowhere else: which ones, before they are deleted for good.
    var localFilesWarning: String? {
        let risky = items.filter { $0.action?.kind == .gitWorktreeRemove && $0.safety == .review }
        guard !risky.isEmpty else { return nil }
        var lines = risky.prefix(6).map { "\($0.title): \($0.reason)" }
        if risky.count > 6 { lines.append(L("+\(risky.count - 6) more")) }
        return ([L("Check these worktrees first: what git ignores in them is deleted for good.")] + lines).joined(separator: "\n")
    }

    /// Screenshots synced by iCloud: trashing them removes them on every device (SPEC §5.8).
    var cloudWarning: String? {
        let n = UserFileCopy.cloudSynced(items)
        guard n > 0 else { return nil }
        return n == 1 ? L("1 screenshot is synced by iCloud: moving it to the Trash removes it on every device.")
                      : L("\(n) screenshots are synced by iCloud: moving them to the Trash removes them on every device.")
    }
}
