import SwiftUI
import AppKit

// MARK: - Pointer cursor

/// Shows the pointing-hand cursor while the mouse is over something clickable. A disabled control
/// (or `active: false`) leaves the cursor alone, so a clickable parent underneath keeps its cursor.
/// Uses continuous hover so the cursor is re-asserted on every move, which keeps nested hover
/// regions (a checkbox inside a clickable row) from leaving the arrow behind.
struct PointerCursor: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    var active: Bool
    @State private var inside = false

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    guard isEnabled, active else { return }
                    inside = true
                    NSCursor.pointingHand.set()
                case .ended:
                    if inside { NSCursor.arrow.set() }
                    inside = false
                }
            }
            .onDisappear { if inside { NSCursor.arrow.set(); inside = false } }
    }
}

/// Shows the "not allowed" cursor over a control that cannot be used (a `keep` item's checkbox).
struct NotAllowedCursor: ViewModifier {
    var active: Bool
    @State private var inside = false

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    guard active else { return }
                    inside = true
                    NSCursor.operationNotAllowed.set()
                case .ended:
                    if inside { NSCursor.arrow.set() }
                    inside = false
                }
            }
            .onDisappear { if inside { NSCursor.arrow.set(); inside = false } }
    }
}

/// Lays `Palette.hover` over a clickable row or header while the mouse is over it.
struct HoverHighlight: ViewModifier {
    @Environment(\.palette) private var p
    var active: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay(p.hover.opacity(hovering && active ? 1 : 0).allowsHitTesting(false))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.08), value: hovering)
    }
}

extension View {
    /// Hover wash for clickable rows and group headers; see `HoverHighlight`.
    func hoverHighlight(_ active: Bool = true) -> some View { modifier(HoverHighlight(active: active)) }

    /// Pointing-hand cursor on hover for clickable things; see `PointerCursor`.
    func pointer(_ active: Bool = true) -> some View { modifier(PointerCursor(active: active)) }

    /// "Not allowed" cursor on hover; see `NotAllowedCursor`.
    func notAllowedCursor(_ active: Bool = true) -> some View { modifier(NotAllowedCursor(active: active)) }
}

// Drawn controls. They are plain SwiftUI shapes (no AppKit-backed views), so they look the same in
// both themes and render in ImageRenderer snapshots.

// MARK: - Badge

/// Mono uppercase label with a tinted background (DESIGN §4 "Tier label").
struct Badge: View {
    @Environment(\.palette) private var p
    let text: String
    var fg: Color
    var bg: Color
    /// false: the text as written (a lowercase time such as "active 2h ago").
    var uppercase = true

    var body: some View {
        Text(text)
            .font(Typo.monoLabel).tracking(0.55).textCase(uppercase ? .uppercase : nil)
            .foregroundColor(fg)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(bg))
    }
}

struct SafetyBadge: View {
    @Environment(\.palette) private var p
    let safety: Safety
    /// Overrides the tier name, e.g. "22 to review", "Cursor is open".
    var text: String? = nil
    var uppercase = true

    var body: some View {
        let c = p.color(for: safety)
        Badge(text: text ?? safety.title, fg: c.fg, bg: c.bg, uppercase: uppercase)
    }
}

// MARK: - Checkbox

enum CheckState: Equatable { case off, on, mixed }

enum CheckTint { case accent, danger, review }

/// 16×16 checkbox. `disabled` draws the box of `keep` items (never selectable): a dashed `faint`
/// border with no fill, slightly faded, so it reads as a box but clearly not one you can tick. It
/// shows the "not allowed" cursor and swallows clicks.
struct CheckBox: View {
    var state: CheckState
    var disabled: Bool = false
    var tint: CheckTint = .accent
    var label: String = L("Select")
    var action: () -> Void = {}

    var body: some View {
        Button(action: { if !disabled { action() } }) { CheckGlyph(state: state, disabled: disabled, tint: tint) }
            .buttonStyle(.plain)
            .disabled(disabled)
            .pointer(!disabled)
            .notAllowedCursor(disabled)
            .accessibilityLabel(disabled ? L("Cannot be selected") : label)
            .accessibilityValue(state == .on ? L("checked") : state == .mixed ? L("mixed") : L("unchecked"))
    }
}

/// The box of a `CheckBox`, drawing only: for a row that is one button itself (`CheckRow`).
struct CheckGlyph: View {
    @Environment(\.palette) private var p
    var state: CheckState
    var disabled: Bool = false
    var tint: CheckTint = .accent

