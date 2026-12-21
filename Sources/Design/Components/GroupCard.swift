import SwiftUI

/// Meta line item of a group header: plain text, a mono path, or a link.
enum MetaPart: Hashable {
    case text(String)
    case path(String)
    case link(String, external: Bool, id: String)
    /// The repo's remote: provider mark + repo name; the full remote is the tooltip.
    case remote(String, id: String)
}

/// Group card (DESIGN §4): chevron, group checkbox, icon, title + branch chip, meta line, amount and
/// badge on the right; the table goes in `content` and is hidden when collapsed.
struct GroupCard<Content: View>: View {
    @Environment(\.palette) private var p
    var icon: String
    var iconMuted: Bool
    var title: String
    var chip: String?
    /// Why the group is kept as a whole ("Claude is open"), drawn as a tag next to the title.
    var status: String? = nil
    /// false: the status as written, e.g. a compact lowercase time ("active 2h ago").
    var statusUppercase = true
    var meta: [MetaPart]
    var amount: String
    var badge: (Safety, String)
    var check: CheckState
    var checkDisabled: Bool
    var collapsed: Bool
    var onToggleCollapse: () -> Void
    var onToggleCheck: () -> Void
    var onLink: (String) -> Void = { _ in }
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            header
            if !collapsed {
                Rule(color: p.border)
                content()
            }
        }
        .card()
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    /// The group checkbox sits in the same 40pt leading column as the row checkboxes, so the
    /// "select all" box lines up with the boxes below it. The disclosure chevron moves to the
    /// trailing edge, and a click anywhere else on the header (outside its buttons and links)
    /// expands or collapses the group.
    private var header: some View {
        HStack(spacing: 0) {
            CheckBox(state: check, disabled: checkDisabled, label: L("Select group"), action: onToggleCheck)
                .frame(width: ColumnsLayout.leadingWidth)

            Image(systemName: icon)
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(iconMuted ? p.secondary : p.accent)
                .frame(width: ColumnsLayout.iconWidth)
                .padding(.trailing, ColumnsLayout.iconGap)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title).font(Typo.groupTitle).foregroundColor(p.text).lineLimit(1)
                    if let chip, !chip.isEmpty {
                        Text(chip)
                            .font(Typo.mono(11))
                            .foregroundColor(p.body)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 3).fill(p.control))
                    }
                    if let status { SafetyBadge(safety: .keep, text: status, uppercase: statusUppercase).fixedSize() }
                }
                if !meta.isEmpty { metaLine }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Text(amount).font(Typo.small).monospacedDigit().foregroundColor(p.secondary).lineLimit(1)
                SafetyBadge(safety: badge.0, text: badge.1)
            }
            .fixedSize()
            .padding(.leading, 10)

            Button(action: onToggleCollapse) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(p.secondary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            .padding(.leading, 8)
            .accessibilityLabel(collapsed ? L("Expand") : L("Collapse"))
        }
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .hoverHighlight()
        .onTapGesture(perform: onToggleCollapse)
        .pointer()
    }

    private var metaLine: some View {
        HStack(spacing: 4) {
            ForEach(Array(meta.enumerated()), id: \.offset) { i, part in
                if i > 0 { Dot() }
                switch part {
                case .text(let s):
                    Text(s).font(Typo.small).foregroundColor(p.secondary).lineLimit(1)
                case .path(let s):
                    Text(s).font(Typo.monoPath).foregroundColor(p.secondary).lineLimit(1).truncationMode(.middle)
                case .link(let s, let external, let id):
                    LinkButton(title: s, external: external, quiet: true) { onLink(id) }
                        .fixedSize()
                case .remote(let r, let id):
                    LinkButton(title: GitProvider.repoName(r), external: true, quiet: true, provider: GitProvider(remote: r)) { onLink(id) }
                        .fixedSize()
                        .help(r)
                        .accessibilityLabel("\(GitProvider(remote: r).name) \(r)")
                }
            }
        }
        .lineLimit(1)
    }
}

// MARK: - Page chrome

/// 52pt header: title + one-line subtitle (ellipsis), trailing controls. Never wraps.
/// Opens Settings; set once on the main window so every page header shows the gear (nil in snapshots).
private struct OpenSettingsActionKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
extension EnvironmentValues {
    var openSettingsAction: (() -> Void)? {
        get { self[OpenSettingsActionKey.self] }
        set { self[OpenSettingsActionKey.self] = newValue }
    }
}

