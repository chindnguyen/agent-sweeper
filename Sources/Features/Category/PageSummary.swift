import Foundation

/// The three columns at the top of a list page (DESIGN §4, "Page summary"): what the problem is,
/// what cleaning gets back, and what to do about it. Built only from the scan already on screen and
/// the cleanup history; it reads nothing else.
struct PageSummary: Equatable {
    struct Column: Equatable {
        var title: String
        var detail: String?
    }

    /// The button under "What to do". It never selects a kept item.
    enum Action: Equatable {
        /// Primary: selects exactly the `safe` items that can be cleaned.
        case selectSafe(Int)
        /// Secondary: switches the filter to To review; selects nothing.
        case review(Int)
        /// Secondary: switches the filter to Kept; selects nothing.
        case showKept(Int)
        /// Running pages: asks to confirm, then quits the app that holds extra copies and opens it again.
        case quitAndReopen(app: String)

        var title: String {
            switch self {
            case .selectSafe(let n): return L("Select \(n) safe")
            case .review(let n): return L("Review \(n)")
            case .showKept(let n): return L("Show \(n) kept")
            case .quitAndReopen(let app): return L("Quit and reopen \(app)…")
            }
        }
    }

    var problem: Column
    /// nil on an empty page, which shows only the problem column.
    var gain: Column?
    var action: Column?
    var button: Action?
}

/// What the page header shows above the groups.
enum PageSummaryState: Equatable {
    /// No summary (a category of the user's files that is turned off).
    case hidden
    /// A scan is running: placeholders, no numbers.
    case loading
    case ready(PageSummary)
}

enum PageSummaryBuilder {
    /// Two history lines this far apart or closer belong to the same cleanup.
    static let runGap: TimeInterval = 10 * 60

    static func build(category c: Category, items: [CleanItem], scanning: Bool, enabled: Bool = true,
                      history: [HistoryEntry] = [], now: Date = Date()) -> PageSummaryState {
        guard enabled else { return .hidden }
        if scanning { return .loading }
        guard !items.isEmpty else {
            return .ready(PageSummary(problem: .init(title: L("Nothing found"), detail: emptyDetail(c)), gain: nil, action: nil, button: nil))
        }
        let safe = items.filter { $0.safety == .safe && $0.isSelectable }
        let review = items.filter { $0.safety == .review && $0.isSelectable }
        let kept = items.filter { $0.safety == .keep }

        // Running pages: copies an app holds (SPEC §15.2 c), to review but with no stop. Only
        // quitting their app clears them, so the header says that instead of "Nothing to do".
        let hinted = c.isRunning
            ? items.filter { $0.safety == .review && !$0.isSelectable && $0.process?.reason.kind == "extraCopies" } : []
        // Sessions an app holds, to review but with no stop: only that app can close them.
        let heldSessions = c.isRunning
            ? items.filter { $0.safety == .review && !$0.isSelectable && $0.process?.group == .session && $0.process?.heldBy != nil } : []

        let button: PageSummary.Action?
        if !safe.isEmpty { button = .selectSafe(safe.count) }
        else if !review.isEmpty { button = .review(review.count) }
        else if !hinted.isEmpty { button = .review(hinted.count) }
        else if !heldSessions.isEmpty { button = .review(heldSessions.count) }
        else if !kept.isEmpty { button = .showKept(kept.count) }
        else { button = nil }

        if safe.isEmpty, review.isEmpty, !hinted.isEmpty {
            let apps = holders(hinted)
            let reopen = apps.count == 1 && AppRelaunch.app(named: apps[0]) != nil
            return .ready(PageSummary(problem: copiesProblem(hinted, apps: apps),
                                      gain: quitGain(hinted, now: now), action: quitAction(hinted),
                                      button: reopen ? .quitAndReopen(app: apps[0]) : button))
        }
        if safe.isEmpty, review.isEmpty, !heldSessions.isEmpty {
            return .ready(PageSummary(problem: heldSessionsProblem(heldSessions, apps: holders(heldSessions)), gain: nil,
                                      action: .init(title: L("Close them in their app"), detail: nil), button: button))
        }
        return .ready(PageSummary(problem: problem(c, items: items),
                                  gain: gain(c, safe: safe, review: review, history: history, now: now),
                                  action: action(c, button: button),
                                  button: button))
    }

