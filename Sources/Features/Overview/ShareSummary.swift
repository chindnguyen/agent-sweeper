import Foundation

// MARK: - Sharing after a cleanup (SPEC §9.3)
//
// What the "Reclaimed X GB" card, the share image and the shared text show. Built from the
// Executor's outcomes of one manual clean; pure values so tests can check the threshold, the
// rounding and the text without the UI. The text holds only numbers and category names: never a
// path, a repo or simulator name, the Mac's name or an account.

struct ShareSummary: Equatable {
    struct Part: Equatable {
        var category: Category
        var bytes: Int64
    }

    /// Bytes of the `done` outcomes.
    var bytes: Int64
    var done: Int
    var skipped: Int
    var failed: Int
    /// Bytes per category from the `done` outcomes, largest first.
    var parts: [Part]
    /// Free space of the startup volume before and after the clean (nil when it could not be read).
    var volume: String?
    var freeBefore: Int64?
    var freeAfter: Int64?
    /// Since the app was first used: bytes of every `done` history line, and how many cleanups.
    var lifetimeBytes: Int64
    var lifetimeRuns: Int
    /// Dev build: nothing was really removed (the card says "Dry run").
    var dryRun: Bool
    /// When the Executor returned ("Cleanup done · 23:25").
    var date = Date()

    /// A manual clean shows the card from 5 GB reclaimed (SPEC §9.3).
    static let threshold: Int64 = 5_000_000_000
    static let link = "https://sweeper.chind.app/?ref=share"
    static let domain = "sweeper.chind.app"

    /// The card for a manual clean, or nil when it stays the usual result banner: automatic runs,
    /// simulator shutdowns and cleans under 5 GB.
    static func make(outcomes: [ExecutionOutcome], trigger: Trigger,
                     before: DiskStatus?, after: DiskStatus?, history: [HistoryEntry],
                     now: Date = Date()) -> ShareSummary? {
        guard trigger == .manual else { return nil }
        // Stopping a process (SPEC §15) frees memory, not disk: never part of what was reclaimed.
        let done = outcomes.filter { $0.result == .done && $0.item.action?.kind != .simctlShutdown && !$0.item.category.isRunning }
        let bytes = done.reduce(Int64(0)) { $0 + max(0, $1.item.bytes ?? 0) }
        guard bytes >= threshold else { return nil }
        var byCategory: [Category: Int64] = [:]
        for o in done { byCategory[o.item.category, default: 0] += max(0, o.item.bytes ?? 0) }
        let parts = byCategory.filter { $0.value > 0 }
            .map { Part(category: $0.key, bytes: $0.value) }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.category.rawValue < $1.category.rawValue }
        let life = lifetime(history)
        let dryRun = outcomes.contains(where: \.dryRun)
        // A dry run frees nothing: show what the clean would have freed rather than "89 → 89 GB".
        let freeAfter = dryRun ? before.map { $0.freeBytes + bytes } : after?.freeBytes
        return ShareSummary(
            bytes: bytes,
            done: done.count,
            skipped: outcomes.filter { $0.result == .skipped }.count,
            failed: outcomes.filter { $0.result == .failed }.count,
            parts: parts,
            volume: after?.name ?? before?.name,
            freeBefore: before?.freeBytes,
            freeAfter: freeAfter,
            // The history is read after the clean, so it already holds this run; never show less
            // than this run even if the file could not be read.
            lifetimeBytes: max(life.bytes, bytes),
            lifetimeRuns: max(life.runs, 1),
            dryRun: dryRun,
            date: now)
    }

    /// Total of `done` lines in `history.jsonl` and the number of cleanups they belong to (one
    /// run = the lines of one minute, as in the history sheet). Simulator shutdowns free nothing.
    static func lifetime(_ history: [HistoryEntry]) -> (bytes: Int64, runs: Int) {
        let done = history.filter { $0.result == .done && $0.action != .simctlShutdown && !$0.category.isRunning }
        let bytes = done.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
        let runs = Set(done.map { CleanupRun.minute(of: $0.date) }).count
        return (bytes, runs)
    }

    /// At most the 3 largest categories (image and text).
    var top: [Part] { Array(parts.prefix(3)) }

    // MARK: Numbers

    /// Rounding for the image and the text: whole GB from 10 GB, one decimal under it ("6.4 GB"),
    /// without a trailing ".0" ("8 GB", as in the artboard's text).
    static func roundedGB(_ bytes: Int64, vietnamese: Bool = L10n.isVietnamese()) -> String {
        let gb = Double(max(0, bytes)) / 1_000_000_000
        if gb >= 10 { return "\(Int(gb.rounded())) GB" }
        let r = (gb * 10).rounded() / 10
        if r == r.rounded() { return "\(Int(r)) GB" }
        let s = String(format: "%.1f", r)
        return (vietnamese ? s.replacingOccurrences(of: ".", with: ",") : s) + " GB"
    }

    // MARK: Text that is copied / shared

    /// "I just reclaimed 63 GB my AI coding agents left behind: 41 GB of old git worktrees, … →
    /// link", in the app's language.
    var shareText: String {
        let list = top.map { Self.phrase($0.category, Self.roundedGB($0.bytes)) }.joined(separator: ", ")
        return L("I just reclaimed \(Self.roundedGB(bytes)) my AI coding agents left behind: \(list). Cleaned with Agent Sweeper → \(Self.link)")
    }

    /// One category in the shared text ("41 GB of old git worktrees").
    static func phrase(_ c: Category, _ size: String) -> String {
        switch c {
        case .worktrees: return L("\(size) of old git worktrees")
        case .simulators: return L("\(size) of iOS simulators")
        case .caches: return L("\(size) of caches")
        case .build: return L("\(size) of Xcode build data")
        case .sessions: return L("\(size) of old session history")
        case .agentData: return L("\(size) of unused agent data")
        case .installers: return L("\(size) of old installers")
        case .screenshots: return L("\(size) of old screenshots")
        // Never shared: stopping a process frees no disk space (`make` leaves them out).
        case .processes: return size
        }
    }

    /// The label of a category on the image ("worktree 41 GB").
    static func imageLabel(_ c: Category, _ bytes: Int64) -> String {
        "\(CategoryCopy.shortTitle(c).lowercased()) \(roundedGB(bytes))"
    }
}
