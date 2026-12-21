import SwiftUI

// Growth watching in the UI (SPEC §9.2, artboard Growth): the overview card, the row label, the
// detail panel section and the menu bar line. Read only: nothing here cleans anything.

extension GrowthCopy {
    /// Badge on a Fast growth row whose item is no longer on disk.
    static func goneLabel(_ s: SweeperStore.GoneStatus) -> String {
        switch s {
        case .trashed: return L("In Trash")
        case .cleaned: return L("Cleaned")
        case .gone: return L("Gone")
        }
    }

    static func goneHelp(_ s: SweeperStore.GoneStatus) -> String {
        switch s {
        case .trashed: return L("Moved to the Trash by Agent Sweeper.")
        case .cleaned: return L("Cleaned by Agent Sweeper.")
        case .gone: return L("No longer on disk: removed outside Agent Sweeper.")
        }
    }

    /// "External lost 12.3 GB in an hour · mostly worktree clever-gould" (overview card footer).
    static func dropLine(_ f: GrowthFinding) -> String {
        let span = f.window <= 3600 ? L("in an hour") : L("in 24 hours")
        var s = L("\(f.title) lost \(Fmt.bytes(f.delta)) \(span)")
        if let c = f.causes.first { s += " · " + L("mostly \(name(c))") }
        return s
    }

    /// The menu bar line: one finding, or "3 items grew fast · most +8.7 GB clever-gould".
    static func menuLine(_ unseen: [GrowthFinding]) -> String? {
        let items = unseen.filter { $0.kind != .driveDrop }.sorted { $0.delta > $1.delta }
        if let d = unseen.first(where: { $0.kind == .driveDrop }), items.isEmpty { return dropLine(d) }
        guard let top = items.first else { return nil }
        if items.count == 1 {
            if top.kind == .bigFile, let f = top.bigFile {
                return L("New \(Fmt.bytes(f.bytes)) file in \(top.title)")
            }
            return "+\(Fmt.bytes(top.delta)) " + name(top).lowercasedFirst
        }
        return L("\(items.count) items grew fast · most +\(Fmt.bytes(top.delta)) \(top.title)")
    }
}

/// Overview: what grew most in the last 7 days (artboard Growth, panel A).
struct GrowthCard: View {
    @ObservedObject var store: SweeperStore
    @Environment(\.palette) private var p

