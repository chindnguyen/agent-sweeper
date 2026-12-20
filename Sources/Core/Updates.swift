import Foundation

// MARK: - Update check (SPEC §9.1)
//
// The app updates through Sparkle and reads `appcast.xml` (see UpdateChecker); the site and
// Homebrew read the latest GitHub release. The app reads nothing else about releases.

/// `x.y.z`, compared numerically ("1.10.0" > "1.9.2").
struct Version: Comparable, CustomStringConvertible {
    let parts: [Int]

    init?(_ s: String) {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 3, p.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else { return nil }
        parts = p.compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
    }

    static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
    var description: String { parts.map(String.init).joined(separator: ".") }
}