struct PageHeader<Trailing: View>: View {
    @Environment(\.palette) private var p
    @Environment(\.openSettingsAction) private var openSettings
    let title: String
    let subtitle: String
    /// Share of the running scan that is done; nil when no scan is running. Shows a spinner by the
    /// subtitle (drawn in the accent colour) and a progress bar along the header's bottom edge.
    var progress: Double? = nil
    /// Tint for the subtitle when no scan runs (e.g. `review` when the last scan is getting old).
    var subtitleColor: Color? = nil
    /// Tooltip of the subtitle: the longer description a narrow header has no room for.
    var subtitleHelp: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.pageTitle).foregroundColor(p.text).lineLimit(1)
                HStack(spacing: 6) {
                    if progress != nil { Spinner(size: 10) }
                    Text(subtitle).font(progress != nil ? Typo.sans(11.5, .medium) : Typo.caption)
                        .foregroundColor(progress != nil ? p.accent : (subtitleColor ?? p.secondary))
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            // Anywhere on the title and subtitle: the full line and its description.
            .help([subtitle, subtitleHelp].compactMap { $0 }.joined(separator: "\n"))
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(-1)
            trailing()
            // Settings is reachable from every page (DESIGN §4), always the last control on the right.
            if let openSettings {
                Button(action: openSettings) {
                    Image(systemName: Icons.settings).font(.system(size: 13))
                }
                .buttonStyle(SweepButtonStyle(kind: .secondary))
                .help(L("Settings"))
                .accessibilityLabel(L("Settings"))
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: contentMaxWidth)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(p.surface)
        .overlay(alignment: .bottom) {
            if let progress { ScanProgressBar(fraction: progress) } else { Rule(color: p.border) }
        }
    }
}

/// 60pt footer bar.
struct PageFooter<Content: View>: View {
    @Environment(\.palette) private var p
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, 24)
            .frame(height: 60)
            .background(p.surface)
            .overlay(alignment: .top) { Rule(color: p.border) }
    }
}

/// Width cap of the content column, so tables, the selection count and the action buttons stay
/// close together in a wide or full-screen window.
let contentMaxWidth: CGFloat = 1200

/// Scrolls in the app; in snapshots it lays the content out from the top and clips, because
/// ImageRenderer does not draw NSScrollView content. The column is capped at `contentMaxWidth`.
struct PageScroll<Content: View>: View {
    @Environment(\.isSnapshot) private var isSnapshot
    var padding: EdgeInsets
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content

    private var column: some View {
        VStack(alignment: .leading, spacing: spacing) { content() }
            .padding(padding)
            .frame(maxWidth: contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    var body: some View {
        if isSnapshot {
            // Color.clear takes exactly the offered space; the content hangs from its top edge at
            // its ideal height and is clipped, so it can never push the header away.
            Color.clear
                .overlay(alignment: .top) { column.fixedSize(horizontal: false, vertical: true) }
                .clipped()
        } else {
            ScrollView { column }
        }
    }
}

// MARK: - Action bar that follows the content

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Selection bar chrome: a card as wide as the content column, with a shadow while it floats.
struct ActionBar<Content: View>: View {
    @Environment(\.palette) private var p
    var floating: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(floating ? p.control : p.border, lineWidth: 1))
            .shadow(color: floating ? p.shadow.opacity(0.5) : .clear, radius: 14, y: 6)
    }
}

/// A scrolling page whose action bar sits right under the content when it is short, and stays
/// pinned to the bottom of the viewport (floating over the content, which gets matching bottom
/// padding) when the content is taller than the window. Replaces a window-wide footer, which left
/// the buttons far from short content and far from the selection count in full screen.
struct ActionScroll<Content: View, Bar: View>: View {
    @Environment(\.isSnapshot) private var isSnapshot
    var padding: EdgeInsets
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content
    @ViewBuilder var bar: () -> Bar

    @State private var contentHeight: CGFloat = 0
    @State private var barHeight: CGFloat = 56