    /// The apps that hold the rows, in the order they first appear.
    private static func holders(_ rows: [CleanItem]) -> [String] {
        var out: [String] = []
        for r in rows { if let a = r.process?.heldBy ?? r.process?.agent, !out.contains(a) { out.append(a) } }
        return out
    }

    /// "The problem" when the only rows to review are copies an app holds.
    static func copiesProblem(_ rows: [CleanItem], apps: [String]) -> PageSummary.Column {
        let n = rows.count
        let title: String
        if apps.count == 1 {
            title = n == 1 ? L("1 server has extra copies held by \(apps[0])") : L("\(n) servers have extra copies held by \(apps[0])")
        } else {
            title = n == 1 ? L("1 server has extra copies held by an app") : L("\(n) servers have extra copies held by apps")
        }
        return .init(title: title, detail: L("Everything else is in use."))
    }

    /// "The problem" when the only rows to review are sessions an app holds.
    static func heldSessionsProblem(_ rows: [CleanItem], apps: [String]) -> PageSummary.Column {
        let n = rows.count
        let title: String
        if apps.count == 1 {
            title = n == 1 ? L("1 session to review runs in \(apps[0])") : L("\(n) sessions to review run in \(apps[0])")
        } else {
            title = L("\(n) sessions to review run in apps")
        }
        return .init(title: title, detail: L("Only the app can end them: close them there."))
    }

    /// "What you get" when the only rows to review are held by an app.
    static func quitGain(_ rows: [CleanItem], now: Date) -> PageSummary.Column {
        let bytes = RunningState(items: rows, problem: nil, docker: nil, at: now).reclaimableBytes
        let apps = holders(rows)
        let title: String
        if bytes > 0 {
            title = apps.count == 1 ? L("Up to \(Fmt.bytes(bytes)) RAM back after reopening \(apps[0])")
                : L("Up to \(Fmt.bytes(bytes)) RAM back after reopening the apps")
        } else {
            title = L("Extra copies to clear")
        }
        return .init(title: title, detail: L("One copy of each server may still serve a live chat."))
    }

    /// "What to do" when the only rows to review are held by an app.
    static func quitAction(_ rows: [CleanItem]) -> PageSummary.Column {
        let apps = holders(rows)
        return .init(title: apps.count == 1 ? L("Quit and reopen \(apps[0])") : L("Quit and reopen the apps that hold them"),
                     detail: L("Copies can't be stopped one by one: stopping one could break a live chat. Reopening the app starts only the copies it needs."))
    }

    // MARK: The problem

    static func problem(_ c: Category, items: [CleanItem]) -> PageSummary.Column {
        let n = items.count
        let bytes = sum(items)
        let size = Fmt.bytes(bytes)
        let title: String
        switch c {
        case .worktrees:
            let repos = Set(items.compactMap(\.repoPath)).count
            title = repos > 1 ? L("\(n) agent worktrees across \(repos) repos")
                : (n == 1 ? L("1 agent worktree") : L("\(n) agent worktrees"))
        case .simulators:
            title = n == 1 ? (bytes > 0 ? L("1 simulator takes \(size)") : L("1 simulator"))
                : (bytes > 0 ? L("\(n) simulators take \(size)") : L("\(n) simulators"))
        case .caches:
            title = L("Agent tools filled \(size) of cache")
        case .build:
            title = L("Xcode build data takes \(size)")
        case .sessions:
            title = n == 1 ? L("1 transcript folder takes \(size)") : L("\(n) transcript folders take \(size)")
        case .agentData:
            title = n == 1 ? L("1 agent folder takes \(size)") : L("\(n) agent folders take \(size)")
        case .installers:
            title = n == 1 ? L("1 installer in Downloads takes \(size)") : L("\(n) installers in Downloads take \(size)")
        case .screenshots:
            title = n == 1 ? L("1 screenshot or recording takes \(size)") : L("\(n) screenshots and recordings take \(size)")
        case .processes:
            if items.allSatisfy({ $0.docker != nil }) {
                title = n == 1 ? L("1 Docker stack left running") : L("\(n) Docker stacks left running")
            } else if items.allSatisfy({ $0.safety == .keep }) {
                // Everything is in use: nothing was left behind.
                // The memory decides between rows with as many copies.
                let most = items.filter { $0.process?.mergedRows != nil }
                    .max { ($0.process?.mergedRows ?? 0, $0.bytes ?? 0) < ($1.process?.mergedRows ?? 0, $1.bytes ?? 0) }
                if let r = most, let copies = r.process?.mergedRows {
                    // As the header counts them: every process of every copy.
                    let n = items.reduce(0) { $0 + max(1, $1.process?.processCount ?? 1) }
                    return .init(title: L("\(n) processes running, all in use"),
                                 detail: L("Most copies: \(r.title) · \(String(copies)) copies · \(Fmt.bytes(r.bytes)) RAM"))
                }
                title = n == 1 ? L("1 process running, in use") : L("\(n) processes running, all in use")
            } else {
                title = n == 1 ? L("1 process left running") : L("\(n) processes left running")
            }
        }
        return .init(title: title, detail: mainReason(items).map { L("Most common: \($0.reason) (\($0.count))") })
    }

