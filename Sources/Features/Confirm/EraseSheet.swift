import SwiftUI

/// "Erase <device>?": what is lost (its apps and data), what stays (the device), the command, and the
/// checkbox that unlocks the button. Cancel is the cancel action (Esc) and looks focused; Erase never
/// has `.defaultAction`.
struct EraseSheet: View {
    @State private var model: EraseModel
    let repos: [String: RepoInfo]
    var onCancel: () -> Void
    var onConfirm: (Bool) -> Void
    @Environment(\.palette) private var p

    init(model: EraseModel, repos: [String: RepoInfo], onCancel: @escaping () -> Void, onConfirm: @escaping (Bool) -> Void) {
        _model = State(initialValue: model)
        self.repos = repos
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        let item = model.item
        SheetChrome(width: 580) {
            SheetHeader(icon: Icons.trash, iconColor: p.danger, title: model.title,
                        subtitle: L("This cannot be undone. The apps and data inside it do not go to the Trash; the device stays, empty, like new."))

            HStack(spacing: 10) {
                Image(systemName: Icons.category(.simulators)).font(.system(size: 12)).foregroundColor(p.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(Typo.bodySemibold).foregroundColor(p.text).lineLimit(1)
                    Text(subtitle(item)).font(Typo.small).foregroundColor(p.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(Fmt.bytes(item.bytes)).font(Typo.body).monospacedDigit().foregroundColor(p.text)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 4).fill(p.dangerSheetBg))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.dangerSheetBorder, lineWidth: 1))

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Will be lost")).font(Typo.sans(12, .bold)).foregroundColor(p.danger)
                    BulletList(items: model.willBeLost, dot: p.danger)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Not affected")).font(Typo.sans(12, .bold)).foregroundColor(p.safe)
                    BulletList(items: model.notAffected, dot: p.safe)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(L("Command:")).font(Typo.small).foregroundColor(p.secondary)
                Text("xcrun simctl erase \(item.id)").font(Typo.mono(11)).foregroundColor(p.text)
                    .textSelection(.enabled)
                Text(L("Skipped if the simulator is running or was used after this scan."))
                    .font(Typo.small).foregroundColor(p.secondary)
            }

            AckRow(text: model.ackText, tint: .danger, isOn: $model.acknowledged)
            HStack(spacing: 10) {
                Spacer()
                Button(L("Cancel"), action: onCancel)
                    .buttonStyle(.sweep(.secondary, focusRing: true))
                    .keyboardShortcut(.cancelAction)
                Button(L("Erase data")) { if model.canConfirm { onConfirm(model.acknowledged) } }
                    .buttonStyle(.sweep(.danger))
                    .disabled(!model.canConfirm)
                // Deliberately no .keyboardShortcut(.defaultAction): Return never erases a simulator.
            }
            .padding(.top, 4)
        }
    }

    /// "iOS 26.1 · DC1A7AE3… · demo-app"
    private func subtitle(_ item: CleanItem) -> String {
        var parts: [String] = []
        if let r = item.simulator?.runtime { parts.append(r) }
        parts.append(String(item.id.prefix(8)) + "…")
        if let repo = item.repoPath { parts.append(repos[repo]?.name ?? (repo as NSString).lastPathComponent) }
        return parts.joined(separator: " · ")
    }
}
