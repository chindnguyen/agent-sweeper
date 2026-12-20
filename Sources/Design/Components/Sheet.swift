import SwiftUI

/// Sheet chrome (DESIGN §3): surface, 4px corners, control border, 24px padding.
struct SheetChrome<Content: View>: View {
    @Environment(\.palette) private var p
    var width: CGFloat = 580
    let content: Content
    init(width: CGFloat = 580, @ViewBuilder content: () -> Content) {
        self.width = width
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(24)
            .frame(width: width, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.control, lineWidth: 1))
    }
}

/// Title + subtitle, optionally with a tinted icon tile (danger / review).
struct SheetHeader: View {
    @Environment(\.palette) private var p
    var icon: String? = nil
    var iconColor: Color? = nil
    let title: String
    let subtitle: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if let icon, let iconColor {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundColor(iconColor)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 4).fill(iconColor.opacity(0.12)))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Typo.sheetTitle).foregroundColor(p.text)
                Text(subtitle).font(Typo.body).foregroundColor(p.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Bulleted list with colored dots ("Will be lost" / "Not affected" / "This folder may contain").
struct BulletList: View {
    @Environment(\.palette) private var p
    let items: [String]
    let dot: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items, id: \.self) { s in
                HStack(alignment: .top, spacing: 8) {
                    Circle().fill(dot).frame(width: 5, height: 5).padding(.top, 6)
                    Text(s).font(Typo.small).foregroundColor(p.body).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// "I understand …" acknowledgement row. Ticking it is the only way to unlock the destructive button.
struct AckRow: View {
    @Environment(\.palette) private var p
    let text: String
    let tint: CheckTint
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 10) {
                CheckBox(state: isOn ? .on : .off, tint: tint, label: text) { isOn.toggle() }
                    .allowsHitTesting(false)
                Text(text).font(Typo.body).foregroundColor(p.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 3).fill(p.panel))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Icons

/// SF Symbols standing in for the stroke icons in the markup.
enum Icons {
    static let overview = "square.grid.2x2"
    static let settings = "gearshape"
    static let repo = "book.closed"
    static let folder = "folder"
    static let noRepo = "minus.square"
    static let shield = "checkmark.shield"
    static let trash = "trash"
    static let delete = "xmark.bin"
    static let warning = "exclamationmark.triangle"
    static let lock = "lock"
    static let power = "power"

    static func category(_ c: Category) -> String {
        switch c {
        case .simulators: return "iphone"
        case .caches: return "line.3.horizontal"
        case .sessions: return "doc.text"
        case .build: return "hammer"
        case .worktrees: return "arrow.triangle.branch"
        case .agentData: return "folder"
        case .installers: return "shippingbox"
        case .screenshots: return "camera.viewfinder"
        case .processes: return "cpu"
        }
    }
}
