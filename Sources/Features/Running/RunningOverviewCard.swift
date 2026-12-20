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
                if !model.rows.isEmpty { SafetyBadge(safety: .review, text: L("Left running")) }
                Spacer(minLength: 6)
                Button(L("Review all")) { open(model.rows.first?.page ?? .sessions) }
                    .buttonStyle(.plain).font(Typo.small).foregroundColor(p.accent).pointer()
            }
            HStack(alignment: .top, spacing: 28) {
                stat(Fmt.bytes(model.ramBytes), L("RAM held by what can be stopped"))
                stat("\(model.processes)", model.processes == 1 ? L("process") : L("processes"))
                stat(model.cpuLastHour.map { RunningCopy.cpu($0) } ?? "—", L("CPU in the last hour"))
                if model.bootedSimulators > 0 {
                    Button(action: openSimulators) {
                        stat("\(model.bootedSimulators)", model.bootedSimulators == 1 ? L("simulator booted") : L("simulators booted"))
                    }
                    .buttonStyle(.plain).pointer()
                }
                Spacer(minLength: 0)
            }
            if !model.rows.isEmpty {
                HStack(spacing: 10) {
                    Spacer()
                    Text(L("CPU 1 h")).font(Typo.monoColumn).textCase(.uppercase).foregroundColor(p.muted)
                        .frame(width: 64, alignment: .trailing)
                    Text(L("RAM")).font(Typo.monoColumn).textCase(.uppercase).foregroundColor(p.muted)
                        .frame(width: 64, alignment: .trailing)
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

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Typo.cardNumber).monospacedDigit().foregroundColor(p.text)
            Text(label).font(Typo.small).foregroundColor(p.secondary)
        }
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
            SafetyBadge(safety: row.safety).frame(width: 70)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .hoverHighlight()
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
