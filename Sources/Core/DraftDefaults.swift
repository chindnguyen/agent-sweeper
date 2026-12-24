import Foundation

extension SettingsKey {
    /// Keys the Settings page edits: saved as soon as they change.
    /// (Not onboarding, the update bookkeeping.)
    static let editable: [String] = [
        language, appearance, projectFolders, worktreeIdleDays, worktreeMergedIdleDays, staleDays, enabledCategories,
        deleteMergedBranches, launchAtLogin, showMenuBarIcon, rescanIntervalHours,
        autoCleanEnabled, autoCleanFreeBelowGB, autoCleanReclaimAboveGB, autoCleanSchedule,
        autoCleanCategories, autoCleanGraceSeconds,
        alertsEnabled, alertsWarnBelowGB, alertsCriticalBelowGB, alertsVolumes,
        installersStaleDays, installersIncludePkg, screenshotsMinAgeDays, screenshotsIncludeRecordings,
        screenshotsAutoTrash, updatesAutoCheck, updatesAutoInstall,
        growthEnabled, growthItemGB, growthBigFileGB, growthWeekly, growthMuted, sharePrompt,
        processesEnabled, processesIdleHours, processesStuckMinutes, memoryAlerts, batteryAlerts, batteryRecheckMinutes,
    ]
}

/// In-memory UserDefaults for the Settings page draft: reads and writes never reach disk or the
/// app's real defaults. Every accessor `AppSettings` uses is overridden, so nothing falls through
/// to the superclass.
final class DraftDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]

    init() {
        // A nil suite name is the app's own domain; it is never read or written below.
        super.init(suiteName: nil)!
    }

    /// Replaces the draft with the current values of `source` for `keys`.
    func load(from source: UserDefaults, keys: [String]) {
        values = [:]
        for k in keys { if let v = source.object(forKey: k) { values[k] = v } }
    }

    override func object(forKey key: String) -> Any? { values[key] ?? registered[key] }
    override func set(_ value: Any?, forKey key: String) {
        if let value { values[key] = value } else { values[key] = nil }
    }
    override func removeObject(forKey key: String) { values[key] = nil }
    override func register(defaults: [String: Any]) { registered.merge(defaults) { _, new in new } }

    override func set(_ value: Bool, forKey key: String) { values[key] = NSNumber(value: value) }
    override func set(_ value: Int, forKey key: String) { values[key] = NSNumber(value: value) }
    override func set(_ value: Double, forKey key: String) { values[key] = NSNumber(value: value) }
    override func set(_ value: Float, forKey key: String) { values[key] = NSNumber(value: value) }
    override func set(_ url: URL?, forKey key: String) { values[key] = url }

    override func bool(forKey key: String) -> Bool {
        let v = object(forKey: key)
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return (s as NSString).boolValue }
        return false
    }
    override func integer(forKey key: String) -> Int {
        let v = object(forKey: key)
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) ?? 0 }
        return 0
    }
    override func double(forKey key: String) -> Double { (object(forKey: key) as? NSNumber)?.doubleValue ?? 0 }
    override func float(forKey key: String) -> Float { (object(forKey: key) as? NSNumber)?.floatValue ?? 0 }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func url(forKey key: String) -> URL? { object(forKey: key) as? URL }
    override func synchronize() -> Bool { true }
}
