import SwiftUI

/// Where a repo's remote is hosted, read from its normalized remote ("github.com/owner/repo").
enum GitProvider: Equatable {
    case github, gitlab, bitbucket, other

    init(remote: String) {
        let host = remote.split(separator: "/").first.map { $0.lowercased() } ?? ""
        if host == "github.com" || host.hasSuffix(".github.com") { self = .github }
        else if host.hasPrefix("gitlab.") || host.contains(".gitlab.") { self = .gitlab }
        else if host == "bitbucket.org" || host.hasPrefix("bitbucket.") { self = .bitbucket }
        else { self = .other }
    }

    /// Just the repo name: "github.com/owner/repo" → "repo" (a trailing ".git" dropped).
    static func repoName(_ remote: String) -> String {
        var last = remote.split(separator: "/").last.map(String.init) ?? remote
        if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
        return last
    }

    var name: String {
        switch self {
        case .github: return "GitHub"
        case .gitlab: return "GitLab"
        case .bitbucket: return "Bitbucket"
        case .other: return L("Remote")
        }
    }
}

/// The provider's mark, tinted like the text next to it.
struct ProviderIcon: View {
    let provider: GitProvider
    var size: CGFloat = 12

    /// The bundle this code is built into: the app, or the test bundle (snapshots), which carries
    /// its own copy of the asset catalog.
    private static let bundle = Bundle(for: BundleToken.self)
    private final class BundleToken {}

    private var image: Image {
        switch provider {
        case .github: return Image("ProviderGitHub", bundle: Self.bundle)
        case .gitlab: return Image("ProviderGitLab", bundle: Self.bundle)
        case .bitbucket: return Image("ProviderBitbucket", bundle: Self.bundle)
        case .other: return Image(systemName: "point.3.connected.trianglepath.dotted")
        }
    }

    var body: some View {
        image
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
