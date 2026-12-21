import SwiftUI
import AppKit

/// Screen 1 / 17: hero (safe to clean now + disk before/after), six category cards, cleanup history.
struct OverviewView: View {
    @ObservedObject var store: SweeperStore
    @Environment(\.palette) private var p

    var body: some View {
        let stats = store.overview
        VStack(spacing: 0) {
            PageHeader(title: L("Overview"), subtitle: subtitle, progress: store.headerProgress,
                       subtitleColor: !store.changed.isEmpty && store.scanStatusText == nil ? p.review : nil) {
                if store.scanStatusText == nil, let d = store.lastScan {
                    ScanStamp(text: L("Scanned \(ScanAge.text(d, now: store.now()))"), stale: isStale,
                              help: Fmt.dayTime(d, now: store.now()))
                }
                RescanButton(store: store)
            }
            PageScroll(padding: EdgeInsets(top: 28, leading: 24, bottom: 20, trailing: 24), spacing: 16) {
                if let progress = store.cleanProgress {
                    CleanProgressCard(progress: progress)
                } else if let share = store.share {
                    // SPEC §9.3: a manual clean of 5 GB or more gets the share card instead of the banner.
                    ShareCard(summary: share, onClose: {
                        store.dismissShare()
                        store.report = nil
                    }, onDisable: {
                        store.disableSharePrompt()
                        store.report = nil
                    })
                } else if let r = store.report {
                    ReportBanner(report: r) { store.report = nil }
                }
                hero(stats)
                // Same 3-column grid as the category cards: chart spans 2 columns, fast growth 1. Cleanup
                // history is the last card of the page.
                SpanColumns(columns: 3, spacing: 16, spans: [2, 1]) {
                    FreeSpaceCard(store: store)
                    GrowthCard(store: store)
                }
                if let running = store.runningOverview, !running.isEmpty {
                    RunningOverviewCard(model: running, open: { store.route = .running($0) },
                                        openSimulators: { store.route = .category(.simulators) })
                }
                let agentCards = stats.cards.filter { !$0.category.isUserFiles }
                let fileCards = stats.cards.filter { $0.category.isUserFiles }
                VStack(spacing: 16) {
                    ForEach(Array(stride(from: 0, to: agentCards.count, by: 3)), id: \.self) { start in
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(agentCards[start..<min(start + 3, agentCards.count)]) { card in categoryCard(card) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !fileCards.isEmpty {
                    // DESIGN §8: the user's files, in their own row; not part of the hero or its clean button.
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Your files")).monoLabel(0.85).foregroundColor(p.muted)
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(fileCards) { card in
                                if store.isEnabled(card.category) { categoryCard(card) } else { offCard(card.category) }
                            }
                            Color.clear.frame(maxWidth: .infinity)   // keeps the 3-column grid
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                historyCard
            }
        }
    }

    private var subtitle: String {
        if let s = store.scanStatusText { return s }
        guard store.lastScan != nil else { return L("Not scanned yet") }
        // When it ran sits next to Rescan (`ScanStamp`).
        let n = store.categories.filter(store.isEnabled).count
        var out = n == 1 ? L("1 category") : L("\(n) categories")
        let changed = store.changed.count
        if changed > 0 {
            out += L(" · \(changed) changed since the scan")
        }
        return out
    }

    /// Results older than 30 minutes, or a category changed: the scan time turns `review`.
    private var isStale: Bool {
        guard store.scanStatusText == nil, let d = store.lastScan else { return false }
        return store.now().timeIntervalSince(d) > ScanAge.staleAfter || !store.changed.isEmpty
    }

    // MARK: Hero

    private func hero(_ s: OverviewStats) -> some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Safe to clean now, no data lost"))
                    .font(Typo.body).foregroundColor(p.secondary)
                Text(Fmt.bytes(s.safeBytes))
                    .font(Typo.hero).tracking(-0.8).monospacedDigit().foregroundColor(p.text)
                    .opacity(store.isScanning ? 0.45 : 1)
                // Both lines are always laid out (one hidden) so the column, and the bar next to
                // it, keep their width while a scan runs.
                ZStack(alignment: .leading) {
                    Text(L("\(s.safeCount) safe items · \(s.reviewCount) more need your review"))
                        .font(Typo.body).foregroundColor(p.body)
                        .opacity(store.isScanning ? 0 : 1)
                    HStack(spacing: 6) {
                        if store.isScanning { Spinner(size: 11) } else { Color.clear.frame(width: 11, height: 11) }
                        Text(L("Totals update as each category finishes"))
                            .font(Typo.body).foregroundColor(p.accent)
                    }
                    .opacity(store.isScanning ? 1 : 0)
                    .accessibilityHidden(!store.isScanning)
                }
            }
            .fixedSize()
            diskBar(s).frame(maxWidth: .infinity)
            Button(L("Clean \(s.safeCount) safe items")) { store.requestSafeClean() }
                .buttonStyle(.sweep(.primary, large: true))
                // Waits for the scan to finish: the list it would clean is still changing.
                .disabled(s.safeCount == 0 || store.isCleaning || store.isScanning)
                .fixedSize()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .card()
    }

    /// What the safe total is made of, one segment per category (click to open it), and the free
    /// space before → after the clean.
    @ViewBuilder private func diskBar(_ s: OverviewStats) -> some View {
        let parts = s.safeByCategory
        let total = max(1, parts.reduce(Int64(0)) { $0 + $1.bytes })
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L("Made of"))
                Spacer()
                if let d = store.disk {
                    (Text(L("Free ")) + Text(Fmt.bytes(d.freeBytes)).foregroundColor(p.text).bold()
                     + Text(" → ") + Text(Fmt.bytes(d.freeBytes + s.safeBytes)).foregroundColor(p.safe).bold()
                     + Text(L(" after cleanup")))
                        .lineLimit(1)
                }
            }
            .font(Typo.small).foregroundColor(p.secondary)
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                        Button { store.route = .category(part.category) } label: {
                            Rectangle().fill(p.color(for: part.category))
                        }
                        .buttonStyle(.plain)
                        .pointer()
                        .help("\(CategoryCopy.title(part.category)) · \(Fmt.bytes(part.bytes))")
                        .frame(width: max(3, (geo.size.width - CGFloat(max(0, parts.count - 1)) * 2) * CGFloat(Double(part.bytes) / Double(total))))
                    }
                    Spacer(minLength: 0)
                }
                .background(p.border)
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(parts.map { "\(CategoryCopy.title($0.category)) \(Fmt.bytes($0.bytes))" }.joined(separator: ", "))
            HStack(spacing: 16) {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    legend(p.color(for: part.category), "\(CategoryCopy.shortTitle(part.category)) \(Fmt.bytes(part.bytes))")
                }
            }
            .opacity(store.isScanning ? 0.45 : 1)
        }
    }

    private func legend(_ c: Color, _ s: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8)
            Text(s).font(Typo.small).foregroundColor(p.body)
        }
    }

    // MARK: Cards

    private func categoryCard(_ card: OverviewStats.CardInfo) -> some View {
        let pending = store.isPending(card.category)
        let scanning = (pending && card.itemCount == 0) || store.isMeasuring(card.category)
        let changedAt = store.changed[card.category]
        let current = card.hasBytes ? Double(card.totalBytes) : Double(card.selectableCount)
        let series = TrendMath.categorySeries(store.trendSamples, card.category, bytes: card.hasBytes, now: store.now())
        let trend = CardTrend.make(series: series, current: current, hasBytes: card.hasBytes, category: card.category)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(CategoryCopy.title(card.category)).font(Typo.groupTitle).foregroundColor(p.text).lineLimit(1)
                Spacer(minLength: 6)
                Group {
                    if pending {
                        ScanningTag()
                    } else if changedAt != nil {
                        ChangedTag()
                    } else {
                        SafetyBadge(safety: card.badge.safety, text: card.badge.text)
                    }
                }
                .frame(height: 20)
            }
            Group {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(scanning ? "—" : card.headline).font(Typo.cardNumber).monospacedDigit().foregroundColor(p.text)
                        // The trend line keeps its height even when there is no trend yet.
                        Text(scanning ? " " : (trend?.text ?? " ")).font(Typo.sans(11.5))
                            .foregroundColor(trend?.direction == .up ? p.review : (trend?.direction == .down ? p.safe : p.secondary))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Sparkline(values: scanning ? [] : series + [current])
                }
                Text(summary(card))
                    .font(Typo.small).foregroundColor(p.secondary)
                    // Always 3 lines tall, so cards keep their size when the summary changes.
                    .lineLimit(3, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Numbers from the previous scan stay visible but faded until this category finishes.
            .opacity(pending ? 0.45 : 1)
            // Stays while that category is rescanned (button disabled), so the card does not shrink
            // until the new numbers are in.
            if let changedAt {
                Rule(color: p.line).padding(.top, 2)
                HStack(spacing: 8) {
                    Text(L("New writes since \(Fmt.time(changedAt))"))
                        .font(Typo.small).foregroundColor(p.body).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(L("Rescan")) { store.rescan(card.category) }
                        .buttonStyle(.sweep(.secondary))
                        .disabled(store.isScanning)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .contentShape(Rectangle())
        // The card opens its category; it is not a Button so "Rescan this" inside it stays its own control.
        .onTapGesture { store.route = .category(card.category) }
        .pointer()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.route = .category(card.category) }
    }

    /// A "Your files" category that is off: OFF instead of numbers; opens its page (screen 21).
    private func offCard(_ c: Category) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(CategoryCopy.title(c)).font(Typo.groupTitle).foregroundColor(p.secondary).lineLimit(1)
                Spacer(minLength: 6)
                Text(L("OFF")).monoLabel().foregroundColor(p.keep)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(p.keepBg))
            }
            Text(L("OFF")).font(Typo.cardNumber).foregroundColor(p.muted)
            Text(c == .installers ? L("Turn on to scan ~/Downloads") : L("Turn on to scan the Desktop"))
                .font(Typo.small).foregroundColor(p.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .contentShape(Rectangle())
        .onTapGesture { store.route = .category(c) }
        .pointer()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.route = .category(c) }
    }

    private func summary(_ card: OverviewStats.CardInfo) -> String {
        if let s = store.scan(card.category).summary { return s }
        let n = card.itemCount
        return "\(n) \(CategoryCopy.unit(card.category, n))" + (card.hasBytes ? " · \(Fmt.bytes(card.totalBytes))" : "")
    }

    // MARK: History

    private var historyCard: some View {
        let lines = HistoryLine.lines(from: store.history, limit: 2)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("Cleanup history")).font(Typo.groupTitle).foregroundColor(p.text)
                Spacer()
                if !store.history.isEmpty {
                    Button(L("See all")) { store.openHistory() }
                        .buttonStyle(.plain).font(Typo.small).foregroundColor(p.accent).pointer()
                }
            }
            .padding(.vertical, 10)
            if lines.isEmpty {
                Rule(color: p.line)
                Text(L("Nothing cleaned yet.")).font(Typo.body).foregroundColor(p.secondary).padding(.vertical, 10)
            }
            ForEach(lines) { line in
                Rule(color: p.line)
                // A row opens the history sheet at that run.
                Button { store.openHistory(at: line.date) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(Fmt.dayTime(line.date)).font(Typo.small).foregroundColor(p.secondary)
                        Text(line.text).font(Typo.sans(12.5)).foregroundColor(p.text).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        // The command, as a quiet mono chip (like the branch chip); the safety
                        // colors stay for safety levels. A failed run keeps the review tone.
                        Text(line.actionLabel)
                            .font(Typo.mono(10.5))
                            .foregroundColor(line.result == .failed ? p.review : p.body)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 3).fill(line.result == .failed ? p.reviewBg : p.control))
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
            }
            Spacer(minLength: 0)
            Rule(color: p.line)
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: Icons.shield).font(.system(size: 12)).foregroundColor(p.accent)
                Text(L("Nothing is deleted on its own. Your data goes to the Trash; only caches that rebuild themselves are deleted outright."))
                    .font(Typo.sans(11.5)).foregroundColor(p.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 10)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }
}

