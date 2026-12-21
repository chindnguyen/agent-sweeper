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
    /// Sidebar fill (a step above `bg`, so the sidebar reads as its own column).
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
    var accentSoft: Color = Color(hex: 0x3A3022)
    /// Between `review` and `danger` on the impact scale of running processes (green → yellow →
    /// orange → red, SPEC §15.4). Used for nothing else.
    var impactHigh: Color = Color(hex: 0xF0884A)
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
        outer: Color(hex: 0x05060A), bg: Color(hex: 0x0B0C10), panel: Color(hex: 0x12141B),
        sidebar: Color(hex: 0x161922), surface: Color(hex: 0x14161D), line: Color(hex: 0x22252F),
        border: Color(hex: 0x2C303B), control: Color(hex: 0x474C59), faint: Color(hex: 0x666C7A),
        text: Color(hex: 0xE8E6DE), body: Color(hex: 0xD2D0C7), secondary: Color(hex: 0xAEACA4), muted: Color(hex: 0x9C9A92),
        accent: Color(hex: 0xF5A524), accentFill: Color(hex: 0xF5A524), accentHover: Color(hex: 0xFFC765),
        accentBg: Color(hex: 0x211B10), accentBorder: Color(hex: 0x5A4A28), onAccent: Color(hex: 0x0B0C10),
        safe: Color(hex: 0x7BD88F), safeBg: Color(hex: 0x132A1B),
        review: Color(hex: 0xE6C84F), reviewBg: Color(hex: 0x2A2411),
        keep: Color(hex: 0xAEACA4), keepBg: Color(hex: 0x252833),
        danger: Color(hex: 0xFF6B6B), dangerFill: Color(hex: 0xFF6B6B), dangerFillDisabled: Color(hex: 0x45282B),
        dangerSheetBg: Color(hex: 0x1A1012), dangerSheetBorder: Color(hex: 0x6A3034), dangerSheetLine: Color(hex: 0x3A2427),
        warnBannerBg: Color(hex: 0x1F1B0E), infoBannerBg: Color(hex: 0x112016), infoBannerBorder: Color(hex: 0x2C4E36),
        accentFillDisabled: Color(hex: 0x332D1C),
        scrim: Color(hex: 0x000000, alpha: 0.6), shadow: Color(hex: 0x000000, alpha: 0.6),
        hover: Color(hex: 0xFFFFFF, alpha: 0.06),
        accentSoft: Color(hex: 0x3A3022))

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
        impactHigh: Color(hex: 0xA9480F),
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
        case .agentData, .installers, .screenshots, .processes: return catAgentData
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

    /// Forces the whole app (every window, the menu bar panel, sheets, menus) into the chosen
    /// appearance, or lets it follow macOS again for `.system`.
    ///
    /// Done on `NSApp` rather than with SwiftUI's `preferredColorScheme`: on macOS,
    /// `preferredColorScheme(nil)` does not give a window back to the system appearance once it was
    /// forced, so going Light → Match system stayed light while macOS was dark.
    @MainActor
    static func apply(_ appearance: AppAppearance) {
        guard let app = NSApp else { return }
        let wanted: NSAppearance? = {
            switch appearance {
            case .system: return nil
            case .dark: return NSAppearance(named: .darkAqua)
            case .light: return NSAppearance(named: .aqua)
            }
        }()
        if app.appearance?.name != wanted?.name { app.appearance = wanted }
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
            .onAppear { Theme.apply(mode) }
            .onChange(of: appearance) { _ in Theme.apply(AppAppearance(rawValue: appearance) ?? .system) }
    }
}