    private var fill: Color {
        switch tint {
        case .accent: return p.accentFill
        case .danger: return p.dangerFill
        case .review: return p.review
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3)
                .fill(disabled ? Color.clear : state == .off ? p.surface : fill)
            if disabled {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(p.faint, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            } else {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(state == .off ? (p.isDark ? p.faint : p.control) : fill, lineWidth: 1)
            }
            if !disabled && state == .on {
                Path { path in
                    path.move(to: CGPoint(x: 4, y: 8.2))
                    path.addLine(to: CGPoint(x: 6.8, y: 11))
                    path.addLine(to: CGPoint(x: 12, y: 5.2))
                }
                .stroke(p.onAccent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            } else if !disabled && state == .mixed {
                RoundedRectangle(cornerRadius: 1).fill(p.onAccent).frame(width: 8, height: 2)
            }
        }
        .frame(width: 16, height: 16)
        .opacity(disabled ? 0.7 : 1)
        .contentShape(Rectangle())
    }
}

// MARK: - Buttons

enum ButtonKind { case primary, danger, secondary, outline, ghost }

/// DESIGN §1: primary = accent fill + dark text; danger = #FF6B6B + dark text; secondary =
/// surface + control border; outline = surface + accent border and text (the page header's
/// Rescan). `focusRing` draws the accent ring the design puts on Cancel.
struct SweepButtonStyle: ButtonStyle {
    @Environment(\.palette) private var p
    @Environment(\.isEnabled) private var isEnabled
    var kind: ButtonKind = .secondary
    var large: Bool = false
    var focusRing: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(kind == .secondary || kind == .outline || kind == .ghost ? Typo.body : Typo.bodySemibold)
            .lineLimit(1)
            .foregroundColor(foreground)
            .padding(.horizontal, large ? 18 : (kind == .secondary || kind == .outline || kind == .ghost ? 14 : 16))
            .padding(.vertical, large ? 10 : (kind == .secondary || kind == .outline || kind == .ghost ? 6 : 7))
            .background(RoundedRectangle(cornerRadius: 3).fill(background(pressed)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(border, lineWidth: 1))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(p.accentFill, lineWidth: 2)
                    .padding(-4)
                    .opacity(focusRing ? 1 : 0)
            )
            .contentShape(Rectangle())
            .pointer(isEnabled)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return isEnabled ? p.onAccent : p.muted
        case .danger: return isEnabled ? p.onAccent : (p.isDark ? p.muted : p.onAccent.opacity(0.55))
        case .secondary: return isEnabled ? p.text : p.muted
        case .outline: return isEnabled ? p.accent : p.muted
        case .ghost: return p.accent
        }
    }

    private func background(_ pressed: Bool) -> Color {
        switch kind {
        case .primary: return isEnabled ? (pressed ? p.accentHover : p.accentFill) : p.accentFillDisabled
        case .danger: return isEnabled ? p.dangerFill.opacity(pressed ? 0.85 : 1) : p.dangerFillDisabled
        case .secondary: return pressed ? p.line : p.surface
        case .outline: return pressed ? p.accentBg : p.surface
        case .ghost: return .clear
        }
    }

    private var border: Color {
        switch kind {
        case .secondary: return p.control
        case .outline: return isEnabled ? p.accent : p.control
        default: return .clear
        }
    }
}

extension ButtonStyle where Self == SweepButtonStyle {
    static func sweep(_ kind: ButtonKind, large: Bool = false, focusRing: Bool = false) -> SweepButtonStyle {
        SweepButtonStyle(kind: kind, large: large, focusRing: focusRing)
    }
}

/// Text link in accent color (GitHub ↗, Reveal in Finder).
struct LinkButton: View {
    @Environment(\.palette) private var p
    let title: String
    var external: Bool = false
    /// Quiet links (meta lines) use the text tones and brighten on hover; the accent is for the few
    /// links that are the point of their line.
    var quiet: Bool = false
    var provider: GitProvider? = nil
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let provider { ProviderIcon(provider: provider, size: 11) }
                Text(title)
                if external { Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .bold)) }
            }
            .font(Typo.small)
            .foregroundColor(quiet ? (hover ? p.text : p.body) : p.accent)
        }
        .buttonStyle(.plain)
        .pointer()
        .onHover { hover = $0 }
    }
}

// MARK: - Segmented filter

struct FilterSegment<ID: Hashable>: Identifiable {
    var id: ID
    var title: String
    var count: Int
}

