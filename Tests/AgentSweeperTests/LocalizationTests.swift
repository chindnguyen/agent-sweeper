import XCTest

/// String Catalog lookups, live language switching and number formatting (SPEC §12).
final class LocalizationTests: XCTestCase {
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        suiteName = "AgentSweeperTests.l10n." + UUID().uuidString
        suite = UserDefaults(suiteName: suiteName)
        L10n.defaults = suite
        L10n.override = nil
    }

    override func tearDown() {
        L10n.defaults = .standard
        L10n.override = nil
        L10n.preferredLanguages = { Locale.preferredLanguages }
        suite.removePersistentDomain(forName: suiteName)
    }

    func testSwitchingLanguageTakesEffectOnTheNextLookup() {
        let settings = AppSettings(defaults: suite)
        settings.language = .en
        XCTAssertEqual(L("Overview"), "Overview")
        XCTAssertEqual(Category.sessions.title, "Session history")
        settings.language = .vi
        XCTAssertEqual(L("Overview"), "Tổng quan")
        XCTAssertEqual(Category.sessions.title, "Lịch sử session")
        XCTAssertEqual(Safety.review.title, "CẦN XEM")
        settings.language = .en
        XCTAssertEqual(L("Overview"), "Overview")
    }

    func testSystemLanguageFollowsMacOS() {
        AppSettings(defaults: suite).language = .system
        L10n.preferredLanguages = { ["en-VN", "vi-VN"] }
        XCTAssertEqual(L10n.current, .en, "SPEC §12: en-VN → English")
        XCTAssertEqual(L("Settings"), "Settings")
        L10n.preferredLanguages = { ["vi-VN"] }
        XCTAssertEqual(L10n.current, .vi)
        XCTAssertEqual(L("General"), "Chung")
    }

    func testInterpolationKeepsArgumentsAndReordersThem() {
        L10n.override = .vi
        // "%@ free" → "Còn %@": the argument moves to the end.
        XCTAssertEqual(L("\("20 GB") free"), "Còn 20 GB")
        XCTAssertEqual(L("Step \(2)/\(3)"), "Bước 2/3")
        L10n.override = .en
        XCTAssertEqual(L("Step \(2)/\(3)"), "Step 2/3")
    }

    func testNumbersFollowTheLanguage() {
        XCTAssertEqual(L10n.number(12345, .vi), "12.345")
        XCTAssertEqual(L10n.number(12345, .en), "12,345")
        L10n.override = .vi
        XCTAssertEqual(L("\(1234) repos"), "1.234 repo")
        L10n.override = .en
        XCTAssertEqual(L("\(1234) repos"), "1,234 repos")
        XCTAssertEqual(Fmt.bytes(30_200_000_000, vietnamese: true), "30,2 GB")
        XCTAssertEqual(Fmt.bytes(30_200_000_000, vietnamese: false), "30.2 GB")
    }

    func testMissingKeyFallsBackToEnglishAndPercentSurvives() {
        L10n.override = .vi
        XCTAssertEqual(L("Not in the catalog \(5)"), "Not in the catalog 5")
        XCTAssertEqual(L("100% done"), "100% done")
    }

    /// Every `L("…")` in Sources has a Vietnamese translation in Resources/Localizable.xcstrings, and the
    /// translation uses as many arguments as the key.
    func testCatalogCoversEveryStringInSources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalogData = try Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: catalogData) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])

        var keys: [String: String] = [:]
        let e = FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)
        while let url = e?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for key in SourceKeys.keys(in: text) { keys[key] = url.lastPathComponent }
        }
        XCTAssertGreaterThan(keys.count, 300)
        var missing: [String] = []
        for (key, file) in keys {
            let loc = strings[key]?["localizations"] as? [String: Any]
            let vi = ((loc?["vi"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            guard let vi, !vi.isEmpty else { missing.append("\(file): \(key)"); continue }
            if vi.contains("$@") {   // positional: may leave out an argument (an English plural "s")
                XCTAssertLessThanOrEqual(SourceKeys.argumentCount(vi), SourceKeys.argumentCount(key), "\(key) → \(vi)")
            } else {
                XCTAssertEqual(SourceKeys.argumentCount(vi), SourceKeys.argumentCount(key), "arguments differ for \(key) → \(vi)")
            }
        }
        XCTAssertEqual(missing.sorted(), [], "untranslated strings")
    }
}

/// Finds catalog keys in Swift source: `L("…")` with a single string literal argument.
enum SourceKeys {
    static func keys(in text: String) -> [String] {
        let s = Array(text.unicodeScalars)
        var out: [String] = []
        var i = 0
        while i + 2 < s.count {
            defer { i += 1 }
            guard s[i] == "L", s[i + 1] == "(", s[i + 2] == "\"" else { continue }
            if i > 0, isIdent(s[i - 1]) || s[i - 1] == "." { continue }
            guard let (key, end) = literal(s, i + 2), end < s.count else { continue }
            if s[end] == ")" { out.append(key); continue }
            // L("…", context: "x")
            let rest = String(String.UnicodeScalarView(s[end..<Swift.min(s.count, end + 200)]))
            if let m = rest.range(of: #"^, context: "([^"]+)"\)"#, options: .regularExpression) {
                let ctx = rest[m].dropFirst(", context: \"".count).dropLast(2)
                out.append(ctx + L10n.contextSeparator + key)
            }
        }
        return out
    }

    /// Parses a string literal at `start` (a quote); returns the key and the index after the closing quote.
    static func literal(_ s: [Unicode.Scalar], _ start: Int) -> (String, Int)? {
        var j = start + 1
        var key = ""
        while j < s.count {
            let c = s[j]
            if c == "\"" { return (key, j + 1) }
            if c == "\n" { return nil }
            if c == "\\" {
                guard j + 1 < s.count else { return nil }
                let n = s[j + 1]
                if n == "(" {
                    var depth = 1
                    var k = j + 2
                    while k < s.count, depth > 0 {
                        if s[k] == "\"" { guard let (_, e) = literal(s, k) else { return nil }; k = e; continue }
                        if s[k] == "(" { depth += 1 } else if s[k] == ")" { depth -= 1 }
                        k += 1
                    }
                    key += "%@"
                    j = k
                    continue
                }
                switch n {
                case "n": key += "\n"
                case "t": key += "\t"
                case "\"": key += "\""
                case "\\": key += "\\"
                default: key.unicodeScalars.append(n)
                }
                j += 2
                continue
            }
            key += c == "%" ? "%%" : String(c)
            j += 1
        }
        return nil
    }

    static func argumentCount(_ format: String) -> Int {
        let unescaped = format.replacingOccurrences(of: "%%", with: "")
        let seq = unescaped.components(separatedBy: "%@").count - 1
        let positional = Set((1...9).filter { unescaped.contains("%\($0)$@") })
        return max(seq, positional.max() ?? 0)
    }

    private static func isIdent(_ c: Unicode.Scalar) -> Bool {
        CharacterSet.alphanumerics.contains(c) || c == "_"
    }
}
