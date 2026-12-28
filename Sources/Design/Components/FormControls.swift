import SwiftUI

// Controls of the Settings window and onboarding (screens 5, 6, 16). Drawn with SwiftUI shapes so
// they follow the palette and render in ImageRenderer snapshots; text entry swaps to a real
// TextField outside snapshots.

/// Pill switch (34×20), accent when on. `locked` draws an always-on switch that cannot change.
struct PillToggle: View {
    @Environment(\.palette) private var p
    var isOn: Bool
    var locked: Bool = false
    var label: String
    var action: (Bool) -> Void = { _ in }

    var body: some View {
        Button { if !locked { action(!isOn) } } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? p.accentFill : p.border)
                Circle().fill(p.knob)
                    .frame(width: 16, height: 16)
                    .shadow(color: p.shadow.opacity(0.4), radius: 1, y: 1)
                    .padding(2)
            }
            .frame(width: 34, height: 20)
            .opacity(locked ? 0.6 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? L("on") : L("off"))
        .accessibilityAddTraits(.isButton)
    }
}

/// Small right-aligned number box ("7", "30") with a unit after it.
struct NumberBox: View {
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    @Environment(\.locale) private var locale
    var value: Int
    var width: CGFloat = 48
    var label: String
    var enabled: Bool = true
    /// Accepted values: a number outside is clamped, and the box shows the clamped number once
    /// editing ends (the model clamps the same way).
    var range: ClosedRange<Int> = 1...3650
    /// Passes every valid value on as it is typed, not only on Enter / leaving the field, so a click
    /// on Save (which takes no focus) sees what is in the box. Only for a draft that applies nothing
    /// before Save (the Settings page): a live auto-clean limit must not pass through "2" on the way to "20".
    var commitsWhileTyping = false
    var onCommit: (Int) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if isSnapshot {
                Text(L10n.number(value, L10n.current))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                TextField(label, text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .onAppear { text = String(value) }
                    // Changed from outside (Discard, a clamp, another window): show it, unless the
                    // box already says the same number.
                    .onChange(of: value) { v in if parsed != v { text = String(v) } }
                    .onChange(of: focused) { f in if !f { commit() } }
                    .onSubmit(commit)
                    .onChange(of: text) { t in
                        // Below the lower bound, wait: a first digit ("4" on the way to "45" with
                        // 10...120) would be raised and rewrite the text; commit() clamps it on Enter
                        // or leaving the field. Above the upper bound, clamp at once: more digits only
                        // make it bigger, and the value is saved before the popup closes.
                        guard commitsWhileTyping, focused, let v = parsed, v >= range.lowerBound else { return }
                        let c = min(v, range.upperBound)
                        if c != value { onCommit(c) }
                    }
                    // Leaving the page (sidebar, another tab, closing the window) removes the field
                    // without a focus change: keep what was typed instead of dropping it.
                    .onDisappear(perform: commit)
            }
        }
        .font(Typo.body)
        .monospacedDigit()
        .foregroundColor(enabled ? p.text : p.muted)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.panel))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.control, lineWidth: 1))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var parsed: Int? { Int(text.filter(\.isNumber)) }

    private func commit() {
        guard let v = parsed, v > 0 else { text = String(value); return }
        let c = min(max(v, range.lowerBound), range.upperBound)
        if c != v { text = String(c) }
        if c != value { onCommit(c) }
    }
}

/// Section title above a settings group ("Language & appearance").
struct SettingsSection<Content: View>: View {
    @Environment(\.palette) private var p
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typo.sans(12, .semibold)).foregroundColor(p.secondary).padding(.leading, 4)
            content
        }
    }
}

/// Rounded group with 1px rows separated by `line` rules.
struct SettingsGroup<Content: View>: View {
    @Environment(\.palette) private var p
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 1))
    }
}

/// Title of a sub-group inside a `SettingsGroup`, for rows that depend on the same main switch.
struct SettingsGroupHeader: View {
    @Environment(\.palette) private var p
    let title: String
    var dimmed: Bool
    init(_ title: String, dimmed: Bool = false) { self.title = title; self.dimmed = dimmed }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Typo.sans(12, .semibold)).foregroundColor(p.secondary)
                .opacity(dimmed ? SettingsDim.opacity : 1)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 14)
                .padding(.top, 16)
                .padding(.bottom, 8)
            Rule(color: p.line)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One row: title + optional subtitle on the left, control on the right, rule below unless last.
struct SettingsRow<Control: View>: View {
    @Environment(\.palette) private var p
    var title: String
    var subtitle: String? = nil
    var subtitleColor: Color? = nil
    var bold: Bool = false
    var last: Bool = false
    /// Dims the title only: the subtitle says why the control is locked, so it stays readable.
    var titleDimmed: Bool = false
    let control: Control

    init(_ title: String, subtitle: String? = nil, subtitleColor: Color? = nil, bold: Bool = false, last: Bool = false,
         titleDimmed: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleColor = subtitleColor
        self.bold = bold
        self.last = last
        self.titleDimmed = titleDimmed
        self.control = control()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(bold ? Typo.bodySemibold : Typo.body).foregroundColor(p.text)
                        .opacity(titleDimmed ? SettingsDim.opacity : 1)
                    if let subtitle {
                        Text(subtitle).font(Typo.small).foregroundColor(subtitleColor ?? p.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                control
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            if !last { Rule(color: p.line) }
        }
    }
}

/// Settings that do nothing while the switch they depend on is off: dimmed and locked, values kept.
enum SettingsDim {
    static let opacity: Double = 0.5
}

extension View {
    func settingsDimmed(_ off: Bool) -> some View {
        disabled(off).opacity(off ? SettingsDim.opacity : 1)
    }
}

/// Like `.plain`, without the system's own dimming when disabled (a dimmed row would fade twice).
private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Checkbox + label, the whole row clickable.
struct CheckRow: View {
    @Environment(\.palette) private var p
    var title: String
    var subtitle: String? = nil
    var subtitleColor: Color? = nil
    var isOn: Bool
    var action: (Bool) -> Void

    var body: some View {
        Button { action(!isOn) } label: {
            HStack(spacing: 12) {
                CheckGlyph(state: isOn ? .on : .off)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.body).foregroundColor(p.text)
                    if let subtitle {
                        Text(subtitle).font(Typo.small).foregroundColor(subtitleColor ?? p.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .pointer()
        .accessibilityValue(isOn ? L("checked") : L("unchecked"))
    }
}

/// Traffic lights drawn in snapshots of windows whose title bar is part of the content.
struct SnapshotTrafficLights: View {
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { i in Circle().fill(p.trafficLights[i]).frame(width: 12, height: 12) }
        }
        .accessibilityHidden(true)
    }
}