/// Result of the last clean (Executor outcomes), dismissible.
struct ReportBanner: View {
    @Environment(\.palette) private var p
    let report: CleanReport
    var onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: report.failed > 0 ? "exclamationmark.circle" : "checkmark.circle")
                .foregroundColor(report.failed > 0 ? p.danger : p.safe)
            VStack(alignment: .leading, spacing: 4) {
                Text(report.summary).font(Typo.bodySemibold).foregroundColor(p.text)
                ForEach(report.notes, id: \.self) { n in
                    Text(n).font(Typo.small).foregroundColor(p.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain)
                .pointer()
                .foregroundColor(p.secondary)
                .accessibilityLabel(L("Close"))
        }
        .padding(12)
        .resultCard(failed: report.failed > 0)
    }
}

/// Lays children side by side on an N-column grid (equal columns, fixed gutter), each child
/// spanning `spans[i]` columns; all children get the height of the tallest.
struct SpanColumns: Layout {
    var columns: Int
    var spacing: CGFloat
    var spans: [Int]

    private func widths(_ total: CGFloat, count: Int) -> [CGFloat] {
        let col = (total - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        return (0..<count).map { i in
            let n = CGFloat(i < spans.count ? spans[i] : 1)
            return col * n + spacing * (n - 1)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 900
        let ws = widths(total, count: subviews.count)
        let h = zip(subviews, ws).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: total, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (v, w) in zip(subviews, widths(bounds.width, count: subviews.count)) {
            v.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}
