import SwiftUI

/// The page summary card (DESIGN §4): three columns, "The problem" (review color), "What you get"
/// (safe color) and "What to do" (accent), split by hairlines. While a scan runs it shows
/// placeholders instead of numbers; an empty page shows only the problem column.
struct PageSummaryView: View {
    let state: PageSummaryState
    var onAction: (PageSummary.Action) -> Void = { _ in }
    @Environment(\.palette) private var p

    var body: some View {
        switch state {
        case .hidden:
            EmptyView()
        case .loading:
            card {
                column(.problem) { placeholder }
                divider
                column(.gain) { placeholder }
                divider
                column(.action) { placeholder }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Scanning this category…"))
        case .ready(let s):
            card {
                column(.problem) { texts(s.problem) }
                if let gain = s.gain {
                    divider
                    column(.gain) { texts(gain) }
                }
                if let action = s.action {
                    divider
                    column(.action) {
                        texts(action)
                        if let b = s.button {
                            Button(b.title) { onAction(b) }
                                .buttonStyle(.sweep(isPrimary(b) ? .primary : .secondary))
                                .fixedSize()
                                .padding(.top, 6)
                        }
                    }
                }
            }
        }
    }

    private enum Kind { case problem, gain, action }

    private func isPrimary(_ b: PageSummary.Action) -> Bool {
        if case .selectSafe = b { return true }
        return false
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 0) { content() }
            .fixedSize(horizontal: false, vertical: true)
            .card()
    }

    private var divider: some View {
        Rectangle().fill(p.border).frame(width: 1).frame(maxHeight: .infinity)
    }

    private func column<C: View>(_ kind: Kind, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(kind)
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }

    private func label(_ kind: Kind) -> some View {
        let (text, icon, color): (String, String, Color) = {
            switch kind {
            case .problem: return (L("The problem"), "exclamationmark.triangle", p.review)
            case .gain: return (L("What you get"), "chart.line.uptrend.xyaxis", p.safe)
            case .action: return (L("What to do"), "checkmark.circle", p.accent)
            }
        }()
        return HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
            Text(text.uppercased()).font(Typo.mono(10.5, .semibold)).tracking(0.8)
        }
        .foregroundColor(color)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func texts(_ c: PageSummary.Column) -> some View {
        Text(c.title)
            .font(Typo.sans(14, .semibold))
            .foregroundColor(p.text)
            .fixedSize(horizontal: false, vertical: true)
        if let d = c.detail {
            Text(d)
                .font(Typo.small)
                .foregroundColor(p.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(p.control).frame(maxWidth: 180).frame(height: 14)
            RoundedRectangle(cornerRadius: 3).fill(p.line).frame(height: 10)
            RoundedRectangle(cornerRadius: 3).fill(p.line).frame(maxWidth: 120).frame(height: 10)
        }
        .padding(.top, 2)
    }
}