    private var column: some View {
        VStack(alignment: .leading, spacing: spacing) { content() }
            .padding(.top, padding.top)
            .padding(.horizontal, padding.leading)
            .frame(maxWidth: contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    private func barView(floating: Bool) -> some View {
        ActionBar(floating: floating, content: bar)
            .padding(.horizontal, padding.leading)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
    }

    var body: some View {
        if isSnapshot {
            StickyBarLayout(gap: spacing, bottomInset: padding.bottom) {
                column
                barView(floating: false)
            }
            .clipped()
        } else {
            GeometryReader { geo in
                let inlineY = contentHeight + spacing
                let pinnedY = geo.size.height - barHeight - padding.bottom
                let floating = inlineY > pinnedY
                ZStack(alignment: .top) {
                    ScrollView {
                        column
                            .background(GeometryReader { Color.clear.preference(key: HeightKey.self, value: $0.size.height) })
                            .padding(.bottom, spacing + barHeight + padding.bottom)
                    }
                    .onPreferenceChange(HeightKey.self) { contentHeight = $0 }
                    barView(floating: floating)
                        .background(GeometryReader { g in Color.clear.onAppear { barHeight = g.size.height }
                            .onChange(of: g.size.height) { barHeight = $0 } })
                        .offset(y: max(0, min(inlineY, pinnedY)))
                }
            }
        }
    }
}

/// Snapshot version of `ActionScroll`'s placement: content from the top at its ideal height, the
/// bar right under it, or pinned to the bottom when the content does not fit.
struct StickyBarLayout: Layout {
    var gap: CGFloat
    var bottomInset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let w = ProposedViewSize(width: bounds.width, height: nil)
        let contentH = subviews[0].sizeThatFits(w).height
        let barH = subviews[1].sizeThatFits(w).height
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: w)
        let y = min(contentH + gap, bounds.height - barH - bottomInset)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + max(0, y)), anchor: .topLeading, proposal: w)
    }
}

// MARK: - Table columns

/// Lays out a table row: a fixed-width leading cell (the checkbox), then cells sharing the rest of
/// the width by `fractions` (the markup's `<th style="width:%">`). Rows are as tall as their tallest cell.
struct ColumnsLayout: Layout {
    /// Width of the checkbox column, shared by table rows and the group header.
    static let leadingWidth: CGFloat = 40
    /// Width of the header's icon and the gap after it.
    static let iconWidth: CGFloat = 18
    static let iconGap: CGFloat = 10
    /// Rows sit one level in: their checkbox is centred under the group icon and their name starts
    /// where the group title starts (checkbox column + icon + gap).
    static let rowLeading: CGFloat = leadingWidth + iconWidth + iconGap
    var leading: CGFloat = ColumnsLayout.leadingWidth
    var fractions: [CGFloat]

    private func widths(_ total: CGFloat, count: Int) -> [CGFloat] {
        let rest = max(0, total - leading)
        let fr = (0..<max(0, count - 1)).map { $0 < fractions.count ? fractions[$0] : 0.1 }
        let sum = max(0.0001, fr.reduce(0, +))
        return [leading] + fr.map { rest * $0 / sum }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 900
        let w = widths(total, count: subviews.count)
        let h = subviews.indices.map { subviews[$0].sizeThatFits(ProposedViewSize(width: w[$0], height: nil)).height }.max() ?? 0
        return CGSize(width: total, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = widths(bounds.width, count: subviews.count)
        var x = bounds.minX
        for i in subviews.indices {
            subviews[i].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: w[i], height: bounds.height))
            x += w[i]
        }
    }
}

/// The row right above a page's group cards: the filter segments on the left, "Group by" and its
/// menu on the right (DESIGN §4). It acts on the list below it, so it lives with it, not in the header.
struct ListToolbar<Filter: View, GroupBy: View>: View {
    @Environment(\.palette) private var p
    /// True when every group shown is open; nil hides Expand all / Collapse all (no groups).
    var allExpanded: Bool?
    var onToggleAll: () -> Void = {}
    @ViewBuilder var filter: () -> Filter
    @ViewBuilder var groupBy: () -> GroupBy

    var body: some View {
        HStack(spacing: 12) {
            filter()
            Spacer(minLength: 12)
            if let all = allExpanded {
                Button(action: onToggleAll) {
                    HStack(spacing: 5) {
                        Image(systemName: all ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
                        Text(all ? L("Collapse all") : L("Expand all")).font(Typo.small)
                    }
                    .foregroundColor(p.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            HStack(spacing: 6) {
                Text(L("Group by")).font(Typo.small).foregroundColor(p.secondary).fixedSize()
                groupBy()
            }
        }
        .padding(.top, 4)
    }
}
