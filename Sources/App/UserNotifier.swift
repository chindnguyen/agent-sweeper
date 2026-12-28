import Foundation
import UserNotifications

/// Posts `AppNotification`s through `UNUserNotificationCenter`.
///
/// Permission is asked at the moment it is needed (the user turns on automatic cleaning or disk
/// alerts, or the first time something is posted), never at launch. The dev build has its own
/// bundle id, so its permission and notifications are separate from the installed app's.
final class UserNotifier: NSObject, Notifying {
    private let center = UNUserNotificationCenter.current()

    /// Registers the categories with their buttons in the current language.
    func registerCategories() {
        let cats = NotificationKind.allCases.map { kind -> UNNotificationCategory in
            let actions = AppNotification.actions(for: kind).map { a in
                UNNotificationAction(identifier: a.id.rawValue, title: a.title,
                                     options: a.id == .cancelAutoClean || a.id == .installUpdate ? [] : [.foreground])
            }
            return UNNotificationCategory(identifier: kind.rawValue, actions: actions, intentIdentifiers: [],
                                          options: [.customDismissAction])
        }
        center.setNotificationCategories(Set(cats))
    }

    func requestAuthorization(completion: @escaping (Bool) -> Void = { _ in }) {
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                completion(true)
            case .denied:
                completion(false)
            default:
                self.center.requestAuthorization(options: [.alert, .sound]) { ok, error in
                    if let error { NSLog("Agent Sweeper: notification permission: \(error.localizedDescription)") }
                    completion(ok)
                }
            }
        }
    }

    func post(_ n: AppNotification) {
        registerCategories()   // titles follow the language chosen now
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        content.categoryIdentifier = n.kind.rawValue
        content.userInfo = n.info
        content.sound = n.kind == .autoCleanDone ? nil : .default
        content.interruptionLevel = n.kind == .diskCritical || n.kind == .autoCleanPending ? .timeSensitive : .active
        let request = UNNotificationRequest(identifier: n.id, content: content, trigger: nil)
        requestAuthorization { ok in
            guard ok else {
                NSLog("Agent Sweeper: notification not shown (no permission): \(n.title)")
                return
            }
            self.center.add(request) { error in
                if let error { NSLog("Agent Sweeper: notification failed: \(error.localizedDescription)") }
            }
        }
    }

    /// Asks for permission if it was never asked, then reports whether alerts can be shown.
    func canAlert() async -> Bool {
        let granted = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            requestAuthorization { c.resume(returning: $0) }
        }
        guard granted else { return false }
        let s = await center.notificationSettings()
        return s.alertSetting != .disabled || s.notificationCenterSetting == .enabled
    }

    /// Whether macOS blocks what the app posts. Never asks for permission: not asked yet is not blocked.
    func isBlocked() async -> Bool {
        let s = await center.notificationSettings()
        switch s.authorizationStatus {
        case .notDetermined: return false
        case .denied: return true
        default: return s.alertSetting == .disabled && s.notificationCenterSetting != .enabled   // as in canAlert()
        }
    }

    func withdraw(id: String) {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
}
