import SwiftUI

/// Strip shown on top of every window of the dev build (never in production): it says the build
/// only pretends to clean, or where it is allowed to act for real.
struct DevBanner: View {
    var environment: AppEnvironment = .current
    @Environment(\.palette) private var p

    static func text(for gate: AppEnvironment.ActionGate) -> String {
        switch gate {
        case .real: return ""
        case .dryRun: return L("Dry run — nothing is really deleted")
        case .confined(let home): return L("Dev build — real actions only inside \(home)")
        }
    }

    var body: some View {
        if environment.isDev {
            // Centered: the main window hides its title bar, so the traffic lights sit on the left.
            HStack(spacing: 8) {
                Spacer(minLength: 80)
                Text("DEV").font(Typo.sans(10, .heavy)).foregroundColor(p.onAccent)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(p.accentFill))
                Text(Self.text(for: environment.actionGate)).font(Typo.small).foregroundColor(p.review)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 80)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(p.warnBannerBg)
            .overlay(Rectangle().fill(p.accentBorder).frame(height: 1), alignment: .bottom)
        }
    }
}

extension View {
    /// Puts `DevBanner` above the content in the dev build; unchanged in production.
    /// `fill`: let the content take the rest of the window so the strip stays at the top edge.
    @ViewBuilder
    func devBanner(_ environment: AppEnvironment = .current, fill: Bool = false) -> some View {
        if environment.isDev {
            VStack(spacing: 0) {
                DevBanner(environment: environment)
                if fill { self.frame(maxWidth: .infinity, maxHeight: .infinity) } else { self }
            }
        } else {
            self
        }
    }
}
