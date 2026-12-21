import SwiftUI

extension SweeperStore {
    /// Header progress (0…1) while a scan runs, nil otherwise.
    var headerProgress: Double? {
        guard isScanning else { return nil }
        let p = scanProgress
        return p.total == 0 ? 0 : Double(p.done) / Double(p.total)
    }

    /// "Scanning · 2 of 6 categories done" while a scan runs.
    var scanStatusText: String? {
        guard isScanning else { return nil }
        let p = scanProgress
        guard p.total > 0 else { return L("Scanning…") }
        return L("Scanning · \(p.done) of \(p.total) categories done")
    }
}

/// "Rescan", or a spinner and "Scanning…" while a scan runs (not clickable then).
struct RescanButton: View {
    @ObservedObject var store: SweeperStore

    var body: some View {
        let busy = store.isScanning
        Button { if !busy { store.rescan() } } label: {
            HStack(spacing: 7) {
                if busy { Spinner(size: 11) }
                Text(busy ? L("Scanning…") : L("Rescan"))
            }
        }
        .buttonStyle(.sweep(busy ? .secondary : .outline))
        .fixedSize()
        .allowsHitTesting(!busy)
        .accessibilityHint(busy ? L("A scan is running") : "")
    }
}

/// When the page's data was read, next to its Rescan / Refresh button: "Scanned 12 min ago".
/// `review` once it is getting old; the exact time in the tooltip. Shown whole or not at all: in a
/// narrow header it shares the free width with the title column (same layout priority) and hides
/// when its share is too small, so the title and the facts are never cut for it.
struct ScanStamp: View {
    @Environment(\.palette) private var p
    let text: String
    var stale = false
    var help: String? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text).font(Typo.small).foregroundColor(stale ? p.review : p.secondary)
                .lineLimit(1).fixedSize()
                .help(help ?? text)
            Color.clear.frame(width: 0, height: 0)
        }
        .layoutPriority(-1)
    }
}

/// Small "scanning" tag for a card or row: spinner + label.
/// "● CHANGED" on a card whose folders were written to after its scan.
struct ChangedTag: View {
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(p.accent).frame(width: 6, height: 6)
            Text(L("Changed")).monoLabel().foregroundColor(p.accent)
        }
        .fixedSize()
    }
}

/// Relative age of the last scan for the overview subtitle: "just now", "12 min ago", "2 h ago".
enum ScanAge {
    static let staleAfter: TimeInterval = 30 * 60

    static func text(_ date: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 60 { return L("just now") }
        if s < 3600 { let m = Int(s / 60); return L("\(m) min ago") }
        if s < 86_400 { let h = Int(s / 3600); return L("\(h) h ago") }
        return L("at \(Fmt.dayTime(date, now: now))")
    }
}

struct ScanningTag: View {
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 5) {
            Spinner(size: 10)
            Text(L("Scanning")).monoLabel().foregroundColor(p.accent)
        }
        .fixedSize()
    }
}
