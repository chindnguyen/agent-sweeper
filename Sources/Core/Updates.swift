import Foundation

// MARK: - Update check (SPEC §9.1)
//
// The app updates through Sparkle and reads `appcast.xml` (see UpdateChecker).
// `app/latest.json` is for the landing page, which reads it to pick the current DMG. These types
// describe the format `release-blob.sh` writes, and the tests keep it stable.

/// `latest.json` (written by `release-blob.sh`).
struct ReleaseInfo: Equatable, Decodable {
    var version: String
    var url: URL
    var sha256: String
    var sha256Url: URL
    var size: Int64

    /// The Blob store that holds the release files (the feed itself is served by sweeper.chind.app).
    static let origin = "https://q5kljwp8sd6p0oml.public.blob.vercel-storage.com"

    /// nil unless every field is well formed and both links point at the download store over https,
    /// so a tampered or broken file can never send the user anywhere else.
    static func parse(_ data: Data) -> ReleaseInfo? {
        guard let r = try? JSONDecoder().decode(ReleaseInfo.self, from: data),
              Version(r.version) != nil,
              r.sha256.count == 64, r.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
              r.size > 0,
              onOrigin(r.url), onOrigin(r.sha256Url),
              r.url.pathExtension == "dmg" else { return nil }
        return r
    }

    private static func onOrigin(_ u: URL) -> Bool {
        u.scheme == "https" && u.absoluteString.hasPrefix(origin + "/")
    }
}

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
