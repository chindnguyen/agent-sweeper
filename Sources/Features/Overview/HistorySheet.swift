import SwiftUI

/// One cleanup run: every history entry written in the same minute (one press of Clean, or one
/// auto-clean), newest run first.
struct CleanupRun: Identifiable, Equatable {
    var id: Int { minute }
    var minute: Int
    var date: Date
    var entries: [HistoryEntry]

    /// Disk freed by the run: a stopped process's memory is not counted (SPEC §4 invariant 20).
    var bytes: Int64 { entries.filter { $0.result == .done && !$0.category.isRunning }.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) } }
    var doneCount: Int { entries.filter { $0.result == .done }.count }
    var trigger: Trigger {
        [Trigger.auto, .cli].first { t in entries.contains { $0.trigger == t } } ?? .manual
    }

    var triggerLabel: String {
        switch trigger {
        case .auto: return L("Auto")
        case .manual: return L("Manual")
        case .cli: return L("Command line")
        }
    }

    static func minute(of date: Date) -> Int { Int(date.timeIntervalSince1970 / 60) }

    static func make(_ history: [HistoryEntry]) -> [CleanupRun] {
        let byMinute = Dictionary(grouping: history) { minute(of: $0.date) }
        return byMinute.keys.sorted(by: >).map { k in
            let es = byMinute[k]!.sorted { $0.date < $1.date }
            return CleanupRun(minute: k, date: es[0].date, entries: es)
        }
    }
}

/// "Cleanup history" sheet, opened from a chart marker (scrolled to that run) or "See all".
struct HistorySheet: View {
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    let history: [HistoryEntry]
    let home: String
    /// Minute of the run to scroll to and highlight.
    var focus: Int?
    var onClose: () -> Void

    var body: some View {
        let runs = CleanupRun.make(history)
        SheetChrome(width: 720) {
            SheetHeader(title: L("Cleanup history"),
                        subtitle: runs.isEmpty ? L("Nothing cleaned yet.")
                            : L("\(runs.count) runs · \(history.count) records, newest first"))
            if isSnapshot {
                // ImageRenderer draws no ScrollView content: show the top of the list, clipped.
                Color.clear.frame(height: 440)
                    .overlay(alignment: .top) { list(runs).fixedSize(horizontal: false, vertical: true) }
                    .clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView { list(runs) }
                        .frame(height: 440)
                        .onAppear { if let focus { reader.scrollTo(focus, anchor: .top) } }
                }
            }
            HStack {
                Spacer()
                Button(L("Close"), action: onClose)
                    .buttonStyle(.sweep(.secondary))
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func list(_ runs: [CleanupRun]) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(runs) { run in runView(run).id(run.minute) }
        }
        .padding(.vertical, 2)
    }

    private func runView(_ run: CleanupRun) -> some View {
        let on = run.minute == focus
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(Fmt.dayTime(run.date)).font(Typo.sans(13, .semibold)).foregroundColor(p.text)
                Text(run.triggerLabel).monoLabel()
                    .foregroundColor(p.secondary)
                Spacer()
                Text(L("\(run.doneCount)/\(run.entries.count) done"))
                    .font(Typo.small).foregroundColor(p.secondary)
                if run.bytes > 0 {
                    Text("+\(Fmt.bytes(run.bytes))").font(Typo.sans(12.5, .semibold)).monospacedDigit().foregroundColor(p.safe)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Rule(color: p.line)
            ForEach(Array(run.entries.enumerated()), id: \.offset) { i, e in
                if i > 0 { Rule(color: p.line).padding(.leading, 12) }
                entryRow(e)
            }
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(on ? p.accentBg : p.panel))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? p.accentBorder : p.border, lineWidth: 1))
        .overlay(alignment: .leading) { if on { Rectangle().fill(p.accent).frame(width: 3) } }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func entryRow(_ e: HistoryEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            SafetyBadge(safety: e.result == .done ? .safe : (e.result == .failed ? .review : .keep), text: resultLabel(e.result))
                .frame(width: 70, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.abbreviate(e.path, home: home)).font(Typo.mono(11.5)).foregroundColor(p.text)
                    .lineLimit(1).truncationMode(.middle)
                Text("\(e.category.title) · \(actionLabel(e.action)) · \(e.reason)").font(Typo.small).foregroundColor(p.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(e.bytes.map { Fmt.bytes($0) } ?? "—").font(Typo.small).monospacedDigit().foregroundColor(p.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .textSelection(.enabled)
    }

    private func resultLabel(_ r: ExecutionResult) -> String {
        switch r {
        case .done: return L("Done")
        case .skipped: return L("Skipped")
        case .failed: return L("Failed")
        }
    }

    private func actionLabel(_ a: CleanAction.Kind?) -> String {
        HistoryLine(id: "", date: Date(), text: "", action: a, result: .done).actionLabel
    }
}
