import SwiftUI
import Charts

// MARK: - Logic (unit-tested)

/// "↑ 28 GB in 14 days" under a card's number, from the category's scan samples.
struct CardTrend: Equatable {
    enum Direction: Equatable { case up, down, flat }
    var direction: Direction
    var text: String

    static func make(series: [Double], current: Double, hasBytes: Bool, category: Category, days: Int = 14) -> CardTrend? {
        guard let first = series.first, series.count >= 2 || first != current else { return nil }
        let delta = current - first
        let period = L("in \(days) days")
        if hasBytes {
            // Changes under 1% (or 50 MB) read as "no change".
            if abs(delta) < max(50e6, abs(first) * 0.01) {
                return CardTrend(direction: .flat, text: L("no change \(period)"))
            }
            let amount = Fmt.bytes(Int64(abs(delta)))
            return CardTrend(direction: delta > 0 ? .up : .down, text: "\(delta > 0 ? "↑" : "↓") \(amount) \(period)")
        }
        let n = Int(abs(delta).rounded())
        if n == 0 { return CardTrend(direction: .flat, text: L("no change \(period)")) }
        return CardTrend(direction: delta > 0 ? .up : .down,
                         text: "\(delta > 0 ? "↑" : "↓") \(n) \(CategoryCopy.unit(category, n)) \(period)")
    }
}

/// Cleanup runs to mark on the chart: history entries that were done, grouped by minute.
struct CleanupMarker: Identifiable, Equatable {
    var id: Date { date }
    var date: Date
    var count: Int
    var bytes: Int64
    var label: String

    static func make(_ history: [HistoryEntry]) -> [CleanupMarker] {
        let done = history.filter { $0.result == .done }
        let runs = Dictionary(grouping: done) { Int($0.date.timeIntervalSince1970 / 60) }
        return runs.keys.sorted().map { k in
            let es = runs[k]!
            let bytes = es.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
            // Name the biggest part of the run by category and action: "38 worktrees" (removed), not
            // counting the 4 stale records pruned in the same minute.
            struct Part: Hashable { var category: Category; var action: CleanAction.Kind? }
            let top = Dictionary(grouping: es) { Part(category: $0.category, action: $0.action) }
                .max { $0.value.count < $1.value.count }!
            let n = top.value.count
            let unit = CategoryCopy.unit(top.key.category, n)
            return CleanupMarker(date: es[0].date, count: es.count, bytes: bytes,
                                 label: L("cleaned \(n) \(unit)"))
        }
    }
}

// MARK: - Free space card

/// "Free space · Macintosh HD" with the live reading, its change, and the chart (artboard 1c).
struct FreeSpaceCard: View {
    @ObservedObject var store: SweeperStore
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    /// Point under the pointer (hover, or click-and-drag) whose value the tooltip shows.
    @State private var hover: Date?

    init(store: SweeperStore, hover: Date? = nil) {
        self.store = store
        _hover = State(initialValue: hover)
    }

