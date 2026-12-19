import SwiftUI

// MARK: - Screen 15 and the gated alerts (SPEC §8)
//
// Turning on automatic cleaning (screen 15), automatic worktree / simulator cleaning, or merged
// branch deletion each go through a dialog whose confirm button stays locked until the
// "I understand …" box is ticked. Cancel is the default (`.cancelAction`, focus ring); the confirm
// button never carries `.defaultAction`, so Return cannot turn anything on.

/// Screen 15 — "Turn on automatic cleaning?"
struct AutoCleanConfirmView: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.palette) private var p

    var body: some View {
        SheetChrome(width: 520) {
            SheetHeader(icon: Icons.warning, iconColor: p.review,
                        title: L("Turn on automatic cleaning?"), subtitle: AutoCleanCopy.subtitle(model))
            HStack(alignment: .top, spacing: 12) {
                column(title: L("Deletes for good"), titleColor: p.text, fill: p.panel, dot: p.secondary,
                       items: AutoCleanCopy.willDelete(model), footer: AutoCleanCopy.rightNow(model))
                column(title: L("Never deleted automatically"), titleColor: p.safe, fill: p.infoBannerBg, dot: p.safe,
                       items: AutoCleanCopy.neverDeleted(model), footer: nil)
            }
            .fixedSize(horizontal: false, vertical: true)
            BulletList(items: [L("Each run is announced 60 seconds ahead, with a Cancel button."),
                               L("Results go to the cleaning history. Turn it off any time.")], dot: p.accent)
            if model.autoCleanLocked {
                Banner(kind: .warning, text: model.autoCleanLockReason)
            }
            AckRow(text: GatedSetting.autoClean.acknowledgement, tint: .accent,
                   isOn: Binding(get: { model.acknowledged }, set: { model.acknowledged = $0 }))
                .disabled(model.autoCleanLocked)
            GateButtons(model: model, gate: .autoClean)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private func column(title: String, titleColor: Color, fill: Color, dot: Color, items: [String], footer: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typo.sans(12, .bold)).foregroundColor(titleColor)
            BulletList(items: items, dot: dot)
            if let footer { Text(footer).font(Typo.small).foregroundColor(p.secondary) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 4).fill(fill))
    }
}

/// The smaller alert for worktrees, simulators and merged branches.
struct GatedAlertView: View {
    @ObservedObject var model: SettingsModel
    let gate: GatedSetting
    @Environment(\.palette) private var p

    var body: some View {
        SheetChrome(width: 460) {
            SheetHeader(icon: Icons.warning, iconColor: gate.isDestructive ? p.danger : p.review,
                        title: gate.title, subtitle: gate.message)
            if !gate.consequences.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("What happens")).font(Typo.sans(12, .bold)).foregroundColor(p.danger)
                    BulletList(items: gate.consequences, dot: p.danger)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 4).fill(p.dangerSheetBg))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.dangerSheetBorder, lineWidth: 1))
            }
            AckRow(text: gate.acknowledgement, tint: gate.isDestructive ? .danger : .accent,
                   isOn: Binding(get: { model.acknowledged }, set: { model.acknowledged = $0 }))
            GateButtons(model: model, gate: gate)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// Cancel (default, focus ring) + the confirm button, locked until the checkbox is ticked.
struct GateButtons: View {
    @ObservedObject var model: SettingsModel
    let gate: GatedSetting

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            Button(L("Cancel")) { model.cancelPending() }
                .buttonStyle(.sweep(.secondary, focusRing: true))
                .keyboardShortcut(.cancelAction)
            Button(gate.confirmTitle) { model.confirmPending() }
                .buttonStyle(.sweep(gate.isDestructive ? .danger : .primary))
                .disabled(!model.canConfirmPending)
                .pointer(model.canConfirmPending)
        }
    }
}

/// Hosts whichever confirmation is pending.
struct PendingGateView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if let gate = model.pending {
            if gate == .autoClean {
                AutoCleanConfirmView(model: model)
            } else {
                GatedAlertView(model: model, gate: gate)
            }
        }
    }
}

/// Text of screen 15, built from the current settings.
@MainActor
enum AutoCleanCopy {
    static func conditions(_ m: SettingsModel) -> [String] {
        var out: [String] = []
        if let f = m.freeBelowGB { out.append(L("when free space drops below \(f) GB")) }
        if let r = m.reclaimAboveGB { out.append(L("when more than \(r) GB can be cleaned")) }
        if let s = m.schedule { out.append(s.title.lowercasedFirst) }
        return out
    }

    static func subtitle(_ m: SettingsModel) -> String {
        let c = conditions(m)
        guard !c.isEmpty else {
            return L("Agent Sweeper will delete without asking each time. No condition is set yet: pick one in Settings › Automatic.")
        }
        return L("Agent Sweeper will delete without asking each time, \(c.joined(separator: L(" or ", context: "conditions"))).")
    }

    static func willDelete(_ m: SettingsModel) -> [String] {
        var out: [String] = []
        if m.isAutoCleaned(.caches) { out.append(L("Caches & downloads, except apps that are open")) }
        if m.isAutoCleaned(.build) { out.append(L("Xcode build cache")) }
        if m.isAutoCleaned(.worktrees) { out.append(L("Clean git worktrees, with their git-ignored files")) }
        if m.isAutoCleaned(.simulators) { out.append(L("Simulators whose runtime was removed")) }
        if m.settings.screenshotsAutoTrashActive { out.append(L("Old screenshots never opened again, to the Trash")) }
        out.append(L("Safe items only"))
        return out
    }

    static func neverDeleted(_ m: SettingsModel) -> [String] {
        var out: [String] = []
        switch (m.isAutoCleaned(.simulators), m.isAutoCleaned(.worktrees)) {
        case (false, false): out.append(L("Simulators, Git worktrees, unless you turn them on separately and confirm again"))
        case (true, false): out.append(L("Git worktrees, unless you turn them on separately and confirm again"))
        case (false, true): out.append(L("Simulators, unless you turn them on separately and confirm again"))
        case (true, true): out.append(L("Running simulators and worktrees with changes"))
        }
        out.append(L("Session history, agent data"))
        out.append(L("Items to review and kept"))
        return out
    }

    static func rightNow(_ m: SettingsModel) -> String? {
        m.autoCleanableBytes().map { L("Right now: \(Fmt.bytes($0))") }
    }
}

extension String {
    /// "Weekly, Sunday 02:00" → "weekly, Sunday 02:00" (used mid-sentence).
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
