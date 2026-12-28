import Foundation

/// Per-category wording and table layout of a category page (screens 2, 8–12).
enum CategoryCopy {
    /// Sidebar / page title. Simulators read "iOS Simulators" in the design.
    static func title(_ c: Category) -> String {
        c == .simulators ? L("iOS Simulators") : c.title
    }

    /// Order of the category checkboxes in Settings and onboarding (screens 5, 16).
    static let settingsOrder: [Category] = [.worktrees, .simulators, .caches, .build, .sessions, .agentData]

    /// One-word name for legends ("Cache 25.3 GB").
    static func shortTitle(_ c: Category) -> String {
        switch c {
        case .simulators: return "Simulator"
        case .caches: return "Cache"
        case .sessions: return "Session"
        case .build: return "Build"
        case .worktrees: return "Worktree"
        case .agentData: return L("Agent data")
        case .installers: return L("Installers")
        case .screenshots: return L("Screenshots")
        case .processes: return L("Process")
        }
    }

    /// Unit used in counts ("44 simulators", "89 worktrees").
    static func unit(_ c: Category, _ n: Int) -> String {
        switch c {
        case .simulators: return n == 1 ? L("simulator") : L("simulators")
        case .worktrees: return n == 1 ? L("worktree") : L("worktrees")
        case .sessions: return n == 1 ? L("folder") : L("folders")
        case .installers, .screenshots: return n == 1 ? L("file") : L("files")
        case .processes: return n == 1 ? L("process") : L("processes")
        default: return n == 1 ? L("item") : L("items")
        }
    }

    /// Header subtitle, facts only so it fits a narrow window next to the scan time:
    /// "44 simulators · 140 GB". What the page covers and its rules are in `subtitleDetail`
    /// (the subtitle's tooltip), the page summary and the banners.
    static func subtitle(_ c: Category, items: [CleanItem]) -> String {
        let n = items.count
        let bytes = Fmt.bytes(items.reduce(0) { $0 + ($1.bytes ?? 0) })
        switch c {
        case .worktrees:
            let repos = Set(items.compactMap(\.repoPath)).count
            return "\(n) \(unit(c, n)) · " + L("\(repos) repo\(repos == 1 ? "" : "s")")
        case .processes:
            return "\(n) \(unit(c, n))"
        default:
            return "\(n) \(unit(c, n)) · \(bytes)"
        }
    }

    /// Tooltip of the header subtitle: where the page looks and how it cleans.
    static func subtitleDetail(_ c: Category, items: [CleanItem]) -> String {
        switch c {
        case .simulators:
            return L("deleted with xcrun simctl delete")
        case .worktrees:
            return L("removed with git worktree remove")
        case .sessions:
            return L("Claude Code transcripts") + " · ~/.claude/projects · " + L("old Codex sessions")
        case .caches:
            return L("rebuilt when needed · caches of open apps are kept")
        case .build:
            return "DerivedData · " + L("Xcode rebuilds it when needed")
        case .agentData:
            let days = AppSettings().staleDays
            return L("Coding agent folders in ~") + " · " + L("unused for \(days) days")
                + " · " + L("Claude Code temporary files")
        case .installers:
            return L(".dmg/.pkg files in ~/Downloads") + " · " + L("Trash only")
        case .screenshots:
            let folders = Array(NSOrderedSet(array: items.compactMap { $0.file?.folder }.map { Fmt.abbreviate($0, home: AppEnvironment.current.home) })) as? [String] ?? []
            let days = AppSettings().screenshotsMinAgeDays
            return (folders.isEmpty ? "~/Desktop" : folders.joined(separator: " · ")) + " · "
                + L("newer than \(days) days not shown")
        case .processes:
            return L("stopping one deletes nothing on disk")
        }
    }

    /// When this category was last read, next to Rescan: "Scanned 12 min ago", plus "changed since"
    /// when its folders were written to after that. `stale` (past 30 minutes, or changed) tints it
    /// `review`, like the Overview (SPEC §6.2). Nil before its first scan.
    static func scanNote(scannedAt: Date?, changed: Bool, now: Date) -> (text: String, stale: Bool)? {
        guard let d = scannedAt else { return nil }
        var text = L("Scanned \(ScanAge.text(d, now: now))")
        if changed { text += " · " + L("changed since") }
        return (text, changed || now.timeIntervalSince(d) > ScanAge.staleAfter)
    }