    var body: some View {
        let now = store.now()
        let pts = TrendMath.freeSeries(store.trendSamples, live: store.disk?.freeBytes, range: store.trendRange, now: now)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 10) {
                        Text(L("Free space") + (store.disk.map { " · \($0.name)" } ?? ""))
                            .font(Typo.groupTitle).foregroundColor(p.text).lineLimit(1)
                        if store.isLive || isSnapshot { LiveBadge() }
                    }
                    numbers(pts)
                }
                Spacer(minLength: 8)
                RangePicker(selection: $store.trendRange)
            }
            if pts.count >= 2 {
                chart(pts, now: now)
                    .frame(minHeight: 170, maxHeight: .infinity)
            } else {
                Text(L("Collecting samples: the chart fills in over the next hours."))
                    .font(Typo.small).foregroundColor(p.secondary)
                    .frame(maxWidth: .infinity, minHeight: 170)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    private func numbers(_ pts: [TrendMath.Point]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(store.disk.map { Fmt.bytes($0.freeBytes) } ?? "—")
                .font(Typo.cardNumber).monospacedDigit().foregroundColor(p.text)
            if let d = store.disk, let s = store.diskAtScan, let at = store.lastScan {
                let delta = d.freeBytes - s.freeBytes
                Text(abs(delta) < 100_000_000
                     ? L("unchanged since \(Fmt.time(at))")
                     : L("\(signed(delta)) since \(Fmt.time(at))"))
                    .font(Typo.small)
                    .fixedSize()
                    .foregroundColor(delta < -100_000_000 ? p.danger : (delta > 100_000_000 ? p.safe : p.secondary))
            }
            if let change = TrendMath.freeChange(pts) {
                Text("· \(signed(Int64(change * 1e9))) / \(store.trendRange.title)").font(Typo.small).foregroundColor(p.secondary)
                    .truncationMode(.tail).layoutPriority(-1)
            }
        }
        .lineLimit(1)
    }

    private func signed(_ bytes: Int64) -> String {
        (bytes < 0 ? "−" : "+") + Fmt.bytes(abs(bytes))
    }

    private func chart(_ pts: [TrendMath.Point], now: Date) -> some View {
        let warn = Double(AppSettings().alertsWarnBelowGB)
        let from = now.addingTimeInterval(-store.trendRange.seconds)
        let markers = CleanupMarker.make(store.history).filter { $0.date >= from }
        let top = max(warn, pts.map(\.gb).max() ?? warn) * 1.15
        let last = pts.last!
        return Chart {
            ForEach(Array(pts.enumerated()), id: \.offset) { _, pt in
                AreaMark(x: .value("t", pt.date), y: .value("GB", pt.gb))
                    .foregroundStyle(LinearGradient(colors: [p.accent.opacity(0.22), p.accent.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("t", pt.date), y: .value("GB", pt.gb))
                    .foregroundStyle(p.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            RuleMark(y: .value("warn", warn))
                .foregroundStyle(p.review.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .annotation(position: .top, alignment: .leading) {
                    Text(L("WARNING THRESHOLD")).font(Typo.mono(9.5)).foregroundColor(p.review)
                }
            ForEach(markers) { m in
                RuleMark(x: .value("clean", m.date))
                    .foregroundStyle(p.safe.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
        }
        .chartYScale(domain: 0...top)
        .chartXScale(domain: from...now)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine().foregroundStyle(p.line)
                AxisValueLabel { if let g = v.as(Double.self) { Text("\(Int(g)) GB").font(Typo.mono(10)).foregroundColor(p.muted) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: store.trendRange == .day ? 6 : 7)) { v in
                AxisValueLabel {
                    if let d = v.as(Date.self) { Text(axisLabel(d)).font(Typo.mono(10)).foregroundColor(p.muted) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                let plot = geo[proxy.plotAreaFrame]
                if let pos = proxy.position(for: (x: last.date, y: last.gb)) {
                    LivePoint().position(x: plot.minX + pos.x, y: plot.minY + pos.y)
                }
                // Hover (or press and drag) anywhere on the plot to read the value at that time.
                Rectangle().fill(Color.clear).contentShape(Rectangle())
                    .frame(width: plot.width, height: plot.height)
                    .position(x: plot.midX, y: plot.midY)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc): hover = proxy.value(atX: loc.x, as: Date.self)
                        case .ended: hover = nil
                        }
                    }
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { g in hover = proxy.value(atX: g.location.x, as: Date.self) }
                        .onEnded { _ in hover = nil })
                // Cleanup markers: the line and the newest run's label open the history at that run.
                ForEach(markers) { m in
                    if let mx = proxy.position(forX: m.date) {
                        let x = plot.minX + mx
                        Button { store.openHistory(at: m.date) } label: {
                            Rectangle().fill(Color.clear).frame(width: 14, height: plot.height).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointer()
                        .help(L("\(m.label) · open the history"))
                        .position(x: x, y: plot.midY)
                        if m == markers.last {
                            Button { store.openHistory(at: m.date) } label: { markerLabel(m) }
                                .buttonStyle(.plain)
                                .pointer()
                                .help(L("Open the history of this cleanup"))
                                .fixedSize()
                                .frame(width: 0, height: 0, alignment: .bottomTrailing)
                                .position(x: x, y: plot.minY)
                        }
                    }
                }
                if let h = hover, let pt = TrendMath.nearest(pts, to: h),
                   let pos = proxy.position(for: (x: pt.date, y: pt.gb)) {
                    let x = plot.minX + pos.x, y = plot.minY + pos.y
                    let flip = x + 150 > plot.maxX
                    Rectangle().fill(p.muted.opacity(0.7)).frame(width: 1, height: plot.height)
                        .position(x: x, y: plot.midY).allowsHitTesting(false)
                    Circle().fill(p.accent).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(p.bg, lineWidth: 2))
                        .position(x: x, y: y).allowsHitTesting(false)
                    // Right of the point, or left of it near the right edge.
                    HoverTip(point: pt, live: last, range: store.trendRange, isLive: pt == last)
                        .fixedSize()
                        .frame(width: 0, height: 0, alignment: flip ? .trailing : .leading)
                        .position(x: x + (flip ? -12 : 12), y: max(plot.minY + 30, min(y - 10, plot.maxY - 30)))
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L("Free space chart"))
        .accessibilityValue(pts.first.map { "\(Fmt.bytes(Int64($0.gb * 1e9))) → \(Fmt.bytes(Int64(last.gb * 1e9)))" } ?? "")
    }

    private func markerLabel(_ m: CleanupMarker) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("▲ " + (m.bytes > 0 ? "+\(Fmt.bytes(m.bytes)) · " : "") + Fmt.time(m.date))
                .font(Typo.mono(10, .semibold)).foregroundColor(p.safe)
            Text(m.label).font(Typo.sans(10.5)).foregroundColor(p.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.safeBg))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.safe.opacity(0.25)))
        .padding(.trailing, 6)
    }

    private func axisLabel(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: L10n.isVietnamese() ? "vi_VN" : "en_US")
        switch store.trendRange {
        case .day: f.dateFormat = "HH:mm"
        case .week:
            if Calendar.current.isDate(d, inSameDayAs: store.now()) { return L("Today") }
            f.dateFormat = "EEE"
        case .month: f.dateFormat = L10n.isVietnamese() ? "d/M" : "MMM d"
        }
        return f.string(from: d)
    }
}

