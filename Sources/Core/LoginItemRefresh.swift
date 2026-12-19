import Foundation

/// The Login Item (`SMAppService.mainApp`) is tied to the bundle it was registered for. When the app
/// is moved or replaced (reinstalled, updated into a new location), the registration can point at a
/// stale copy. Once per new bundle location, the app re-registers itself so the Login Item launches
/// this copy.
///
/// Never registers a Login Item the user did not have: it only acts while one is enabled.
enum LoginItemRefresh {
    /// Bundle path the Login Item was last registered for (UserDefaults, per bundle id).
    static let pathKey = "loginItemBundlePath"

    static func needsRefresh(allowed: Bool, enabled: Bool, recordedPath: String?, currentPath: String) -> Bool {
        allowed && enabled && recordedPath != currentPath
    }
}
