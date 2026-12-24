import SwiftUI

/// Draws an `AppNotification` the way screen 7 shows it. macOS draws real notifications itself;
/// this card is for snapshots and for reviewing the wording.
struct NotificationCard: View {
    let notification: AppNotification
    var appName: String = AppEnvironment.current.title("Agent Sweeper")
    var when: String = L("now")
    @Environment(\.palette) private var p

    private var tile: (color: Color, icon: String) {
        switch notification.kind {
        case .autoCleanPending: return (p.review, "clock")
        case .diskWarning: return (p.accentFill, "arrow.triangle.branch")
        case .diskCritical: return (p.dangerFill, Icons.warning)
        case .autoCleanDone: return (p.accentFill, "checkmark")
        case .updateAvailable, .updateReady: return (p.accentFill, "arrow.down.circle")
        case .growth: return (p.review, "chart.line.uptrend.xyaxis")
        case .growthDrop: return (p.review, "arrow.down.to.line")
        case .growthFile: return (p.review, "doc")
        case .growthWeekly: return (p.accentFill, "checkmark")
        case .batteryRunning: return (p.review, "battery.25")
        case .memoryHeavy: return (p.review, "memorychip")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: tile.icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(p.onAccent)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 3).fill(tile.color))
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(appName)
                    Spacer()
                    Text(when)
                }
                .font(Typo.small).foregroundColor(p.secondary)
                Text(notification.title).font(Typo.bodySemibold).foregroundColor(p.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(notification.body).font(Typo.body).foregroundColor(p.body)
                    .fixedSize(horizontal: false, vertical: true)
                if !notification.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(notification.actions, id: \.id) { a in
                            Text(a.title)
                                .font(Typo.sans(12, .semibold))
                                .foregroundColor(a.prominent ? (notification.kind == .autoCleanPending ? p.bg : p.onAccent) : p.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 3).fill(actionFill(a)))
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 356, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.control, lineWidth: 1))
    }

    private func actionFill(_ a: AppNotification.Action) -> Color {
        guard a.prominent else { return p.border }
        switch notification.kind {
        case .autoCleanPending: return p.text
        case .diskCritical: return p.dangerFill
        default: return p.accentFill
        }
    }
}
