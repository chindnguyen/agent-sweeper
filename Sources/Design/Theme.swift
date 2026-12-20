import SwiftUI
import AppKit

// MARK: - Color tokens (docs/DESIGN.md §1)
//
// Every color the UI draws comes from a `Palette`. Views read the active one with
// `@Environment(\.palette)`; never use system colors or hex literals in a view.

struct Palette: Equatable {
    var isDark: Bool

    var outer: Color
    var bg: Color
    var panel: Color
    /// Sidebar fill. The markup paints the sidebar with the `line` value (#161922) rather than `panel`.
    var sidebar: Color
    var surface: Color
    var line: Color
    var border: Color
    var control: Color
    /// Separators between meta items, the "in use" part of the disk bar (Onboarding palette `faint`).
    var faint: Color

    var text: Color
    var body: Color
    var secondary: Color
    var muted: Color

    /// Accent for text, borders, icons, checkmarks' box in light mode.
    var accent: Color
    /// Fill of the primary button and of the selected sidebar item (always #F5A524).
    var accentFill: Color
    var accentHover: Color
    var accentBg: Color
    var accentBorder: Color
    /// Text drawn on `accentFill` / `dangerFill` (#0B0C10 in both themes).
    var onAccent: Color

    var safe: Color
    var safeBg: Color
    var review: Color
    var reviewBg: Color
    var keep: Color
    var keepBg: Color

    var danger: Color
    var dangerFill: Color
    var dangerFillDisabled: Color
    var dangerSheetBg: Color
    var dangerSheetBorder: Color
    var dangerSheetLine: Color

    /// Warning banner (review-tinted).
    var warnBannerBg: Color
    /// Info banner (safe-tinted).
    var infoBannerBg: Color
    var infoBannerBorder: Color
    /// Disabled primary button (sheet with an unticked gate).
    var accentFillDisabled: Color
    /// Dim behind a sheet.
    var scrim: Color
    var shadow: Color
    /// Knob of the pill switch (Settings).
    var knob: Color = Color(hex: 0xE4E2DA)
    /// Window traffic lights, drawn only in snapshots of windows that draw their own title bar.
    var trafficLights: [Color] = [Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)]
    /// Wash laid over a row or group header under the mouse (on top of its own fill, so it also
    /// shows on selected rows).
    var hover: Color
    /// Background of the selected sidebar item: a soft accent tint, never a solid fill (DESIGN §1).
    var accentSoft: Color = Color(hex: 0x352D22)
    /// One color per category in charts (the hero's stacked bar and its legend). They avoid
    /// yellow, green and red so they are never read as the accent, safe or danger.
    var catSimulators: Color = Color(hex: 0xA78BFA)
    var catCaches: Color = Color(hex: 0x3CC6B8)
    var catSessions: Color = Color(hex: 0xF47CC0)
    var catBuild: Color = Color(hex: 0x5B9CF6)
    var catWorktrees: Color = Color(hex: 0xC3D46A)
    var catAgentData: Color = Color(hex: 0x94A3B8)

    static let dark = Palette(
        isDark: true,
        outer: Color(hex: 0x05060A), bg: Color(hex: 0x0B0C10), panel: Color(hex: 0x0E1016),
        sidebar: Color(hex: 0x161922), surface: Color(hex: 0x101218), line: Color(hex: 0x161922),
        border: Color(hex: 0x1E212B), control: Color(hex: 0x2A2E3A), faint: Color(hex: 0x4A4F5C),
        text: Color(hex: 0xE4E2DA), body: Color(hex: 0xC9C7BE), secondary: Color(hex: 0x9A9890), muted: Color(hex: 0x85837B),
        accent: Color(hex: 0xF5A524), accentFill: Color(hex: 0xF5A524), accentHover: Color(hex: 0xFFC765),
        accentBg: Color(hex: 0x17140C), accentBorder: Color(hex: 0x3A3320), onAccent: Color(hex: 0x0B0C10),
        safe: Color(hex: 0x7BD88F), safeBg: Color(hex: 0x0F1F14),
        review: Color(hex: 0xE6C84F), reviewBg: Color(hex: 0x1F1B0C),
        keep: Color(hex: 0x9A9890), keepBg: Color(hex: 0x161922),
        danger: Color(hex: 0xFF6B6B), dangerFill: Color(hex: 0xFF6B6B), dangerFillDisabled: Color(hex: 0x3A2326),
        dangerSheetBg: Color(hex: 0x140D0E), dangerSheetBorder: Color(hex: 0x4A2326), dangerSheetLine: Color(hex: 0x2A1C1E),
        warnBannerBg: Color(hex: 0x17150C), infoBannerBg: Color(hex: 0x0D1710), infoBannerBorder: Color(hex: 0x1E3324),
        accentFillDisabled: Color(hex: 0x2A2618),
        scrim: Color(hex: 0x000000, alpha: 0.6), shadow: Color(hex: 0x000000, alpha: 0.6),
        hover: Color(hex: 0xFFFFFF, alpha: 0.04))

    static let light = Palette(
        isDark: false,
        outer: Color(hex: 0xE9E6DE), bg: Color(hex: 0xF7F6F2), panel: Color(hex: 0xF0EEE8),
        sidebar: Color(hex: 0xF0EEE8), surface: Color(hex: 0xFFFFFF), line: Color(hex: 0xECEAE3),
        border: Color(hex: 0xE2DFD6), control: Color(hex: 0xD3CFC4), faint: Color(hex: 0xB5B1A6),
        text: Color(hex: 0x1C1B18), body: Color(hex: 0x3D3B35), secondary: Color(hex: 0x6B6960), muted: Color(hex: 0x75736A),
        accent: Color(hex: 0xA25E00), accentFill: Color(hex: 0xF5A524), accentHover: Color(hex: 0x7A4700),
        accentBg: Color(hex: 0xFDF1DC), accentBorder: Color(hex: 0xEBC98A), onAccent: Color(hex: 0x0B0C10),
        safe: Color(hex: 0x2E7D46), safeBg: Color(hex: 0xE5F2E8),
        review: Color(hex: 0x8A5A00), reviewBg: Color(hex: 0xFBF0D6),
        keep: Color(hex: 0x6B6960), keepBg: Color(hex: 0xECEAE3),
        danger: Color(hex: 0xC9372C), dangerFill: Color(hex: 0xFF6B6B), dangerFillDisabled: Color(hex: 0xF1D3D0),
        dangerSheetBg: Color(hex: 0xFCF1F0), dangerSheetBorder: Color(hex: 0xEDBDB8), dangerSheetLine: Color(hex: 0xF3DAD7),
        warnBannerBg: Color(hex: 0xFDF6E3), infoBannerBg: Color(hex: 0xEEF6F0), infoBannerBorder: Color(hex: 0xC7E1CE),
        accentFillDisabled: Color(hex: 0xEFE6D4),
        scrim: Color(hex: 0x1C1B18, alpha: 0.35), shadow: Color(hex: 0x000000, alpha: 0.18),
        knob: Color(hex: 0xFFFFFF),
        hover: Color(hex: 0x1C1B18, alpha: 0.04),
        accentSoft: Color(hex: 0xF1E1C5),
        catSimulators: Color(hex: 0x6D4FD6), catCaches: Color(hex: 0x14897D), catSessions: Color(hex: 0xC2458C),
        catBuild: Color(hex: 0x2F6FD6), catWorktrees: Color(hex: 0x6E7D12), catAgentData: Color(hex: 0x5E6B7E))

    /// A category's chart color. The user's files never appear in the hero's bar; they get the
    /// neutral one.
    func color(for category: Category) -> Color {
        switch category {
        case .simulators: return catSimulators
        case .caches: return catCaches
        case .sessions: return catSessions
        case .build: return catBuild
        case .worktrees: return catWorktrees
        case .agentData, .installers, .screenshots: return catAgentData
        }
    }

    func color(for safety: Safety) -> (fg: Color, bg: Color) {
        switch safety {
        case .safe: return (safe, safeBg)
        case .review: return (review, reviewBg)
        case .keep: return (keep, keepBg)
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

// MARK: - Environment

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.dark }
private struct SnapshotModeKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
    /// True while rendering with `ImageRenderer`: AppKit-backed controls (menus, scroll views) do
    /// not render there, so views swap them for drawn look-alikes.
    var isSnapshot: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }
}

