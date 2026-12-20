import SwiftUI
import AppKit
import CoreText

// MARK: - Typography (docs/DESIGN.md §2)
//
// IBM Plex Sans / Mono when the font files are bundled in Resources/Fonts (OFL), otherwise the
// system font (SF Pro / SF Mono) at the same sizes and weights.

enum Typo {
    /// Registers every .ttf/.otf under the bundle's `Fonts` folder once. Safe to call repeatedly.
    static func registerBundledFonts(bundle: Bundle = .main) {
        guard !registered else { return }
        registered = true
        let kinds: [String] = ["ttf", "otf"]
        let inFonts: [URL] = kinds.flatMap { bundle.urls(forResourcesWithExtension: $0, subdirectory: "Fonts") ?? [] }
        let atRoot: [URL] = kinds.flatMap { bundle.urls(forResourcesWithExtension: $0, subdirectory: nil) ?? [] }
        let urls: [URL] = inFonts + atRoot
        for url in urls where url.lastPathComponent.hasPrefix("IBMPlex") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
    private static var registered = false

    static var hasPlexSans: Bool { NSFont(name: "IBMPlexSans", size: 12) != nil || NSFont(name: "IBMPlexSans-Regular", size: 12) != nil }
    static var hasPlexMono: Bool { NSFont(name: "IBMPlexMono", size: 12) != nil || NSFont(name: "IBMPlexMono-Regular", size: 12) != nil }

    /// The AppKit font `sans(size)` draws with, to measure text.
    static func nsSans(_ size: CGFloat) -> NSFont {
        NSFont(name: "IBMPlexSans-Regular", size: size) ?? NSFont(name: "IBMPlexSans", size: size) ?? .systemFont(ofSize: size)
    }

    /// The AppKit font `mono(size, weight)` draws with, to measure text.
    static func nsMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> NSFont {
        NSFont(name: plexName("IBMPlexMono", weight), size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: weight == .semibold ? .semibold : (weight == .medium ? .medium : .regular))
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if hasPlexSans { return .custom(plexName("IBMPlexSans", weight), size: size) }
        return .system(size: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if hasPlexMono { return .custom(plexName("IBMPlexMono", weight), size: size) }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    private static func plexName(_ family: String, _ weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: return family + "-Bold"
        case .semibold: return family + "-SemiBold"
        case .medium: return family + "-Medium"
        default: return family + "-Regular"
        }
    }

    // Named sizes from DESIGN §2.
    static var pageTitle: Font { sans(15, .semibold) }
    static var groupTitle: Font { sans(14, .semibold) }
    static var body: Font { sans(13) }
    static var bodySemibold: Font { sans(13, .semibold) }
    static var small: Font { sans(12) }
    static var caption: Font { sans(11) }
    static var hero: Font { sans(40, .bold) }
    static var cardNumber: Font { sans(24, .bold) }
    static var sheetTitle: Font { sans(17, .bold) }
    static var monoLabel: Font { mono(10.5, .semibold) }
    static var monoColumn: Font { mono(10.5, .medium) }
    static var monoPath: Font { mono(11) }
}

extension View {
    /// Mono uppercase status label style: 10.5pt, letter-spacing ≈ .05em.
    func monoLabel(_ tracking: CGFloat = 0.55) -> some View {
        font(Typo.monoLabel).tracking(tracking).textCase(.uppercase)
    }
}