/// 24 hours / 7 days / 30 days.
struct RangePicker: View {
    @Environment(\.palette) private var p
    @Binding var selection: TrendRange

    var body: some View {
        HStack(spacing: 0) {
            ForEach(TrendRange.allCases) { r in
                let on = r == selection
                Button { selection = r } label: {
                    Text(r.title)
                        .font(on ? Typo.sans(11.5, .semibold) : Typo.sans(11.5))
                        .foregroundColor(on ? p.text : p.secondary)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 3).fill(on ? p.surface : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(on ? p.control : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.line))
    }
}

/// Tooltip on the chart: when, how much was free, and how that compares to now.
private struct HoverTip: View {
    @Environment(\.palette) private var p
    let point: TrendMath.Point
    let live: TrendMath.Point
    let range: TrendRange
    let isLive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(isLive ? L("Now") : when).font(Typo.mono(10.5)).foregroundColor(p.secondary)
            Text(Fmt.bytes(Int64(point.gb * 1e9))).font(Typo.sans(13, .semibold)).monospacedDigit().foregroundColor(p.text)
            if !isLive {
                let d = live.gb - point.gb
                Text(abs(d) < 0.1 ? L("same as now")
                     : L("\(d < 0 ? "−" : "+")\(Fmt.bytes(Int64(abs(d) * 1e9))) to now"))
                    .font(Typo.sans(11)).foregroundColor(d < -0.1 ? p.danger : (d > 0.1 ? p.safe : p.secondary))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.control))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }

    private var when: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: L10n.isVietnamese() ? "vi_VN" : "en_US")
        f.dateFormat = range == .day ? "HH:mm" : (L10n.isVietnamese() ? "EEE, d/M · HH:mm" : "EEE, MMM d · HH:mm")
        return f.string(from: point.date)
    }
}

// MARK: - Small pieces

/// Green dot: the value next to it is read live (every 5 s). Static on purpose: even a short ring
/// every 5 s cost the open window ~0.1 s of CPU each time.
struct LiveDot: View {
    @Environment(\.palette) private var p
    var size: CGFloat = 7

    var body: some View {
        Circle().fill(p.safe).frame(width: size, height: size)
            .background(Circle().fill(p.safe.opacity(0.18)).frame(width: size * 2, height: size * 2))
            .accessibilityHidden(true)
    }
}

/// "● LIVE"
struct LiveBadge: View {
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 6) {
            LiveDot()
            Text("LIVE").font(Typo.mono(10.5, .semibold)).tracking(0.6).foregroundColor(p.safe)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Updated live"))
    }
}

/// The chart's newest point, ringed by the live pulse.
private struct LivePoint: View {
    @Environment(\.palette) private var p
    var body: some View {
        ZStack {
            LiveDot(size: 8)
            Circle().fill(p.accent).frame(width: 8, height: 8)
                .overlay(Circle().stroke(p.bg, lineWidth: 2))
        }
    }
}

/// A category's values over the last 14 days, on its card.
struct Sparkline: View {
    @Environment(\.palette) private var p
    var values: [Double]
    var color: Color? = nil
    var size = CGSize(width: 72, height: 22)

    var body: some View {
        Canvas { ctx, size in
            guard values.count >= 2, let lo = values.min(), let hi = values.max() else { return }
            let span = hi - lo
            var path = Path()
            for (i, v) in values.enumerated() {
                let x = size.width * CGFloat(i) / CGFloat(values.count - 1)
                let y = span == 0 ? size.height / 2 : (size.height - 2) - CGFloat((v - lo) / span) * (size.height - 4)
                i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.stroke(path, with: .color((color ?? p.accent).opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}
