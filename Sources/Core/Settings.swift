import Foundation

/// UserDefaults keys (SPEC §13). Use these with `@AppStorage(SettingsKey.x)` in views.
enum SettingsKey {
    static let language = "language"
    static let appearance = "appearance"
    static let projectFolders = "projectFolders"
    static let worktreeIdleDays = "worktreeIdleDays"
    /// Merged and clean worktrees (work done): days without use before they can be removed.
    static let worktreeMergedIdleDays = "worktreeMergedIdleDays"
    static let staleDays = "staleDays"
    static let enabledCategories = "enabledCategories"
    static let deleteMergedBranches = "deleteMergedBranches"
    static let launchAtLogin = "launchAtLogin"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let rescanIntervalHours = "rescanIntervalHours"
    static let autoCleanEnabled = "autoClean.enabled"
    static let autoCleanFreeBelowGB = "autoClean.freeBelowGB"
    static let autoCleanReclaimAboveGB = "autoClean.reclaimAboveGB"
    static let autoCleanSchedule = "autoClean.schedule"
    static let autoCleanCategories = "autoClean.categories"
    static let autoCleanGraceSeconds = "autoClean.graceSeconds"
    static let alertsEnabled = "alerts.enabled"
    static let alertsWarnBelowGB = "alerts.warnBelowGB"
    static let alertsCriticalBelowGB = "alerts.criticalBelowGB"
    static let alertsVolumes = "alerts.volumes"
    static let onboardingCompleted = "onboardingCompleted"
    static let installersStaleDays = "installers.staleDays"
    static let installersIncludePkg = "installers.includePkg"
    static let screenshotsMinAgeDays = "screenshots.minAgeDays"
    static let screenshotsIncludeRecordings = "screenshots.includeRecordings"
    static let screenshotsAutoTrash = "screenshots.autoTrash"
    // Growth watching (SPEC §9.2)
    static let growthEnabled = "growth.enabled"
    static let growthItemGB = "growth.itemGB"
    static let growthBigFileGB = "growth.bigFileGB"
    static let growthWeekly = "growth.weekly"
    /// Share card after a manual clean of 5 GB or more (SPEC §9.3).
    static let sharePrompt = "share.prompt"
    /// Not on the Settings draft: written at once from a notification or the list (item key → until).
    static let growthMuted = "growth.muted"
    // Running processes & battery (SPEC §15.7)
    static let processesEnabled = "processes.enabled"
    static let processesIdleHours = "processes.idleHours"
    static let processesStuckMinutes = "processes.stuckMinutes"
    static let memoryAlerts = "processes.memoryAlerts"
    static let batteryAlerts = "battery.alerts"
    static let batteryRecheckMinutes = "battery.recheckMinutes"
    /// When the last battery notice was posted (not a setting: keeps the 2-hour limit across launches).
    static let batteryLastPost = "battery.lastPost"
    static let updatesAutoCheck = "updates.autoCheck"
    static let updatesAutoInstall = "updates.autoInstall"
    /// The last version each update notification was posted for (one notice per version).
    static let updatesNotifiedAvailable = "updates.notifiedAvailable"
    static let updatesNotifiedReady = "updates.notifiedReady"
    static let updatesLastCheck = "updates.lastCheck"
}

/// Running processes & battery (SPEC §15): the sidebar group, its pages and the Settings tab.
enum RunningProcesses {
    static let isBuilt = true
    /// Battery mode (SPEC §15.5): its Settings section and the power source watch.
    static let batteryBuilt = true
}

enum AppLanguage: String, CaseIterable { case system, en, vi }
enum AppAppearance: String, CaseIterable { case system, dark, light }

struct ProjectFolder: Codable, Hashable, Identifiable {
    enum Source: String, Codable { case auto, manual }
    var id: String { path }
    var path: String
    var source: Source
    var bookmark: Data?
}

/// Typed access to the settings in SPEC §13 with their defaults.
final class AppSettings {
    let defaults: UserDefaults