    var body: some View {
        let g = store.growth
        let rows = Array(g.growers.prefix(4))
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L("Fast growth")).font(Typo.groupTitle).foregroundColor(p.text)
                Text(L("Last 7 days")).font(Typo.small).foregroundColor(p.secondary)
                Spacer()
            }
            .padding(.vertical, 10)
            if rows.isEmpty {
                Rule(color: p.line)
                Text(g.hasTrend ? L("Nothing grew much in the last 7 days.") : L("Needs more data to show a trend."))
                    .font(Typo.body).foregroundColor(p.secondary)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            }
            ForEach(rows) { f in
                Rule(color: p.line)
                row(f, flagged: g.recent.contains { $0.itemID == f.itemID && $0.kind != .bigFile })
            }
            if let d = g.drop {
                Rule(color: p.line)
                Text(GrowthCopy.dropLine(d))
                    .font(Typo.small).foregroundColor(p.review)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    private func row(_ f: GrowthFinding, flagged: Bool) -> some View {
        let points = f.itemID.map { store.growthHistory($0).points } ?? []
        let weekAgo = store.now().addingTimeInterval(-7 * GrowthDetector.day)
        let series = points.filter { $0.t >= weekAgo }.map { Double($0.b) }
        // Cleaned or removed since it grew: still listed (it was growth), but there is nothing to open.
        let gone = f.itemID.flatMap { id in f.category.flatMap { store.goneStatus(itemID: id, category: $0) } }
        return Button { store.openGrowth(itemID: f.itemID, category: f.category) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(f.title).font(Typo.body).foregroundColor(gone == nil ? p.text : p.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        if let gone { Badge(text: GrowthCopy.goneLabel(gone), fg: p.secondary, bg: p.control) }
                    }
                    Text(subtitle(f)).font(Typo.small).foregroundColor(p.secondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                GrowthPill(text: "+" + Fmt.bytes(f.delta), flagged: flagged && gone == nil)
                Sparkline(values: series, color: flagged && gone == nil ? p.review : p.secondary, size: CGSize(width: 64, height: 22))
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(gone != nil)
        .pointer(gone == nil)
        .help(gone.map(GrowthCopy.goneHelp) ?? "")
        .accessibilityLabel(gone.map { "\(f.title), +\(Fmt.bytes(f.delta)), \(GrowthCopy.goneLabel($0))" }
                            ?? "\(f.title), +\(Fmt.bytes(f.delta))")
    }

    /// "Git worktree · demo-app · build/ 7.1 GB".
    private func subtitle(_ f: GrowthFinding) -> String {
        var parts: [String] = []
        if let c = f.category { parts.append(CategoryCopy.title(c)) }
        if let c = f.category, let id = f.itemID,
           let repo = store.scan(c).items.first(where: { $0.id == id })?.repoPath {
            parts.append((repo as NSString).lastPathComponent)
        }
        if let child = f.topChild ?? f.itemID.flatMap({ store.growthHistory($0).profile?.children.first }) {
            parts.append("\(child.name)/ \(Fmt.bytes(child.bytes))")
        }
        return parts.joined(separator: " · ")
    }
}

/// "+8.7 GB": `review` on its tint when a rule fired, otherwise quiet.
struct GrowthPill: View {
    @Environment(\.palette) private var p
    let text: String
    var flagged: Bool

    var body: some View {
        Text(text)
            .font(Typo.sans(12, .semibold)).monospacedDigit()
            .foregroundColor(flagged ? p.review : p.body)
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(flagged ? p.reviewBg : p.control))
            .fixedSize()
    }
}

/// Detail panel section (artboard Growth, panel D): size over 30 days, the largest subfolders and
/// the files over the big-file limit. Only "Show in Finder" for a file; cleaning goes through the item.
struct GrowthDetailSection: View {
    @Environment(\.palette) private var p
    let points: [SizePoint]
    let profile: ItemProfile?
    var now: Date = Date()
    var onReveal: (String) -> Void

    var body: some View {
        let monthAgo = now.addingTimeInterval(-30 * GrowthDetector.day)
        let series = points.filter { $0.t >= monthAgo }.map { Double($0.b) }
        let children = Array((profile?.children ?? []).prefix(3))
        let files = profile?.bigFiles ?? []
        if series.count >= 2 || !children.isEmpty || !files.isEmpty {
            HStack(alignment: .top, spacing: 28) {
                if series.count >= 2 {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Size · 30 days")).monoLabel(0.85).foregroundColor(p.muted)
                        Sparkline(values: series, color: p.accent, size: CGSize(width: 220, height: 56))
                    }
                }
                if !children.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Largest subfolders")).monoLabel(0.85).foregroundColor(p.muted)
                        ForEach(children, id: \.name) { c in
                            HStack(spacing: 12) {
                                Text(c.name + "/").font(Typo.mono(11.5)).foregroundColor(p.body).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(Fmt.bytes(c.bytes)).font(Typo.small).monospacedDigit().foregroundColor(p.text)
                            }
                            .frame(maxWidth: 240)
                        }
                    }
                }
                if !files.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Big files")).monoLabel(0.85).foregroundColor(p.muted)
                        ForEach(files, id: \.path) { f in
                            HStack(spacing: 10) {
                                Text(f.path).font(Typo.mono(11)).foregroundColor(p.body)
                                    .lineLimit(1).truncationMode(.head)
                                    .help(f.path)
                                Text(Fmt.bytes(f.bytes)).font(Typo.small).monospacedDigit().foregroundColor(p.text).fixedSize()
                                Button(L("Show in Finder")) { onReveal(f.path) }
                                    .buttonStyle(.sweep(.ghost))
                                    .fixedSize()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// Menu bar: one line under the hero while a finding is unseen (artboard Growth, panel B).
struct GrowthMenuLine: View {
    @Environment(\.palette) private var p
    let text: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 11, weight: .semibold))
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