    /// The reason given most often, from the most actionable tier that has items (safe, then to
    /// review, then kept). Only the part before " · " counts (the rest is a path or a detail).
    static func mainReason(_ items: [CleanItem]) -> (reason: String, count: Int)? {
        for tier in [Safety.safe, .review, .keep] {
            let reasons = items.filter { $0.safety == tier }
                .compactMap { $0.reason.components(separatedBy: " · ").first?.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !reasons.isEmpty else { continue }
            var counts: [String: Int] = [:]
            var order: [String] = []
            for r in reasons {
                if counts[r] == nil { order.append(r) }
                counts[r, default: 0] += 1
            }
            // Most frequent; ties go to the reason seen first (scan order).
            var best = order[0]
            for r in order.dropFirst() where counts[r]! > counts[best]! { best = r }
            return (best, counts[best]!)
        }
        return nil
    }

    // MARK: What you get

    static func gain(_ c: Category, safe: [CleanItem], review: [CleanItem], history: [HistoryEntry], now: Date) -> PageSummary.Column {
        let safeBytes = sum(safe)
        let reviewBytes = sum(review)
        let title: String
        if c.isRunning {
            // Memory, not disk: stopping frees RAM (a session's RSS holds the rows it started).
            let ram = { (items: [CleanItem]) in RunningState(items: items, problem: nil, docker: nil, at: now).reclaimableBytes }
            let safeRAM = ram(safe), allRAM = ram(safe + review)
            if safe.isEmpty && review.isEmpty {
                return .init(title: L("Nothing to stop right now"), detail: nil)
            } else if safeRAM > 0 && allRAM > safeRAM {
                title = L("≈ \(Fmt.bytes(safeRAM)) RAM back now, up to \(Fmt.bytes(allRAM)) after review")
            } else if allRAM > 0 {
                title = L("≈ \(Fmt.bytes(allRAM)) RAM back, a cooler, quieter Mac")
            } else {
                let n = safe.count + review.count
                title = (safe + review).allSatisfy({ $0.docker != nil })
                    ? (n == 1 ? L("1 stack to stop") : L("\(n) stacks to stop")) : L("\(n) to stop")
            }
            return .init(title: title, detail: consequence(c))
        }
        if !safe.isEmpty && safeBytes > 0 {
            title = reviewBytes > 0
                ? L("\(Fmt.bytes(safeBytes)) back now, up to \(Fmt.bytes(safeBytes + reviewBytes)) after review")
                : L("≈ \(Fmt.bytes(safeBytes)) of SSD back")
        } else if !safe.isEmpty {
            // Sizes not measured yet (worktrees): count what can go.
            title = L("\(safe.count) \(CategoryCopy.unit(c, safe.count)) to clean")
        } else if !review.isEmpty {
            title = reviewBytes > 0 ? L("Up to \(Fmt.bytes(reviewBytes)) after review")
                : L("\(review.count) \(CategoryCopy.unit(c, review.count)) to review")
        } else {
            return .init(title: L("Nothing to clean right now"), detail: lastCleanup(c, history: history, now: now))
        }
        return .init(title: title, detail: consequence(c))
    }

    /// What cleaning does to the items, in plain words (the recovery side of the trade).
    static func consequence(_ c: Category) -> String {
        switch c {
        case .worktrees: return L("Their branches stay; git-ignored files such as .env and node_modules go with them.")
        case .simulators: return L("Agents create a fresh simulator when they need one again.")
        case .caches: return L("Each tool downloads what it needs again; nothing you made is lost.")
        case .build: return L("Xcode rebuilds it the next time you build.")
        case .sessions: return L("They go to the Trash, so you can restore any of them.")
        case .agentData: return L("Folders go to the Trash; restore any you still need.")
        case .installers: return L("Installers go to the Trash; you can download any again.")
        case .screenshots: return L("They go to the Trash; recent, tagged and renamed ones are kept.")
        case .processes: return L("Nothing on disk is deleted; the agent or tool can start it again.")
        }
    }

    /// "Last cleanup Today, 08:20: 38 items, 52 GB." from the newest run of this category in the
    /// history (lines up to `runGap` apart are one run); nil when it was never cleaned.
    static func lastCleanup(_ c: Category, history: [HistoryEntry], now: Date) -> String? {
        // Dry runs (dev build) cleaned nothing; a manual and an automatic run close together stay apart.
        let done = history.filter { $0.category == c && $0.result == .done && $0.dryRun != true }.sorted { $0.date > $1.date }
        guard let newest = done.first else { return nil }
        var run: [HistoryEntry] = [newest]
        for e in done.dropFirst() where e.trigger == newest.trigger {
            guard run.last!.date.timeIntervalSince(e.date) <= runGap else { break }
            run.append(e)
        }
        let n = run.count
        let bytes = run.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let when = Fmt.dayTime(newest.date, now: now)
        let what = "\(n) \(CategoryCopy.unit(c, n))"
        return bytes > 0 ? L("Last cleanup \(when): \(what), \(Fmt.bytes(bytes)).") : L("Last cleanup \(when): \(what).")
    }

    // MARK: What to do

    static func action(_ c: Category, button: PageSummary.Action?) -> PageSummary.Column {
        switch button {
        case .selectSafe?:
            return .init(title: safeAction(c), detail: safetyNote(c))
        case .review?:
            return .init(title: c == .agentData ? L("Review each folder") : L("Review before cleaning"),
                         detail: c == .agentData ? L("Nothing here is marked safe for you.") : safetyNote(c))
        case .showKept?:
            return .init(title: c == .worktrees ? L("Finish or discard the kept work") : L("Nothing to do"),
                         detail: keptNote(c))
        case .quitAndReopen(let app)?:
            return .init(title: L("Quit and reopen \(app)"), detail: nil)
        case nil:
            return .init(title: L("Nothing to do"), detail: nil)
        }
    }

    static func safeAction(_ c: Category) -> String {
        switch c {
        case .worktrees: return L("Remove the finished worktrees")
        case .simulators: return L("Delete the unused simulators")
        case .caches: return L("Clean the safe caches")
        case .build: return L("Delete the stale build data")
        case .sessions: return L("Trash transcripts of deleted folders")
        case .agentData: return L("Trash the unused folders")
        case .installers: return L("Trash installers of installed apps")
        case .screenshots: return L("Trash the ones you never opened")
        case .processes: return L("Stop what agents left running")
        }
    }

    /// The safety rule of the category, carried over from the banners this header replaces.
    static func safetyNote(_ c: Category) -> String {
        switch c {
        case .worktrees: return L("Worktrees with changes are never removed for you.")
        case .simulators: return L("Deleting cannot be undone. Running simulators are always kept.")
        case .caches: return L("Caches of apps that are open right now are kept.")
        case .build: return L("Build data that is recent or in use is kept.")
        case .sessions: return L("Folders with auto-memory always wait for your review.")
        case .agentData: return L("Agent folders can hold settings, models and sign-ins. They only go to the Trash.")
        case .installers: return L("Mounted images and new downloads are kept; every .pkg waits for your review.")
        case .screenshots: return L("Click a row to preview it first.")
        case .processes: return L("Nothing is stopped automatically; every stop asks first.")
        }
    }

    static func keptNote(_ c: Category) -> String {
        switch c {
        case .worktrees: return L("Worktrees with changes are never removed for you.")
        default: return L("Kept items are never cleaned. Each row says why.")
        }
    }

    static func emptyDetail(_ c: Category) -> String? {
        c == .worktrees ? L("No agent worktree on this Mac.") : nil
    }

    private static func sum(_ items: [CleanItem]) -> Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
}
