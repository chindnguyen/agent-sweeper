import Foundation

// MARK: - Localization (SPEC §12)
//
// Every UI string is written in English at the call site, `L("Overview")`, and looked up
// in `Resources/Localizable.xcstrings` for the language chosen in settings. The key is the English
// text with each interpolation replaced by `%@` (a literal `%` is written `%%`); translations use
// `%@` in the same order or `%1$@`, `%2$@`… when the order changes. Interpolated numbers are
// formatted for the active language before they are inserted.
//
// The language is resolved on every call, so a change in settings takes effect at the next render
// without a restart: `language` (system/en/vi) wins over `Locale.preferredLanguages`.

/// Text written in English with interpolations, to be looked up in the String Catalog.
struct LocalizedText: ExpressibleByStringInterpolation {
    /// Catalog key: English with `%@` for each interpolation and `%%` for a literal `%`.
    var key: String
    /// Interpolated values, already formatted for the language that will display them.
    var args: [(AppLanguage) -> String]

    init(stringLiteral value: String) {
        key = value.replacingOccurrences(of: "%", with: "%%")
        args = []
    }

    init(stringInterpolation: Interpolation) {
        key = stringInterpolation.key
        args = stringInterpolation.args
    }

    struct Interpolation: StringInterpolationProtocol {
        var key = ""
        var args: [(AppLanguage) -> String] = []

        init(literalCapacity: Int, interpolationCount: Int) {
            key.reserveCapacity(literalCapacity + interpolationCount * 2)
        }

        mutating func appendLiteral(_ literal: String) {
            key += literal.replacingOccurrences(of: "%", with: "%%")
        }

        mutating func appendInterpolation(_ value: String) { add { _ in value } }
        mutating func appendInterpolation(_ value: Substring) { add { _ in String(value) } }
        mutating func appendInterpolation(_ value: Int) { add { L10n.number(value, $0) } }
        mutating func appendInterpolation(_ value: Int64) { add { L10n.number(Int(value), $0) } }
        mutating func appendInterpolation(_ value: Double) { add { L10n.decimal(value, $0) } }
        mutating func appendInterpolation<T: CustomStringConvertible>(_ value: T) { add { _ in value.description } }

        private mutating func add(_ f: @escaping (AppLanguage) -> String) {
            key += "%@"
            args.append(f)
        }
    }
}

enum L10n {
    /// Where the `language` setting is read. Tests and snapshots point it at a throwaway suite.
    static var defaults: UserDefaults = .standard
    /// Forces a language (tests, snapshots); nil = follow `defaults`.
    static var override: AppLanguage?
    /// Languages macOS prefers, first wins (injectable for tests).
    static var preferredLanguages: () -> [String] = { Locale.preferredLanguages }

    /// The language the system setting resolves to (SPEC §12: `en-VN` → English).
    static var systemLanguage: AppLanguage {
        preferredLanguages().first?.lowercased().hasPrefix("vi") == true ? .vi : .en
    }

    /// The setting as stored (`system`, `en`, `vi`).
    static var setting: AppLanguage {
        if let o = override { return o }
        return AppLanguage(rawValue: defaults.string(forKey: SettingsKey.language) ?? "") ?? .system
    }

    /// `en` or `vi`, never `system`.
    static var current: AppLanguage { resolve(setting) }

    static func resolve(_ choice: AppLanguage) -> AppLanguage {
        choice == .system ? systemLanguage : choice
    }

    static func isVietnamese(defaults: UserDefaults? = nil) -> Bool {
        if let d = defaults, override == nil {
            let raw = AppLanguage(rawValue: d.string(forKey: SettingsKey.language) ?? "") ?? .system
            return resolve(raw) == .vi
        }
        return current == .vi
    }

    /// Locale for number and date formatting in the active language.
    static func locale(_ lang: AppLanguage = current) -> Locale {
        Locale(identifier: resolve(lang) == .vi ? "vi_VN" : "en_US")
    }

    // MARK: Lookup

    /// The bundle that holds the compiled catalog: the app, or the unit-test bundle (which compiles
    /// the same sources and resources).
    static var bundle: Bundle = Bundle(for: BundleToken.self)
    private final class BundleToken {}

    private static var lprojCache: [String: Bundle] = [:]
    private static let lock = NSLock()

    private static func lproj(_ lang: AppLanguage) -> Bundle? {
        let code = resolve(lang).rawValue
        lock.lock(); defer { lock.unlock() }
        if let b = lprojCache[code] { return b }
        guard let path = bundle.path(forResource: code, ofType: "lproj"), let b = Bundle(path: path) else { return nil }
        lprojCache[code] = b
        return b
    }

    /// The translation of `key` (a catalog key), or nil when the catalog has none for `lang`.
    static func translation(_ key: String, _ lang: AppLanguage) -> String? {
        let missing = "\u{1}missing\u{1}"
        guard let b = lproj(lang) else { return nil }
        let v = b.localizedString(forKey: key, value: missing, table: "Localizable")
        return v == missing ? nil : v
    }

    /// Separates a context from the English text in a catalog key (`settings::Safety`).
    static let contextSeparator = "::"

    static func string(_ text: LocalizedText, _ lang: AppLanguage = current, context: String? = nil) -> String {
        let lang = resolve(lang)
        let key = context.map { $0 + contextSeparator + text.key } ?? text.key
        let format = translation(key, lang) ?? text.key
        let args = text.args.map { $0(lang) as NSString as CVarArg }
        return String(format: format, locale: nil, arguments: args)
    }

    // MARK: Numbers

    static func number(_ n: Int, _ lang: AppLanguage) -> String {
        let f = NumberFormatter()
        f.locale = locale(lang)
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    static func decimal(_ x: Double, _ lang: AppLanguage, digits: Int = 1) -> String {
        let f = NumberFormatter()
        f.locale = locale(lang)
        f.numberStyle = .decimal
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: x)) ?? String(x)
    }
}

/// Looks `text` up in the String Catalog for the active language.
func L(_ text: LocalizedText) -> String { L10n.string(text) }

/// Same English text, different translation by context ("Safety" is "An toàn" as a section title but
/// "Mức an toàn" as a column header). The catalog key is `context::text`; English falls back to `text`.
func L(_ text: LocalizedText, context: String) -> String { L10n.string(text, context: context) }