enum Theme {
    /// Resolves the `appearance` setting (SPEC §12) against the system appearance.
    static func palette(for appearance: AppAppearance, systemIsDark: Bool) -> Palette {
        switch appearance {
        case .dark: return .dark
        case .light: return .light
        case .system: return systemIsDark ? .dark : .light
        }
    }

    static var systemIsDark: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// What macOS itself is set to, independent of the appearance this app forces on its windows
    /// (the global `AppleInterfaceStyle` is "Dark" in dark mode and absent in light mode).
    static var systemPrefersDark: Bool {
        UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String == "Dark"
    }
}

/// Applies the palette chosen in settings to a view tree and keeps it in step with the system.
/// Also applies the language: the subtree is rebuilt when `language` changes (strings are looked up
/// at render time) and gets the matching `Locale` for number formatting.
struct ThemedRoot<Content: View>: View {
    @AppStorage private var appearance: String
    @AppStorage private var language: String
    @Environment(\.colorScheme) private var scheme
    let content: Content

    init(defaults: UserDefaults = L10n.defaults, @ViewBuilder content: () -> Content) {
        _appearance = AppStorage(wrappedValue: AppAppearance.system.rawValue, SettingsKey.appearance, store: defaults)
        _language = AppStorage(wrappedValue: AppLanguage.system.rawValue, SettingsKey.language, store: defaults)
        self.content = content()
    }

    var body: some View {
        let mode = AppAppearance(rawValue: appearance) ?? .system
        let palette = Theme.palette(for: mode, systemIsDark: scheme == .dark)
        let lang = AppLanguage(rawValue: language) ?? .system
        content
            .id(L10n.override?.rawValue ?? language)
            .environment(\.palette, palette)
            .environment(\.locale, L10n.locale(L10n.override ?? lang))
            .preferredColorScheme(mode == .system ? nil : (mode == .dark ? .dark : .light))
    }
}