    /// The minimum grace period before an automatic clean; the user cannot lower or disable it.
    static let minimumGraceSeconds = 60

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: Self.registrationDefaults)
    }

    static let registrationDefaults: [String: Any] = [
        SettingsKey.language: AppLanguage.system.rawValue,
        SettingsKey.appearance: AppAppearance.system.rawValue,
        SettingsKey.worktreeIdleDays: 7,
        SettingsKey.worktreeMergedIdleDays: 3,
        SettingsKey.staleDays: 30,
        // The user's files (installers, screenshots) are off until turned on (SPEC §13).
        SettingsKey.enabledCategories: Category.agentCategories.map(\.rawValue),
        SettingsKey.deleteMergedBranches: false,
        SettingsKey.launchAtLogin: true,
        SettingsKey.showMenuBarIcon: true,
        SettingsKey.rescanIntervalHours: 6,
        SettingsKey.autoCleanEnabled: false,
        SettingsKey.autoCleanFreeBelowGB: 30,
        SettingsKey.autoCleanReclaimAboveGB: 10,
        SettingsKey.autoCleanCategories: [Category.caches.rawValue, Category.build.rawValue],
        SettingsKey.autoCleanGraceSeconds: 60,
        SettingsKey.alertsEnabled: true,
        SettingsKey.alertsWarnBelowGB: 30,
        SettingsKey.alertsCriticalBelowGB: 10,
        SettingsKey.onboardingCompleted: false,
        SettingsKey.installersStaleDays: 7,
        SettingsKey.installersIncludePkg: true,
        SettingsKey.screenshotsMinAgeDays: 14,
        SettingsKey.screenshotsIncludeRecordings: true,
        SettingsKey.screenshotsAutoTrash: false,
        SettingsKey.growthEnabled: true,
        SettingsKey.growthItemGB: 5,
        SettingsKey.growthBigFileGB: 2,
        SettingsKey.growthWeekly: false,
        SettingsKey.sharePrompt: true,
        SettingsKey.updatesAutoCheck: true,
        SettingsKey.updatesAutoInstall: true,
        SettingsKey.processesEnabled: true,
        SettingsKey.processesIdleHours: 6,
        SettingsKey.processesStuckMinutes: 30,
        SettingsKey.memoryAlerts: true,
        SettingsKey.batteryAlerts: true,
        SettingsKey.batteryRecheckMinutes: 30,
    ]

    /// Accepted ranges of the §15.7 numbers: a stored or typed value outside is clamped.
    static let processesIdleHoursRange = 1...72
    static let processesStuckMinutesRange = 5...240
    static let batteryRecheckMinutesRange = 10...120

    /// Never cleaned automatically, whatever is stored (SPEC §9).
    static let neverAutoClean: Set<Category> = [.sessions, .agentData, .installers, .processes]

    /// Not in the `autoClean.categories` list: auto-cleaned only through its own switch
    /// (`screenshots.autoTrash`, SPEC §5.8/§9), and then only by moving safe items to the Trash.
    static let ownSwitchAutoClean: Set<Category> = [.screenshots]

    // MARK: General

    var language: AppLanguage {
        get { AppLanguage(rawValue: defaults.string(forKey: SettingsKey.language) ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: SettingsKey.language) }
    }

    var appearance: AppAppearance {
        get { AppAppearance(rawValue: defaults.string(forKey: SettingsKey.appearance) ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: SettingsKey.appearance) }
    }

    var projectFolders: [ProjectFolder] {
        get {
            guard let data = defaults.data(forKey: SettingsKey.projectFolders),
                  let v = try? JSONDecoder().decode([ProjectFolder].self, from: data) else { return [] }
            return v
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: SettingsKey.projectFolders) }
    }

    var worktreeIdleDays: Int {
        get { max(1, defaults.integer(forKey: SettingsKey.worktreeIdleDays)) }
        set { defaults.set(max(1, newValue), forKey: SettingsKey.worktreeIdleDays) }
    }
    /// At least 1 (a worktree used today stays), at most the general idle threshold.
    var worktreeMergedIdleDays: Int {
        get { min(worktreeIdleDays, max(1, defaults.integer(forKey: SettingsKey.worktreeMergedIdleDays))) }
        set { defaults.set(max(1, newValue), forKey: SettingsKey.worktreeMergedIdleDays) }
    }

    var staleDays: Int {
        get { max(1, defaults.integer(forKey: SettingsKey.staleDays)) }
        set { defaults.set(max(1, newValue), forKey: SettingsKey.staleDays) }
    }

    var enabledCategories: Set<Category> {
        // Only disk categories: running processes have their own switch (`processes.enabled`).
        get { categories(SettingsKey.enabledCategories).intersection(Category.diskCategories) }
        set { defaults.set(newValue.intersection(Category.diskCategories).map(\.rawValue).sorted(), forKey: SettingsKey.enabledCategories) }
    }

    var deleteMergedBranches: Bool {
        get { defaults.bool(forKey: SettingsKey.deleteMergedBranches) }
        set { defaults.set(newValue, forKey: SettingsKey.deleteMergedBranches) }
    }

    var launchAtLogin: Bool {
        get { defaults.bool(forKey: SettingsKey.launchAtLogin) }
        set { defaults.set(newValue, forKey: SettingsKey.launchAtLogin) }
    }

    var showMenuBarIcon: Bool {
        get { defaults.bool(forKey: SettingsKey.showMenuBarIcon) }
        set { defaults.set(newValue, forKey: SettingsKey.showMenuBarIcon) }
    }

    var rescanIntervalHours: Int {
        get { max(1, defaults.integer(forKey: SettingsKey.rescanIntervalHours)) }
        set { defaults.set(max(1, newValue), forKey: SettingsKey.rescanIntervalHours) }
    }

    // MARK: Auto clean (§9)

    var autoCleanEnabled: Bool {
        get { defaults.bool(forKey: SettingsKey.autoCleanEnabled) }
        set { defaults.set(newValue, forKey: SettingsKey.autoCleanEnabled) }
    }

    /// nil = this condition is off (stored as 0).
    var autoCleanFreeBelowGB: Int? {
        get { optionalInt(SettingsKey.autoCleanFreeBelowGB) }
        set { defaults.set(newValue ?? 0, forKey: SettingsKey.autoCleanFreeBelowGB) }
    }

    /// nil = this condition is off (stored as 0).
    var autoCleanReclaimAboveGB: Int? {
        get { optionalInt(SettingsKey.autoCleanReclaimAboveGB) }
        set { defaults.set(newValue ?? 0, forKey: SettingsKey.autoCleanReclaimAboveGB) }
    }

    var autoCleanSchedule: String? {
        get { defaults.string(forKey: SettingsKey.autoCleanSchedule).flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue, forKey: SettingsKey.autoCleanSchedule) }
    }

    /// Sessions, unused agent data and the user's files are never auto-cleaned, whatever is stored (SPEC §9).
    var autoCleanCategories: Set<Category> {
        get { categories(SettingsKey.autoCleanCategories).subtracting(Self.neverAutoClean).subtracting(Self.ownSwitchAutoClean) }
        set {
            defaults.set(newValue.subtracting(Self.neverAutoClean).subtracting(Self.ownSwitchAutoClean).map(\.rawValue).sorted(),
                         forKey: SettingsKey.autoCleanCategories)
        }
    }

    /// What an automatic run and the Executor's `.auto` policy may touch: `autoCleanCategories`, plus
    /// Screenshots when its own switch is on and the category is scanned (SPEC §9).
    var effectiveAutoCleanCategories: Set<Category> {
        var s = autoCleanCategories
        if screenshotsAutoTrashActive { s.insert(.screenshots) }
        return s
    }

    // MARK: Your files (§5.7, §5.8)

    var installersStaleDays: Int {
        get { max(1, defaults.integer(forKey: SettingsKey.installersStaleDays)) }
        set { defaults.set(min(3650, max(1, newValue)), forKey: SettingsKey.installersStaleDays) }
    }

    var installersIncludePkg: Bool {
        get { defaults.bool(forKey: SettingsKey.installersIncludePkg) }
        set { defaults.set(newValue, forKey: SettingsKey.installersIncludePkg) }
    }

    var screenshotsMinAgeDays: Int {
        get { max(1, defaults.integer(forKey: SettingsKey.screenshotsMinAgeDays)) }
        set { defaults.set(min(3650, max(1, newValue)), forKey: SettingsKey.screenshotsMinAgeDays) }
    }

    var screenshotsIncludeRecordings: Bool {
        get { defaults.bool(forKey: SettingsKey.screenshotsIncludeRecordings) }
        set { defaults.set(newValue, forKey: SettingsKey.screenshotsIncludeRecordings) }
    }

    /// "Also move old screenshots to the Trash" (off by default; asks before turning on, SPEC §8).
    // MARK: Updates (SPEC §9.1)

    var updatesAutoCheck: Bool {
        get { defaults.bool(forKey: SettingsKey.updatesAutoCheck) }
        set { defaults.set(newValue, forKey: SettingsKey.updatesAutoCheck) }
    }

    /// "Download and install automatically when quitting": Sparkle's `automaticallyDownloadsUpdates`.
    var updatesAutoInstall: Bool {
        get { defaults.bool(forKey: SettingsKey.updatesAutoInstall) }
        set { defaults.set(newValue, forKey: SettingsKey.updatesAutoInstall) }
    }

    var updatesNotifiedAvailable: String? {
        get { defaults.string(forKey: SettingsKey.updatesNotifiedAvailable) }
        set { defaults.set(newValue, forKey: SettingsKey.updatesNotifiedAvailable) }
    }

    var updatesNotifiedReady: String? {
        get { defaults.string(forKey: SettingsKey.updatesNotifiedReady) }
        set { defaults.set(newValue, forKey: SettingsKey.updatesNotifiedReady) }
    }

    var updatesLastCheck: Date? {
        get { defaults.object(forKey: SettingsKey.updatesLastCheck) as? Date }
        set { defaults.set(newValue, forKey: SettingsKey.updatesLastCheck) }
    }

    var screenshotsAutoTrash: Bool {
        get { defaults.bool(forKey: SettingsKey.screenshotsAutoTrash) }
        set { defaults.set(newValue, forKey: SettingsKey.screenshotsAutoTrash) }
    }

    /// The switch only has an effect while Screenshots is scanned.
    // MARK: Growth watching (SPEC §9.2)

    var growthEnabled: Bool {
        get { defaults.bool(forKey: SettingsKey.growthEnabled) }
        set { defaults.set(newValue, forKey: SettingsKey.growthEnabled) }
    }
    var growthItemGB: Int {
        get { max(1, defaults.integer(forKey: SettingsKey.growthItemGB)) }
        set { defaults.set(max(1, newValue), forKey: SettingsKey.growthItemGB) }
    }
    var growthBigFileGB: Int {
        get { max(1, defaults.integer(forKey: SettingsKey.growthBigFileGB)) }
        set { defaults.set(max(1, newValue), forKey: SettingsKey.growthBigFileGB) }
    }
    var growthWeekly: Bool {
        get { defaults.bool(forKey: SettingsKey.growthWeekly) }
        set { defaults.set(newValue, forKey: SettingsKey.growthWeekly) }
    }
    /// Suggest sharing after a manual clean of 5 GB or more (SPEC §9.3). Nothing is ever sent on its own.
    var sharePrompt: Bool {
        get { defaults.bool(forKey: SettingsKey.sharePrompt) }
        set { defaults.set(newValue, forKey: SettingsKey.sharePrompt) }
    }
    /// Muted findings: key → muted until (30 days from "Ignore this item").
    var growthMuted: [String: Date] {
        get { (defaults.dictionary(forKey: SettingsKey.growthMuted) as? [String: Date]) ?? [:] }
        set { defaults.set(newValue.filter { $0.value > Date() }, forKey: SettingsKey.growthMuted) }
    }
    var growthThresholds: GrowthThresholds {
        GrowthThresholds(itemBytes: Int64(growthItemGB) * GrowthDetector.gb,
                         bigFileBytes: Int64(growthBigFileGB) * GrowthDetector.gb)
    }

    var screenshotsAutoTrashActive: Bool { screenshotsAutoTrash && enabledCategories.contains(.screenshots) }

    var userFileOptions: UserFileOptions {
        UserFileOptions(installerStaleDays: installersStaleDays, includePackages: installersIncludePkg,
                        screenshotMinAgeDays: screenshotsMinAgeDays, includeRecordings: screenshotsIncludeRecordings)
    }

    /// Never below 60 seconds (SPEC §13: it cannot be turned off).
    var autoCleanGraceSeconds: Int {
        get { max(Self.minimumGraceSeconds, defaults.integer(forKey: SettingsKey.autoCleanGraceSeconds)) }
        set { defaults.set(max(Self.minimumGraceSeconds, newValue), forKey: SettingsKey.autoCleanGraceSeconds) }
    }

    // MARK: Running processes & battery (SPEC §15.7)

    var processesEnabled: Bool {
        get { defaults.bool(forKey: SettingsKey.processesEnabled) }
        set { defaults.set(newValue, forKey: SettingsKey.processesEnabled) }
    }

    /// A session with no activity for longer is listed to review (§15.2a).
    var processesIdleHours: Int {
        get { Self.clamp(defaults.integer(forKey: SettingsKey.processesIdleHours), Self.processesIdleHoursRange) }
        set { defaults.set(Self.clamp(newValue, Self.processesIdleHoursRange), forKey: SettingsKey.processesIdleHours) }
    }

    /// A task whose CPU time has not moved for this long is "No progress" (§15.2b).
    var processesStuckMinutes: Int {
        get { Self.clamp(defaults.integer(forKey: SettingsKey.processesStuckMinutes), Self.processesStuckMinutesRange) }
        set { defaults.set(Self.clamp(newValue, Self.processesStuckMinutesRange), forKey: SettingsKey.processesStuckMinutes) }
    }

    /// One notification when processes an agent started hold a large part of the memory (§15.5a).
    var memoryAlerts: Bool {
        get { defaults.bool(forKey: SettingsKey.memoryAlerts) }
        set { defaults.set(newValue, forKey: SettingsKey.memoryAlerts) }
    }

    /// One notification when on battery and something is left running (§15.5). Never stops anything.
    var batteryAlerts: Bool {
        get { defaults.bool(forKey: SettingsKey.batteryAlerts) }
        set { defaults.set(newValue, forKey: SettingsKey.batteryAlerts) }
    }

    var batteryRecheckMinutes: Int {
        get { Self.clamp(defaults.integer(forKey: SettingsKey.batteryRecheckMinutes), Self.batteryRecheckMinutesRange) }
        set { defaults.set(Self.clamp(newValue, Self.batteryRecheckMinutesRange), forKey: SettingsKey.batteryRecheckMinutes) }
    }

    var batteryLastPost: Date? {
        get { defaults.object(forKey: SettingsKey.batteryLastPost) as? Date }
        set { defaults.set(newValue, forKey: SettingsKey.batteryLastPost) }
    }

    /// Battery alerts need the process snapshot: they do nothing while running processes are off.
    var batteryAlertsActive: Bool { batteryAlerts && processesEnabled }

    // MARK: Alerts

    var alertsEnabled: Bool {
        get { defaults.bool(forKey: SettingsKey.alertsEnabled) }
        set { defaults.set(newValue, forKey: SettingsKey.alertsEnabled) }
    }

    var alertsWarnBelowGB: Int {
        get { defaults.integer(forKey: SettingsKey.alertsWarnBelowGB) }
        set { defaults.set(newValue, forKey: SettingsKey.alertsWarnBelowGB) }
    }

    var alertsCriticalBelowGB: Int {
        get { defaults.integer(forKey: SettingsKey.alertsCriticalBelowGB) }
        set { defaults.set(newValue, forKey: SettingsKey.alertsCriticalBelowGB) }
    }

    /// Empty = the default (startup volume + volumes holding project folders), resolved by DiskMonitor.
    var alertsVolumes: [String] {
        get { defaults.stringArray(forKey: SettingsKey.alertsVolumes) ?? [] }
        set { defaults.set(newValue, forKey: SettingsKey.alertsVolumes) }
    }

    var onboardingCompleted: Bool {
        get { defaults.bool(forKey: SettingsKey.onboardingCompleted) }
        set { defaults.set(newValue, forKey: SettingsKey.onboardingCompleted) }
    }

    // MARK: Helpers

    private func categories(_ key: String) -> Set<Category> {
        Set((defaults.stringArray(forKey: key) ?? []).compactMap(Category.init(rawValue:)))
    }

    static func clamp(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(max(v, r.lowerBound), r.upperBound) }

    private func optionalInt(_ key: String) -> Int? {
        let v = defaults.integer(forKey: key)
        return v > 0 ? v : nil
    }
}

/// Settings that change how a scan classifies items (idle worktrees, old sessions / simulators /
/// agent folders). Compared before and after the Settings page to decide whether to rescan.
struct ScanThresholds: Equatable {
    var worktreeIdleDays: Int
    var worktreeMergedIdleDays: Int
    var staleDays: Int

    init(worktreeIdleDays: Int, worktreeMergedIdleDays: Int? = nil, staleDays: Int) {
        self.worktreeIdleDays = worktreeIdleDays
        self.worktreeMergedIdleDays = worktreeMergedIdleDays ?? worktreeIdleDays
        self.staleDays = staleDays
    }

    init(_ s: AppSettings) {
        self.init(worktreeIdleDays: s.worktreeIdleDays, worktreeMergedIdleDays: s.worktreeMergedIdleDays, staleDays: s.staleDays)
    }
}