/// "Safe 0 | To review 22 | Kept 22 | All 44" (DESIGN §4 header).
struct FilterBar<ID: Hashable>: View {
    @Environment(\.palette) private var p
    let segments: [FilterSegment<ID>]
    @Binding var selection: ID

    var body: some View {
        HStack(spacing: 0) {
            ForEach(segments) { seg in
                let on = seg.id == selection
                Button { selection = seg.id } label: {
                    Text("\(seg.title) \(seg.count)")
                        .font(on ? Typo.sans(12, .semibold) : Typo.small)
                        .monospacedDigit()
                        .foregroundColor(p.text)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 3).fill(on ? p.surface : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(on ? p.accentBorder : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.line))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Filter"))
    }
}

/// A select-like button ("Repo ⌄"). Uses a real Menu in the app; a drawn look-alike in snapshots.
struct SelectMenu<ID: Hashable>: View {
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    let options: [(id: ID, title: String)]
    @Binding var selection: ID

    var body: some View {
        let title = options.first { $0.id == selection }?.title ?? ""
        let label = HStack(spacing: 6) {
            Text(title).font(Typo.small).foregroundColor(p.text)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundColor(p.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.surface))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.control, lineWidth: 1))
        .fixedSize()

        if isSnapshot {
            label
        } else {
            Menu {
                ForEach(options, id: \.id) { o in
                    Button(o.title) { selection = o.id }
                }
            } label: { label }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointer()
        }
    }
}

// MARK: - Banner

enum BannerKind { case info, warning, danger }

struct Banner: View {
    @Environment(\.palette) private var p
    let kind: BannerKind
    let text: String

    var body: some View {
        let fg: Color = kind == .info ? p.safe : (kind == .warning ? p.review : p.danger)
        let bg: Color = kind == .info ? p.infoBannerBg : (kind == .warning ? p.warnBannerBg : p.dangerSheetBg)
        let border: Color = kind == .info ? p.infoBannerBorder : (kind == .warning ? p.accentBorder : p.dangerSheetBorder)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: kind == .info ? "checkmark.circle" : "exclamationmark.circle")
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(fg)
                .padding(.top, 1)
            Text(text).font(Typo.small).foregroundColor(fg).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 4).fill(bg))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(border, lineWidth: 1))
    }
}

// MARK: - Card

struct CardBackground: ViewModifier {
    @Environment(\.palette) private var p
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 1))
    }
}

/// A result card: the plain card, or the critical (danger) box when something failed.
struct ResultCardBackground: ViewModifier {
    @Environment(\.palette) private var p
    let failed: Bool
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 4).fill(failed ? p.dangerSheetBg : p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(failed ? p.dangerSheetBorder : p.border, lineWidth: 1))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
    /// The result banner of a clean or a stop: critical when anything failed.
    func resultCard(failed: Bool) -> some View { modifier(ResultCardBackground(failed: failed)) }
}

/// " · " separator in meta lines.
struct Dot: View {
    @Environment(\.palette) private var p
    var body: some View { Text("·").font(Typo.small).foregroundColor(p.faint) }
}

/// Horizontal 1px rule.
struct Rule: View {
    var color: Color
    var body: some View { Rectangle().fill(color).frame(height: 1) }
}

/// Mono column header (uppercase, muted).
struct ColumnHeader: View {
    @Environment(\.palette) private var p
    let title: String
    var alignment: Alignment = .leading
    /// nil: not the sort column; true/false: sorted ascending/descending (arrow, accent colour).
    var sortAscending: Bool? = nil
    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(Typo.monoColumn)
                .tracking(0.65)
                .textCase(.uppercase)
                .lineLimit(1)
            if let up = sortAscending {
                Image(systemName: up ? "arrow.up" : "arrow.down").font(.system(size: 8, weight: .bold))
            }
        }
        .foregroundColor(sortAscending == nil ? p.muted : p.accent)
        .frame(maxWidth: .infinity, alignment: alignment)
    }
}

/// A clickable column header that sorts the table.
struct SortableColumnHeader: View {
    let title: String
    var alignment: Alignment = .leading
    var sortAscending: Bool?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ColumnHeader(title: title, alignment: alignment, sortAscending: sortAscending)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityLabel(title)
        .accessibilityValue(sortAscending == nil ? "" : (sortAscending! ? L("sorted ascending") : L("sorted descending")))
        .accessibilityHint(L("Sort by this column"))
    }
}
