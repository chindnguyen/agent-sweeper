import SwiftUI

/// "Shut down simulator?": who is using it, what runs on it, the command. When a tool still holds
/// it, the button stays locked until "I understand <tool> is using this simulator" is ticked.
/// Cancel is the cancel action (Esc) and looks focused; Shut down never has `.defaultAction`.
struct ShutdownSheet: View {
    @State private var model: ShutdownModel
    let repos: [String: RepoInfo]
    var onCancel: () -> Void
    var onConfirm: (Bool) -> Void
    @Environment(\.palette) private var p

    init(model: ShutdownModel, repos: [String: RepoInfo], onCancel: @escaping () -> Void, onConfirm: @escaping (Bool) -> Void) {
        _model = State(initialValue: model)
        self.repos = repos
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        let held = model.requiresAcknowledgement
        SheetChrome(width: 580) {
            SheetHeader(icon: Icons.power, iconColor: held ? p.review : p.accent, title: model.title,
                        subtitle: L("The simulator stops and its apps quit. Nothing is deleted: you can boot it again at any time."))

            VStack(spacing: 0) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Rule(color: p.line) }
                    deviceRow(item)
                }
            }
            .padding(.horizontal, 14)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(held ? p.accentBorder : p.border, lineWidth: 1))
            .background(RoundedRectangle(cornerRadius: 4).fill(held ? p.warnBannerBg : Color.clear))

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("What happens")).font(Typo.sans(12, .bold)).foregroundColor(p.review)
                    BulletList(items: whatHappens, dot: p.review)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Not affected")).font(Typo.sans(12, .bold)).foregroundColor(p.safe)
                    BulletList(items: [
                        L("Apps, data and settings installed in it"),
                        model.clients.isEmpty ? L("Other running tools: nothing is killed")
                                              : L("\(model.clients.joined(separator: ", ")) itself: nothing is killed"),
                        L("Other simulators"),
                    ], dot: p.safe)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(L("Command:")).font(Typo.small).foregroundColor(p.secondary)
                ForEach(model.items) { item in
                    Text("xcrun simctl shutdown \(item.id)").font(Typo.mono(11)).foregroundColor(p.text)
                        .textSelection(.enabled)
                }
                Text(L("A simulator that is no longer running at that moment is skipped."))
                    .font(Typo.small).foregroundColor(p.secondary)
            }

            if held {
                AckRow(text: model.ackText, tint: .review, isOn: $model.acknowledged)
            }
            HStack(spacing: 10) {
                Spacer()
                Button(L("Cancel"), action: onCancel)
                    .buttonStyle(.sweep(.secondary, focusRing: true))
                    .keyboardShortcut(.cancelAction)
                Button(model.confirmTitle) { if model.canConfirm { onConfirm(model.acknowledged) } }
                    .buttonStyle(.sweep(.primary))
                    .disabled(!model.canConfirm)
                // Deliberately no .keyboardShortcut(.defaultAction): Return never shuts a simulator down.
            }
            .padding(.top, 4)
        }
    }

    private var whatHappens: [String] {
        var out: [String] = []
        let apps = model.apps
        out.append(apps.isEmpty ? L("Apps running in it quit") : L("\(apps.joined(separator: ", ")) quits; unsaved state in it is lost"))
        if !model.clients.isEmpty {
            out.append(L("\(model.clients.joined(separator: ", ")) loses the simulator: a test or preview in progress fails"))
        }
        out.append(L("Frees the memory and CPU it uses"))
        return out
    }

    private func deviceRow(_ item: CleanItem) -> some View {
        let u = item.simulator ?? SimulatorUsage(booted: true)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: Icons.category(.simulators)).font(.system(size: 12)).foregroundColor(p.secondary)
                Text(item.title).font(Typo.bodySemibold).foregroundColor(p.text).lineLimit(1)
                Text(String(item.id.prefix(8)) + "…").font(Typo.mono(11)).foregroundColor(p.secondary)
                Spacer(minLength: 0)
            }
            usageLine(L("Used by"), u.clients.isEmpty ? L("no tool is holding it") : SimulatorUsageCopy.clients(u),
                      strong: !u.clients.isEmpty)
            usageLine(L("Running apps"), u.apps.isEmpty ? L("none") : appsText(u), strong: false)
        }
        .padding(.vertical, 10)
    }

    private func appsText(_ u: SimulatorUsage) -> String {
        SimulatorUsageCopy.unique(u.apps.map { a in
            if let r = a.repoPath { return "\(a.name) (\(repos[r]?.name ?? (r as NSString).lastPathComponent))" }
            return a.name
        }).joined(separator: ", ")
    }

    private func usageLine(_ label: String, _ value: String, strong: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(Typo.small).foregroundColor(p.secondary).frame(width: 110, alignment: .leading)
            Text(value).font(strong ? Typo.sans(12, .semibold) : Typo.small)
                .foregroundColor(strong ? p.review : p.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
