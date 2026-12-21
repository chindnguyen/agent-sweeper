import SwiftUI

/// The Overview card "Running now" (SPEC §15.4): RAM, processes, CPU over the last hour and booted
/// simulators; the four rows that weigh most; sleep blockers. A row opens its Running page.
struct RunningOverviewCard: View {
    let model: RunningOverview
    var open: (RunningPage) -> Void
    var openSimulators: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L("Running now")).font(Typo.groupTitle).foregroundColor(p.text)
                if model.showsLeftRunning { SafetyBadge(safety: .review, text: L("Left running")) }
                Spacer(minLength: 6)
                Button(L("Review all")) { open(model.rows.first?.page ?? .sessions) }
                    .buttonStyle(.plain).font(Typo.small).foregroundColor(p.accent).pointer()
            }
            // Summary on one row of four equal columns (five with processes, Docker and simulators), only the figures that apply, the table under it
            // (DESIGN §4).
            let stats = model.stats
            if !stats.isEmpty {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(0..<max(4, stats.count), id: \.self) { i in
                        if i < stats.count {
                            let s = stats[i]
                            switch s.kind {
                            case .simulators:
                                Button(action: openSimulators) { stat(s.value, s.label) }
                                    .buttonStyle(.plain).pointer()
                            case .stacks:
                                Button { open(.docker) } label: { stat(s.value, s.label) }
                                    .buttonStyle(.plain).pointer()
                            default:
                                stat(s.value, s.label)
                            }
                        } else {
                            Color.clear.frame(height: 1).frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.bottom, 4)
            }
            if !model.rows.isEmpty {
                HStack(spacing: 10) {
                    Spacer()
                    Text(L("CPU 1 h")).font(Typo.monoColumn).textCase(.uppercase).foregroundColor(p.muted)
                        .frame(width: 64, alignment: .trailing)
                    Text(L("RAM")).font(Typo.monoColumn).textCase(.uppercase).foregroundColor(p.muted)
                        .frame(width: 64, alignment: .trailing)
                    Text(L("Impact")).font(Typo.monoColumn).textCase(.uppercase).foregroundColor(p.muted)
                        .padding(.leading, 10)
                        .frame(width: Self.impactWidth, alignment: .leading)
                        .help(L("How much it weighs on the Mac: CPU over the last hour and RAM, from green (light) to red (heavy)"))
                    Color.clear.frame(width: 70, height: 1)
                }
                ForEach(model.rows) { row in
                    Rule(color: p.line)
                    Button { open(row.page) } label: { line(row) }
                        .buttonStyle(.plain).pointer()
                }
            } else {
                Rule(color: p.line)
                Text(L("Nothing agents left running needs a look.")).font(Typo.small).foregroundColor(p.secondary)
            }
            ForEach(model.blockers, id: \.self) { text in
                HStack(spacing: 10) {
                    Image(systemName: "power").font(.system(size: 11, weight: .semibold)).foregroundColor(p.review)
                    Text(text).font(Typo.small).foregroundColor(p.body).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 3).fill(p.panel))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .card()
        .accessibilityElement(children: .contain)
    }

    static let impactWidth: CGFloat = 92

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Typo.cardNumber).monospacedDigit().foregroundColor(p.text)
            Text(label).font(Typo.small).foregroundColor(p.secondary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ row: RunningOverview.Row) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(Typo.body).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
                Text(row.detail).font(Typo.small).foregroundColor(p.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Text(row.cpu.map { RunningCopy.cpu($0) } ?? "—").font(Typo.monoPath).monospacedDigit().foregroundColor(p.secondary)
                .frame(width: 64, alignment: .trailing)
            Text(row.bytes.map { Fmt.bytes($0) } ?? "—").font(Typo.monoPath).monospacedDigit().foregroundColor(p.secondary)
                .frame(width: 64, alignment: .trailing)
            Group {
                if let impact = row.impact {
                    ImpactMeter(impact: impact, showsTitle: true)
                } else {
                    Text("—").font(Typo.monoPath).foregroundColor(p.muted)
                }
            }
            .padding(.leading, 10)
            .frame(width: Self.impactWidth, alignment: .leading)
            SafetyBadge(safety: row.safety).frame(width: 70)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .hoverHighlight()
    }
}

/// Four bars, as many filled as the level, in its colour: green, yellow, orange, red. With
/// `showsTitle` the level's name follows in the same colour; without it, it is the tooltip.
struct ImpactMeter: View {
    let impact: RunningImpact
    var showsTitle = false
    var compact = false
    @Environment(\.palette) private var p

    static func color(_ impact: RunningImpact, _ p: Palette) -> Color {
        switch impact {
        case .light: return p.safe
        case .medium: return p.review
        case .high: return p.impactHigh
        case .heavy: return p.danger
        }
    }

    var body: some View {
        let color = Self.color(impact, p)
        HStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(1...4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(i <= impact.rawValue ? color : p.border)
                        .frame(width: compact ? 3 : 4, height: CGFloat((compact ? 4 : 5) + (i - 1) * 2))
                }
            }
            .frame(height: compact ? 10 : 11, alignment: .bottom)
            if showsTitle {
                Text(impact.title).font(Typo.small).foregroundColor(color).lineLimit(1).fixedSize()
            }
        }
        .help(L("Impact: \(impact.title)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Impact: \(impact.title)"))
    }
}

/// The menu bar line "Left running · 2.1 GB RAM · 23 processes": opens the Running pages.
struct RunningMenuLine: View {
    @Environment(\.palette) private var p
    let text: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 11, weight: .semibold))
                Text(text).font(Typo.small).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundColor(p.secondary)
            }
            .foregroundColor(p.review)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 3).fill(p.reviewBg))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
    }
}
