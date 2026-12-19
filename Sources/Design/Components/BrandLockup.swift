import SwiftUI

/// The brand lockup (DESIGN §6): the logo mark (vector, follows the theme) followed by the `agent/sweeper` wordmark in mono 600,
/// `agent` in accent and `/` muted.
struct BrandLockup: View {
    var fontSize: CGFloat = 14
    var iconSize: CGFloat = 20
    var spacing: CGFloat = 8
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: spacing) {
            LogoMark(size: iconSize)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                Text("agent").foregroundColor(p.accent)
                Text("/").foregroundColor(p.muted)
                Text("sweeper").foregroundColor(p.text)
            }
            .font(Typo.mono(fontSize, .semibold))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Agent Sweeper")
    }
}

/// "v1.0.0" from the bundle (the version `release.sh` stamps), shown next to the lockup in the
/// sidebar and at the foot of the menu bar panel. Not localized: a version number.
enum AppVersion {
    static var short: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return (info["CFBundleShortVersionString"] as? String) ?? "?"
    }
    static var build: String? { Bundle.main.infoDictionary?["CFBundleVersion"] as? String }
    static var label: String { "v" + short }

    /// The changelog on the download site, at this version's entry.
    static var changelogURL: URL { changelogURL(for: short) }

    static func changelogURL(for version: String) -> URL {
        URL(string: "https://sweeper.chind.app/changelog#v" + version)!
    }
}

/// "v1.0.0" by the logo and in the menu: opens this version's changelog in the browser.
struct VersionLabel: View {
    var size: CGFloat = 10
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    @State private var hovering = false

    var body: some View {
        Button { openURL(AppVersion.changelogURL) } label: {
            Text(verbatim: AppVersion.label)
                .font(Typo.mono(size))
                .foregroundColor(hovering ? p.accent : p.muted)
                .underline(hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L("What's new in Agent Sweeper \(AppVersion.short)"))
        .accessibilityLabel(L("What's new in Agent Sweeper \(AppVersion.short)"))
    }
}
