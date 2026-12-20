import SwiftUI

/// "Stop N processes?" / "Stop N containers?" / "Force stop N processes?" (SPEC §15.4, §8). Cancel is
/// the cancel action (Esc); no button carries `.defaultAction`, so Return never stops anything.
struct StopSheet: View {
    @State private var model: StopModel
    /// Every row of the last read: a session's children are named under it.
    let all: [CleanItem]
    var onCancel: () -> Void
    var onConfirm: (Set<StopAcknowledgement>) -> Void
    @Environment(\.palette) private var p

    init(model: StopModel, all: [CleanItem], onCancel: @escaping () -> Void,
         onConfirm: @escaping (Set<StopAcknowledgement>) -> Void) {
        _model = State(initialValue: model)
        self.all = all
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        SheetChrome(width: 560) {
            SheetHeader(title: model.title, subtitle: model.subtitle)
            if model.force {
                box(L("What happens"), tint: .danger) {
                    line(StopModel.Line(id: "kill", text: L("The process ends without saving; unsaved work in it is lost"), mono: nil, amount: ""))
                }
            }
            box(L("What stops"), tint: .neutral) {
                ForEach(model.lines(all: all)) { line($0) }
            }
            let ports = model.ports(all: all)
            if !ports.isEmpty, !model.force {
                box(L("Ports freed"), tint: .neutral) { ForEach(ports) { line($0) } }
            }
            if !model.force {
                box(L("Not affected"), tint: .safe) {
                    line(StopModel.Line(id: "kept", text: model.notAffected, mono: nil, amount: ""))
                }
            }
            ForEach(Array(model.required).sorted { model.ackText($0) < model.ackText($1) }, id: \.self) { ack in
                AckRow(text: model.ackText(ack), tint: model.force ? .danger : .accent,
                       isOn: Binding(get: { model.isOn(ack) }, set: { model.set(ack, $0) }))
            }
            HStack(spacing: 10) {
                Spacer()
                Button(L("Cancel"), action: onCancel)
                    .buttonStyle(.sweep(.secondary, focusRing: true))
                    .keyboardShortcut(.cancelAction)
                Button(model.confirmTitle) { if model.canConfirm { onConfirm(model.acknowledged) } }
                    .buttonStyle(.sweep(model.force ? .danger : .primary))
                    .disabled(!model.canConfirm)
            }
            .padding(.top, 4)
        }
    }

    private enum Tint { case neutral, safe, danger }

    private func box<C: View>(_ title: String, tint: Tint, @ViewBuilder _ content: () -> C) -> some View {
        let fg: Color = tint == .safe ? p.safe : (tint == .danger ? p.danger : p.text)
        let bg: Color = tint == .safe ? p.safeBg : (tint == .danger ? p.dangerSheetBg : p.panel)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).monoLabel().foregroundColor(p.muted).padding(.bottom, 2)
            content()
        }
        .foregroundColor(fg)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4).fill(bg))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 1))
    }

    private func line(_ l: StopModel.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            (Text(l.indent ? "   ↳ " : "")
             + Text(l.mono.map { $0 + " · " } ?? "").font(Typo.mono(11.5))
             + Text(l.text))
                .font(Typo.small)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !l.amount.isEmpty {
                Text(l.amount).font(Typo.small).monospacedDigit().foregroundColor(p.secondary).fixedSize()
            }
        }
        .padding(.vertical, 2)
    }
}