    /// Warnings above the groups, for what must not be missed in a column of small text: permanent
    /// deletion (simulators), files deleted with a worktree, possible sign-ins in agent folders, and
    /// screenshots synced by iCloud. The info banners the page summary replaced are gone.
    static func banner(_ c: Category, items: [CleanItem]) -> (BannerKind, String)? {
        switch c {
        case .simulators:
            return (.warning, L("Deleting a simulator loses the apps and data installed in it, and cannot be undone. Running simulators and Xcode's default devices you used recently are always kept."))
        case .worktrees where items.contains(where: \.isSelectable):
            return (.warning, L("Removing a worktree keeps its branch but deletes git-ignored files such as .env and node_modules. Worktrees with changes are always kept."))
        case .agentData:
            return (.warning, L("Agent folders can hold settings, models and sign-ins. Everything here needs your review and only goes to the Trash."))
        case .screenshots where UserFileCopy.cloudSynced(items) > 0:
            return (.warning, L("Some screenshots are synced by iCloud. Moving one to the Trash removes it on every device with the same Apple ID, so they need your review."))
        default:
            return nil
        }
    }

    /// Simulators running with no tool holding them (shown under the main banner).
    static func runningBanner(_ c: Category, items: [CleanItem]) -> String? {
        guard c == .simulators else { return nil }
        let n = items.filter { $0.simulator?.isUnheld == true }.count
        guard n > 0 else { return nil }
        return n == 1 ? L("1 simulator is running with no tool holding it. Shutting it down frees memory and deletes nothing.")
                      : L("\(n) simulators are running with no tool holding them. Shutting them down frees memory and deletes nothing.")
    }

    enum Column: Equatable { case name, reason, size, lastUsed, idle, safety }

    /// Table columns and their relative widths (from the markup's `<th>` percentages).
    static func columns(_ c: Category) -> [(Column, CGFloat)] {
        switch c {
        case .worktrees: return [(.name, 0.40), (.reason, 0.18), (.size, 0.10), (.idle, 0.10), (.safety, 0.17)]
        case .sessions: return [(.name, 0.65), (.size, 0.12), (.safety, 0.18)]
        default: return [(.name, 0.50), (.size, 0.12), (.lastUsed, 0.15), (.safety, 0.18)]
        }
    }

    static func columnTitle(_ col: Column, _ c: Category) -> String {
        switch col {
        case .name:
            switch c {
            case .simulators: return "Simulator"
            case .worktrees: return "Worktree"
            case .sessions: return L("Working folder")
            case .caches: return L("Item")
            case .build: return "DerivedData"
            case .agentData: return L("Folder")
            case .installers, .screenshots: return L("File")
            case .processes: return L("Process")
            }
        case .reason: return L("Status")
        case .size: return L("Size")
        case .lastUsed: return c == .build ? L("Last build") : (c.isUserFiles ? L("Last opened") : L("Last used"))
        case .idle: return "Idle"
        case .safety: return L("Safety")
        }
    }

    /// Right side of a group header: count + size of the rows shown under the current filter for
    /// simulators and worktrees ("45 worktrees · 52 GB", the size once it is measured), a size
    /// otherwise. Items the filter hides are counted on the line below the rows (`filteredOutLine`).
    static func groupAmount(_ c: Category, _ g: DisplayGroup) -> String {
        switch c {
        case .simulators, .worktrees:
            let count = "\(g.rows.count) \(unit(c, g.rows.count))"
            return g.rows.contains { $0.bytes != nil } ? count + " · " + Fmt.groupBytes(g.shownBytes) : count
        default: return Fmt.groupBytes(g.shownBytes)
        }
    }

    /// Line under a group's rows naming what the filter hides: "Not shown here: 7 kept · 57.6 GB".
    /// nil when nothing is hidden.
    static func filteredOutLine(_ g: DisplayGroup) -> String? {
        let hidden = g.filteredOut
        guard !hidden.isEmpty else { return nil }
        var parts: [String] = []
        for s in [Safety.safe, .review, .keep] {
            let n = hidden.filter { $0.safety == s }.count
            guard n > 0 else { continue }
            switch s {
            case .safe: parts.append(L("\(n) safe"))
            case .review: parts.append(L("\(n) to review"))
            case .keep: parts.append(L("\(n) kept"))
            }
        }
        var text = parts.joined(separator: ", ")
        if hidden.contains(where: { $0.bytes != nil }) {
            text += " · " + Fmt.groupBytes(hidden.reduce(0) { $0 + ($1.bytes ?? 0) })
        }
        return L("Not shown here: \(text)")
    }

    /// "+16 more simulators"
    static func moreRows(_ c: Category, hidden: Int, group: DisplayGroup) -> String {
        let what: String
        switch c {
        case .simulators: what = "simulator"
        case .worktrees: what = "worktree"
        case .sessions: what = "transcript"
        default: what = hidden == 1 ? L("item") : L("items")
        }
        if group.kind == .repo {
            return L("+\(hidden) more \(what) in \(group.title)")
        }
        return L("+\(hidden) more \(what)")
    }
}
