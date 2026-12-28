import Foundation
import SwiftUI
import AppKit

/// Settings that need a confirmation before they are turned on (SPEC §8). Turning them off never asks.
enum GatedSetting: String, Identifiable {
    case deleteMergedBranches, autoClean, autoCleanWorktrees, autoCleanSimulators, screenshotsAutoTrash
    var id: String { rawValue }

    var title: String {
        switch self {
        case .deleteMergedBranches: return L("Also delete merged branches?")
        case .autoClean: return L("Turn on automatic cleaning?")
        case .autoCleanWorktrees: return L("Clean git worktrees automatically?")
        case .autoCleanSimulators: return L("Clean simulators automatically?")
        case .screenshotsAutoTrash: return L("Move old screenshots to the Trash automatically?")
        }
    }

    var message: String {
        switch self {
        case .deleteMergedBranches:
            return L("When a worktree is removed, its branch is deleted too with git branch -d. Git refuses branches that are not merged. The local branch cannot be restored from the Trash.")
        case .autoClean:
            return L("Safe items in the categories you allow are deleted in the background when a condition is met, after a 60-second notice you can cancel. Sessions, agent data and anything to review always wait for you.")
        case .autoCleanWorktrees:
            return L("Removing a worktree also deletes its git-ignored files such as .env and node_modules. Worktrees with changes are always kept.")
        case .autoCleanSimulators:
            return L("Only simulators whose runtime was removed are deleted. Deleting a simulator cannot be undone.")
        case .screenshotsAutoTrash:
            return L("When automatic cleaning runs, old screenshots you never opened again go to the Trash, after the 60-second notice you can cancel. They are never deleted outright: put them back from the Trash until you empty it.")
        }
    }

    var confirmTitle: String {
        switch self {
        case .deleteMergedBranches: return L("Delete merged branches")
        case .autoClean: return L("Turn on automatic cleaning")
        case .autoCleanWorktrees: return L("Clean worktrees automatically")
        case .autoCleanSimulators: return L("Clean simulators automatically")
        case .screenshotsAutoTrash: return L("Move to Trash automatically")
        }
    }

    /// What the user loses (the "Will be lost" list of the alert).
    var consequences: [String] {
        switch self {
        case .deleteMergedBranches:
            return [L("The local branch of each removed worktree"),
                    L("Only branches git considers merged (git branch -d, never -D)")]
        case .autoClean:
            return []
        case .autoCleanWorktrees:
            return [L("Git-ignored files inside the worktree: .env, node_modules, build output"),
                    L("Only clean worktrees: no changes, merged or squash merged"),
                    L("Branches are kept")]
        case .autoCleanSimulators:
            return [L("Simulators whose iOS runtime was removed, with their apps and data"),
                    L("Running simulators are never shut down or deleted")]
        case .screenshotsAutoTrash:
            return [L("Only screenshots older than the age you set and never opened again"),
                    L("Opened, iCloud-synced, tagged or renamed screenshots always wait for you"),
                    L("Moved to the Trash, never deleted outright")]
        }
    }

    /// The checkbox that unlocks the confirm button (SPEC §8: no "don't ask again").
    var acknowledgement: String {
        switch self {
        case .deleteMergedBranches: return L("I understand deleted local branches are gone for good")
        case .autoClean: return L("I understand Agent Sweeper deletes these without asking each time")
        case .autoCleanWorktrees: return L("I understand git-ignored files such as .env are deleted too")
        case .autoCleanSimulators: return L("I understand deleted simulators cannot be restored")
        case .screenshotsAutoTrash: return L("I understand old screenshots go to the Trash without asking each time")
        }
    }

    /// The confirm button deletes something that cannot be restored (danger color).
    var isDestructive: Bool { self != .autoClean && self != .screenshotsAutoTrash }
}

/// One project folder row in settings: the stored folder plus what we know about it.
struct FolderRow: Identifiable, Equatable {
    var folder: ProjectFolder
    var id: String { folder.path }
    /// nil while counting (or not counted yet).
    var repoCount: Int?
    var accessible: Bool
}

/// A watched volume in Settings › Automatic (alerts).
struct VolumeChoice: Identifiable, Equatable {
    var id: String { path }
    /// Mount point, as stored in `alerts.volumes` ("/" or "/Volumes/External").
    var path: String
    var name: String
    var freeBytes: Int64?
}

/// Weekly/daily schedules offered for automatic cleaning (`autoClean.schedule`, read by `AutoCleanScheduler`).
enum CleanSchedule: String, CaseIterable, Identifiable {
    case weeklySunday = "weekly:sun@02:00"
    case daily = "daily@02:00"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .weeklySunday: return L("Weekly, Sunday 02:00")
        case .daily: return L("Daily, 02:00")
        }
    }
}

/// Observable wrapper around `AppSettings` used by the Settings page, the menu bar and onboarding.
/// The live model (menu bar, onboarding) writes every change to UserDefaults at once. The Settings
/// popup uses a draft model (`init(draftOf:)`) with `autoSave`: each change is written at once with
/// its side effects, and the rescans the changes need wait in one batch for `flushRescans()` (the
/// popup closing), so typing a number does not start a scan per keystroke (SPEC §13).
@MainActor
final class SettingsModel: ObservableObject {
    /// What the views read and write: the real settings, or the draft copy.
    let settings: AppSettings
    /// The real settings behind a draft; nil for the live model.
    private let saved: AppSettings?
    /// The draft's values when it was last loaded or saved: Save writes only the keys changed since.
    private var baseline: [String: Any] = [:]
    var isDraft: Bool { saved != nil }
    /// Project folders changed: the app rescans everything once.
    var onScanSettingsSaved: () -> Void = {}
    /// The categories a change affects (turned on, a threshold or file option they use), scanned
    /// together once.
    var onRescanCategories: ([Category]) -> Void = { _ in }
    /// Saves every change at once; rescans wait for `flushRescans()`.
    var autoSave = false
    private var saving = false
    /// Rescans owed by auto-saved changes.
    private(set) var pendingFullRescan = false
    private(set) var pendingRescan: Set<Category> = []
    /// After any save (the live model and the menu re-read the settings).
    var onSaved: () -> Void = {}
    /// Reports what macOS is set to (language, dark mode), for the "Match system (…)" labels.
    var systemLanguage: () -> AppLanguage
    var systemIsDark: () -> Bool
    /// Applies "Open at login" (SMAppService in the app; a no-op in tests).
    var applyLaunchAtLogin: (Bool) -> Void
    /// Free space of a mount point (injectable for tests and snapshots).
    var volumeFree: (String) -> Int64?
    /// Name of the volume holding a path ("Macintosh HD", "External").
    var volumeName: (String) -> String?
    /// Whether a project folder is reachable right now (injectable for snapshots).
    var folderExists: (String) -> Bool = FS.isDirectory

    /// A gated setting waiting for the user's OK (screen 15 or a gated alert).
    @Published var pending: GatedSetting? { didSet { if pending != oldValue { acknowledged = false } } }
    /// The "I understand …" checkbox of the pending confirmation; the only way to unlock its button.
    @Published var acknowledged = false
    /// Which build runs: the dev build locks automatic cleaning (never runs, cannot be turned on).
    var environment: AppEnvironment = .current
    /// Called after any automatic-cleaning setting changes (the app re-arms its timer).
    var onAutoCleanChanged: () -> Void = {}
    /// Called when the user turns on something that will notify (auto clean, alerts): asks macOS
    /// for notification permission at that moment rather than at first launch.
    var onNeedsNotifications: () -> Void = {}
    /// Called when Settings › Automatic is shown again: the app reads the notification permission.
    var onCheckNotifications: () -> Void = {}
    /// macOS blocks the app's notifications (set by the app).
    @Published var notificationsBlocked = false
    /// Automatic cleaning is on but never runs: it needs its 60-second notice (SPEC §9).
    var autoCleanBlocked: Bool { autoCleanEnabled && !autoCleanLocked && notificationsBlocked }
    /// The app's update check (nil in previews and snapshots: the Updates row is then hidden).
    var updates: UpdateChecker?
    /// Tab shown in the Settings window (the menu bar opens it on Automatic).
    @Published var tab: SettingsTab = .general
    @Published private(set) var repoCounts: [String: Int] = [:]
    /// Folders suggested by "Find suggestions again" that are not in the list yet.
    @Published private(set) var suggestions: [FolderSuggester.Suggestion] = []
    @Published private(set) var isSuggesting = false
    /// Bumped on every write so views re-read computed values.
    @Published private(set) var revision = 0

    init(settings: AppSettings = AppSettings(),
         systemLanguage: @escaping () -> AppLanguage = { L10n.systemLanguage },
         systemIsDark: @escaping () -> Bool = { Theme.systemPrefersDark },
         applyLaunchAtLogin: @escaping (Bool) -> Void = { _ in },
         volumeFree: @escaping (String) -> Int64? = SettingsModel.freeBytes,
         volumeName: @escaping (String) -> String? = SettingsModel.volumeName(of:)) {
        self.settings = settings
        self.saved = nil
        self.systemLanguage = systemLanguage
        self.systemIsDark = systemIsDark
        self.applyLaunchAtLogin = applyLaunchAtLogin
        self.volumeFree = volumeFree
        self.volumeName = volumeName
    }

    /// The Settings page's draft of `real`: same closures to set, but none runs before `save()`.
    init(draftOf real: AppSettings,
         applyLaunchAtLogin: @escaping (Bool) -> Void = { _ in },
         systemLanguage: @escaping () -> AppLanguage = { L10n.systemLanguage },
         systemIsDark: @escaping () -> Bool = { Theme.systemPrefersDark },
         volumeFree: @escaping (String) -> Int64? = SettingsModel.freeBytes,
         volumeName: @escaping (String) -> String? = SettingsModel.volumeName(of:)) {
        let draft = DraftDefaults()
        draft.load(from: real.defaults, keys: SettingsKey.editable)
        self.settings = AppSettings(defaults: draft)
        self.saved = real
        self.systemLanguage = systemLanguage
        self.systemIsDark = systemIsDark
        self.applyLaunchAtLogin = applyLaunchAtLogin
        self.volumeFree = volumeFree
        self.volumeName = volumeName
        baseline = snapshot()
    }

    private func changed() {
        revision += 1
        if autoSave, isDraft, !saving { save() }
    }

    /// Which categories a changed key needs rescanned (their items are classified with it).
    static func categoriesAffected(by key: String) -> Set<Category> {
        switch key {
        case SettingsKey.worktreeIdleDays, SettingsKey.worktreeMergedIdleDays: return [.worktrees, .build]
        case SettingsKey.staleDays: return [.simulators, .sessions, .build, .agentData]
        case SettingsKey.installersStaleDays, SettingsKey.installersIncludePkg: return [.installers]
        case SettingsKey.screenshotsMinAgeDays, SettingsKey.screenshotsIncludeRecordings: return [.screenshots]
        default: return []
        }
    }

    /// Runs the rescans owed by auto-saved changes, once: everything if the project folders changed,
    /// else the affected categories that are still on.
    func flushRescans() {
        let full = pendingFullRescan
        let cats = Category.allCases.filter { pendingRescan.contains($0) && (saved ?? settings).enabledCategories.contains($0) }
        pendingFullRescan = false
        pendingRescan = []
        if full { onScanSettingsSaved() } else if !cats.isEmpty { onRescanCategories(cats) }
    }

    /// Side effects of a change (login item, timers, rescans, notification permission): at once in
    /// the live model, at `save()` in a draft.
    private func effect(_ f: () -> Void) { if !isDraft { f() } }

    // MARK: Draft (Save / Discard)

    private func snapshot() -> [String: Any] {
        var out: [String: Any] = [:]
        for k in SettingsKey.editable { if let v = settings.defaults.object(forKey: k) { out[k] = v } }
        return out
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        // Category and volume lists are sets stored as arrays: order is not a change.
        case let (x as [String], y as [String]): return x.sorted() == y.sorted()
        case let (x?, y?): return (x as AnyObject).isEqual(y)
        default: return false
        }
    }

    /// Keys the user changed in the draft since it was loaded or saved.
    var changedKeys: [String] {
        _ = revision
        guard isDraft else { return [] }
        let now = snapshot()
        return SettingsKey.editable.filter { !Self.same(now[$0], baseline[$0]) }
    }

    var hasChanges: Bool { !changedKeys.isEmpty }

    /// Writes the changed keys to the real settings, then runs what each change needs.
    func save() {
        guard let real = saved else { return }
        let keys = Set(changedKeys)
        guard !keys.isEmpty else { return }
        saving = true
        defer { saving = false }
        let oldCategories = real.enabledCategories
        for k in keys {
            if let v = settings.defaults.object(forKey: k) { real.defaults.set(v, forKey: k) }
            else { real.defaults.removeObject(forKey: k) }
        }
        baseline = snapshot()

        if keys.contains(SettingsKey.launchAtLogin) { applyLaunchAtLogin(real.launchAtLogin) }
        // Rescans: everything when the project folders changed; otherwise only the categories
        // turned on, and those that classify their items with a changed threshold or option.
        let fullRescan = keys.contains(SettingsKey.projectFolders)
        let newCategories = real.enabledCategories
        var affected = Set<Category>()
        for c in Category.allCases where oldCategories.contains(c) != newCategories.contains(c) {
            if newCategories.contains(c) { affected.insert(c) } else { onCategoryToggled(c, false) }
        }
        for k in keys { affected.formUnion(Self.categoriesAffected(by: k)) }
        let toScan = Category.allCases.filter { affected.contains($0) && newCategories.contains($0) }
        if keys.contains(where: { $0.hasPrefix("autoClean.") || $0 == SettingsKey.screenshotsAutoTrash }) {
            onAutoCleanChanged()
        }
        if (keys.contains(SettingsKey.autoCleanEnabled) && real.autoCleanEnabled)
            || (keys.contains(SettingsKey.alertsEnabled) && real.alertsEnabled)
            || (keys.contains(SettingsKey.batteryAlerts) && real.batteryAlerts)
            || (keys.contains(SettingsKey.memoryAlerts) && real.memoryAlerts) {
            onNeedsNotifications()
        }
        if keys.contains(SettingsKey.updatesAutoCheck) { updates?.autoCheck = real.updatesAutoCheck }
        if keys.contains(SettingsKey.updatesAutoInstall) { updates?.autoInstall = real.updatesAutoInstall }
        if autoSave {
            pendingFullRescan = pendingFullRescan || fullRescan
            pendingRescan.formUnion(toScan)
        } else if fullRescan {
            onScanSettingsSaved()
        } else if !toScan.isEmpty {
            onRescanCategories(toScan)
        }
        changed()
        onSaved()
    }

    /// Drops the draft's changes: it shows the real settings again.
    func discard() {
        guard let real = saved, let draft = settings.defaults as? DraftDefaults else { return }
        draft.load(from: real.defaults, keys: SettingsKey.editable)
        baseline = snapshot()
        pending = nil
        changed()
    }

    /// A setting changed outside the page (menu bar): the draft takes the saved value for `keys`, as
    /// if it had always had it, so a later Save cannot write the old value back.
    func adoptSaved(_ keys: [String]) {
        guard let real = saved, let draft = settings.defaults as? DraftDefaults else { return }
        for k in keys {
            let v = real.defaults.object(forKey: k)
            draft.set(v, forKey: k)
            baseline[k] = v
        }
        changed()
    }

    /// Opening the page: picks up changes made elsewhere (menu bar) unless the draft has edits.
    func reloadIfUnchanged() {
        if isDraft, !hasChanges, pending == nil { discard() }
    }

    // MARK: Language & appearance

    var language: AppLanguage {
        get { settings.language }
        set { settings.language = newValue; changed() }
    }

    var appearance: AppAppearance {
        get { settings.appearance }
        set { settings.appearance = newValue; changed() }
    }

    /// Order of the language choices in the design: system, Vietnamese, English.
    static let languageOrder: [AppLanguage] = [.system, .vi, .en]

    func languageTitle(_ l: AppLanguage) -> String {
        switch l {
        case .system: return L("Match system (\(languageName(systemLanguage())))")
        case .en: return languageName(.en)
        case .vi: return languageName(.vi)
        }
    }

    /// Endonyms: each language is written in itself.
    func languageName(_ l: AppLanguage) -> String {
        l == .vi ? "Tiếng Việt" : "English"
    }

    func appearanceTitle(_ a: AppAppearance) -> String {
        switch a {
        case .system: return L("Match system (\(systemIsDark() ? L("Dark") : L("Light")))")
        case .dark: return L("Dark")
        case .light: return L("Light")
        }
    }

    // MARK: Project folders (SPEC §7)

    var folders: [ProjectFolder] { settings.projectFolders }

    var folderRows: [FolderRow] {
        folders.map { FolderRow(folder: $0, repoCount: repoCounts[$0.path], accessible: folderExists($0.path)) }
    }

    /// Adds a folder; a folder already in the list (same resolved path) is not added twice.
    @discardableResult
    func addFolder(_ path: String, source: ProjectFolder.Source) -> Bool {
        let resolved = FS.resolvedOrSelf(path)
        guard !folders.contains(where: { FS.resolvedOrSelf($0.path) == resolved }) else { return false }
        settings.projectFolders = folders + [ProjectFolder(path: path, source: source, bookmark: nil)]
        suggestions.removeAll { FS.resolvedOrSelf($0.path) == resolved }
        changed()
        countRepos()
        return true
    }

    func removeFolder(_ path: String) {
        settings.projectFolders = folders.filter { $0.path != path }
        changed()
    }

    func folderMeta(_ row: FolderRow) -> String {
        guard row.accessible else { return L("not reachable") }
        let count = row.repoCount.map { L("\($0) repos") } ?? "…"
        return count + " · " + (row.folder.source == .auto ? L("found automatically") : L("added manually"))
    }

    /// Sets a repo count without reading the folder (snapshots, sample data).
    func setRepoCount(_ n: Int, for path: String) { repoCounts[path] = n }

    /// Counts repos in each folder off the main thread (reads the folder, one level down).
    func countRepos() {
        let paths = folders.map(\.path).filter { repoCounts[$0] == nil }
        guard !paths.isEmpty else { return }
        Task.detached(priority: .utility) {
            var out: [String: Int] = [:]
            for p in paths where FS.isDirectory(p) { out[p] = RepoIndex.findRepos(root: p).count }
            await MainActor.run { [out] in self.repoCounts.merge(out) { _, n in n } }
        }
    }

    /// "Find suggestions again" (SPEC §7): suggestions not already in the list.
    func findSuggestions(home: String = ScanContext.resolveHome()) {
        guard !isSuggesting else { return }
        isSuggesting = true
        Task.detached(priority: .userInitiated) {
            let result = FolderSuggester(home: home).suggest()
            await MainActor.run { self.setSuggestions(result) }
        }
    }

    func setSuggestions(_ result: FolderSuggester.Result) {
        let have = Set(folders.map { FS.resolvedOrSelf($0.path) })
        suggestions = result.suggestions.filter { !have.contains(FS.resolvedOrSelf($0.path)) }
        isSuggesting = false
    }

    // MARK: Thresholds & categories

    var worktreeMergedIdleDays: Int {
        get { settings.worktreeMergedIdleDays }
        set { settings.worktreeMergedIdleDays = min(365, newValue); changed() }
    }

    var worktreeIdleDays: Int {
        get { settings.worktreeIdleDays }
        set { settings.worktreeIdleDays = min(365, newValue); changed() }
    }

    var staleDays: Int {
        get { settings.staleDays }
        set { settings.staleDays = min(3650, newValue); changed() }
    }

    func isEnabled(_ c: Category) -> Bool { settings.enabledCategories.contains(c) }

    func setEnabled(_ c: Category, _ on: Bool) {
        var s = settings.enabledCategories
        let was = s.contains(c)
        if on { s.insert(c) } else { s.remove(c) }
        settings.enabledCategories = s
        changed()
        if was != on { effect { onCategoryToggled(c, on) } }
    }

    /// A category was turned on or off: the app rescans it (turning on Installers or Screenshots is
    /// the first time their folder is read, so macOS may ask for access then).
    var onCategoryToggled: (Category, Bool) -> Void = { _, _ in }

    // MARK: Your files (§5.7, §5.8)

    var installersStaleDays: Int {
        get { settings.installersStaleDays }
        set { settings.installersStaleDays = newValue; changed(); onFileOptionsChanged(.installers) }
    }

    var installersIncludePkg: Bool {
        get { settings.installersIncludePkg }
        set { settings.installersIncludePkg = newValue; changed(); onFileOptionsChanged(.installers) }
    }

    var screenshotsMinAgeDays: Int {
        get { settings.screenshotsMinAgeDays }
        set { settings.screenshotsMinAgeDays = newValue; changed(); onFileOptionsChanged(.screenshots) }
    }

    var screenshotsIncludeRecordings: Bool {
        get { settings.screenshotsIncludeRecordings }
        set { settings.screenshotsIncludeRecordings = newValue; changed(); onFileOptionsChanged(.screenshots) }
    }

    /// "Also move old screenshots to the Trash" in Settings › Automatic (SPEC §5.8, §9). Shown off in the dev build, like auto clean.
    var screenshotsAutoTrash: Bool { settings.screenshotsAutoTrash && !autoCleanLocked }

    /// Turning on asks first (SPEC §8). Turning off never asks.
    func setScreenshotsAutoTrash(_ on: Bool) {
        if on {
            guard !autoCleanLocked else { return }
            pending = .screenshotsAutoTrash
        } else {
            settings.screenshotsAutoTrash = false
            changed()
            effect { onAutoCleanChanged() }
        }
    }

    /// On, but without effect: screenshots are not scanned or automatic cleaning is off.
    var screenshotsAutoTrashBlocked: Bool {
        screenshotsAutoTrash && (!isEnabled(.screenshots) || !autoCleanEnabled)
    }

    /// Why the switch is locked or has no effect right now, or nil when there is nothing to say.
    var screenshotsAutoTrashHint: String? {
        if autoCleanLocked { return autoCleanLockReason }
        if !settings.autoCleanEnabled { return L("Turn on automatic cleaning above first.") }
        guard settings.screenshotsAutoTrash else { return nil }
        if !isEnabled(.screenshots) { return L("Has no effect: screenshots are not scanned. Turn that on in Settings › Your files.") }
        return nil
    }

    /// The read-only line in Settings › Your files: whether the switch is on, and why it does nothing if so.
    var screenshotsAutoTrashStatus: String {
        if autoCleanLocked { return autoCleanLockReason }
        guard settings.screenshotsAutoTrash else { return L("Off · old screenshots wait for you") }
        if !isEnabled(.screenshots) { return L("On, but screenshots are not scanned: nothing moves") }
        if !settings.autoCleanEnabled { return L("On, but automatic cleaning is off: nothing moves") }
        return L("On · safe screenshots only, when automatic cleaning runs")
    }

    /// An option of an enabled file category changed: rescan it.
    private func onFileOptionsChanged(_ c: Category) {
        if isEnabled(c) { effect { onCategoryToggled(c, true) } }
    }

    /// Where macOS saves screenshots, for the Settings subtitle ("~/Desktop" by default).
    private(set) lazy var screenshotLocation: String = {
        let home = ScanContext.resolveHome()
        let loc = UserFileFolders.screenshotLocation(home: home, runner: ProcessRunner()) ?? home + "/Desktop"
        return Fmt.abbreviate(loc, home: home)
    }()

    // MARK: Toggles

    var updatesAutoCheck: Bool { settings.updatesAutoCheck }

    func setUpdatesAutoCheck(_ on: Bool) {
        settings.updatesAutoCheck = on
        effect { updates?.autoCheck = on }
        changed()
    }

    var updatesAutoInstall: Bool { settings.updatesAutoInstall }

    func setUpdatesAutoInstall(_ on: Bool) {
        settings.updatesAutoInstall = on
        effect { updates?.autoInstall = on }
        changed()
    }

    var deleteMergedBranches: Bool { settings.deleteMergedBranches }
    var launchAtLogin: Bool { settings.launchAtLogin }
    var showMenuBarIcon: Bool { settings.showMenuBarIcon }

    func setDeleteMergedBranches(_ on: Bool) {
        if on { pending = .deleteMergedBranches } else { settings.deleteMergedBranches = false; changed() }
    }

    func setLaunchAtLogin(_ on: Bool) {
        settings.launchAtLogin = on
        effect { applyLaunchAtLogin(on) }
        changed()
    }

    func setShowMenuBarIcon(_ on: Bool) {
        settings.showMenuBarIcon = on
        changed()
    }

    // MARK: Automatic cleaning (stored here; `AutoCleanController` runs it)

    var autoCleanEnabled: Bool { settings.autoCleanEnabled && !autoCleanLocked }

    /// The dev build never cleans automatically: the switch is shown locked, with this reason.
    var autoCleanLocked: Bool { !environment.autoCleanAllowed }
    var autoCleanLockReason: String { L("Off in the dev build: automatic cleaning never runs here.") }

    /// Turning on asks first (screen 15). Turning off never asks.
    func setAutoClean(_ on: Bool) {
        if on {
            guard !autoCleanLocked else { return }
            pending = .autoClean
        } else {
            settings.autoCleanEnabled = false
            changed()
            effect { onAutoCleanChanged() }
        }
    }

    /// Size an automatic run would clean right now (screen 15 "Right now: …"); nil before a scan.
    var autoCleanableBytes: () -> Int64? = { nil }

    var freeBelowGB: Int? { settings.autoCleanFreeBelowGB }
    var reclaimAboveGB: Int? { settings.autoCleanReclaimAboveGB }
    var schedule: CleanSchedule? { settings.autoCleanSchedule.flatMap(CleanSchedule.init(rawValue:)) }

    /// Values shown in the number fields while a condition is off.
    static let defaultFreeBelowGB = 30
    static let defaultReclaimAboveGB = 10

    func setFreeBelow(enabled: Bool, gb: Int? = nil) {
        settings.autoCleanFreeBelowGB = enabled ? max(1, gb ?? freeBelowGB ?? Self.defaultFreeBelowGB) : nil
        changed()
        effect { onAutoCleanChanged() }
    }

    func setReclaimAbove(enabled: Bool, gb: Int? = nil) {
        settings.autoCleanReclaimAboveGB = enabled ? max(1, gb ?? reclaimAboveGB ?? Self.defaultReclaimAboveGB) : nil
        changed()
        effect { onAutoCleanChanged() }
    }

    func setSchedule(_ s: CleanSchedule?) {
        settings.autoCleanSchedule = s?.rawValue
        changed()
        effect { onAutoCleanChanged() }
    }

    var graceSeconds: Int { settings.autoCleanGraceSeconds }

    /// Categories that can ever be auto-cleaned, in the order of screen 6.
    static let autoCleanChoices: [Category] = [.caches, .build, .worktrees, .simulators]

    func isAutoCleaned(_ c: Category) -> Bool { settings.autoCleanCategories.contains(c) }

    func setAutoCleaned(_ c: Category, _ on: Bool) {
        if on, c == .worktrees { pending = .autoCleanWorktrees; return }
        if on, c == .simulators { pending = .autoCleanSimulators; return }
        writeAutoCleaned(c, on)
    }

    private func writeAutoCleaned(_ c: Category, _ on: Bool) {
        var s = settings.autoCleanCategories
        if on { s.insert(c) } else { s.remove(c) }
        settings.autoCleanCategories = s
        changed()
        effect { onAutoCleanChanged() }
    }

    // MARK: Confirmation

    /// Whether the pending confirmation's button is unlocked.
    var canConfirmPending: Bool {
        guard let p = pending, acknowledged else { return false }
        return (p != .autoClean && p != .screenshotsAutoTrash) || !autoCleanLocked
    }

    /// A confirmation started from the menu bar ("Clean safe items automatically"): confirming it is
    /// the whole decision, so that one setting is saved at once (other unsaved edits stay a draft)
    /// and the menu shows it on.
    var saveOnConfirm: GatedSetting?

    /// The confirm button: writes the setting only when the checkbox is ticked.
    func confirmPending() {
        guard let p = pending, canConfirmPending else { return }
        pending = nil
        defer {
            if saveOnConfirm == p, p == .autoClean { saveOnly([SettingsKey.autoCleanEnabled]) }
            saveOnConfirm = nil
        }
        switch p {
        case .deleteMergedBranches: settings.deleteMergedBranches = true
        case .autoClean:
            settings.autoCleanEnabled = true
            effect { onNeedsNotifications(); onAutoCleanChanged() }
        case .autoCleanWorktrees: writeAutoCleaned(.worktrees, true)
        case .autoCleanSimulators: writeAutoCleaned(.simulators, true)
        case .screenshotsAutoTrash:
            settings.screenshotsAutoTrash = true
            effect { onAutoCleanChanged() }
        }
        changed()
    }

    func cancelPending() { pending = nil; saveOnConfirm = nil }

    /// Saves only `keys` from the draft (the rest stays unsaved), with what those keys need.
    func saveOnly(_ keys: [String]) {
        guard let real = saved else { return }
        for k in keys {
            let v = settings.defaults.object(forKey: k)
            if let v { real.defaults.set(v, forKey: k) } else { real.defaults.removeObject(forKey: k) }
            baseline[k] = v
        }
        if keys.contains(where: { $0.hasPrefix("autoClean.") }) {
            if real.autoCleanEnabled { onNeedsNotifications() }
            onAutoCleanChanged()
        }
        changed()
        onSaved()
    }

    // MARK: Running processes & battery (SPEC §15.7)

    var processesEnabled: Bool {
        get { settings.processesEnabled }
        set { settings.processesEnabled = newValue; changed() }
    }

    /// Clamped to 1–72 (the box shows the clamped number).
    var processesIdleHours: Int {
        get { settings.processesIdleHours }
        set { settings.processesIdleHours = newValue; changed() }
    }

    /// Clamped to 5–240.
    var processesStuckMinutes: Int {
        get { settings.processesStuckMinutes }
        set { settings.processesStuckMinutes = newValue; changed() }
    }

    var memoryAlerts: Bool {
        get { settings.memoryAlerts }
        set {
            settings.memoryAlerts = newValue
            changed()
            if newValue { effect { onNeedsNotifications() } }
        }
    }

    var batteryAlerts: Bool {
        get { settings.batteryAlerts }
        set {
            settings.batteryAlerts = newValue
            changed()
            if newValue { effect { onNeedsNotifications() } }
        }
    }

    /// Clamped to 10–120.
    var batteryRecheckMinutes: Int {
        get { settings.batteryRecheckMinutes }
        set { settings.batteryRecheckMinutes = newValue; changed() }
    }

    /// Why the battery switch has no effect right now, or nil when it does.
    var batteryAlertsHint: String? {
        guard settings.batteryAlerts, !settings.processesEnabled else { return nil }
        return L("Has no effect while running processes are not checked.")
    }

    /// The same for the memory switch.
    var memoryAlertsHint: String? {
        guard settings.memoryAlerts, !settings.processesEnabled else { return nil }
        return L("Has no effect while running processes are not checked.")
    }

    // MARK: Disk alerts

    // MARK: Growth watching (SPEC §9.2)

    var growthEnabled: Bool {
        get { settings.growthEnabled }
        set { settings.growthEnabled = newValue; changed() }
    }
    var growthItemGB: Int {
        get { settings.growthItemGB }
        set { settings.growthItemGB = min(1000, newValue); changed() }
    }
    var growthBigFileGB: Int {
        get { settings.growthBigFileGB }
        set { settings.growthBigFileGB = min(1000, newValue); changed() }
    }
    var growthWeekly: Bool {
        get { settings.growthWeekly }
        set { settings.growthWeekly = newValue; changed() }
    }

    // MARK: Sharing after a cleanup (SPEC §9.3)

    var sharePrompt: Bool {
        get { settings.sharePrompt }
        set { settings.sharePrompt = newValue; changed() }
    }
    /// Items muted with "Ignore this item" that are still muted.
    var growthMutedCount: Int { settings.growthMuted.values.filter { $0 > Date() }.count }
    func clearGrowthMuted() { settings.growthMuted = [:]; changed() }

    var alertsEnabled: Bool {
        get { settings.alertsEnabled }
        set {
            settings.alertsEnabled = newValue
            changed()
            if newValue { effect { onNeedsNotifications() } }
        }
    }

    var warnBelowGB: Int {
        get { settings.alertsWarnBelowGB }
        set { settings.alertsWarnBelowGB = max(1, newValue); changed() }
    }

    var criticalBelowGB: Int {
        get { settings.alertsCriticalBelowGB }
        set { settings.alertsCriticalBelowGB = max(1, newValue); changed() }
    }

    /// Startup volume plus every volume holding a project folder (SPEC §9 default), named.
    var volumeChoices: [VolumeChoice] {
        var mounts = ["/"]
        for f in folders {
            let m = Self.mountPoint(of: f.path)
            if !mounts.contains(m) { mounts.append(m) }
        }
        for v in settings.alertsVolumes where !mounts.contains(v) { mounts.append(v) }
        return mounts.map { m in
            VolumeChoice(path: m, name: volumeName(m) ?? (m == "/" ? "Macintosh HD" : (m as NSString).lastPathComponent),
                         freeBytes: volumeFree(m))
        }
    }

    /// Empty setting = every default volume is watched.
    func isWatched(_ v: VolumeChoice) -> Bool {
        settings.alertsVolumes.isEmpty || settings.alertsVolumes.contains(v.path)
    }

    func setWatched(_ v: VolumeChoice, _ on: Bool) {
        var cur = settings.alertsVolumes.isEmpty ? volumeChoices.map(\.path) : settings.alertsVolumes
        if on { if !cur.contains(v.path) { cur.append(v.path) } } else { cur.removeAll { $0 == v.path } }
        settings.alertsVolumes = cur
        changed()
    }

    /// The most severe watched volume under a threshold, for the banner under the alert settings.
    var alertStatus: (critical: Bool, volume: String, freeBytes: Int64)? {
        let gb: Int64 = 1_000_000_000
        var worst: (critical: Bool, volume: String, freeBytes: Int64)?
        for v in volumeChoices where isWatched(v) {
            guard let free = v.freeBytes, free < Int64(warnBelowGB) * gb else { continue }
            if worst == nil || free < worst!.freeBytes {
                worst = (free < Int64(criticalBelowGB) * gb, v.name, free)
            }
        }
        return worst
    }

    // MARK: Volume helpers

    nonisolated static func mountPoint(of path: String) -> String {
        let comps = (path as NSString).pathComponents
        if comps.count >= 3, comps[1] == "Volumes" { return "/Volumes/" + comps[2] }
        return "/"
    }

    /// This app's page in System Settings › Notifications.
    static func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? AppEnvironment.productionBundleID
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + id) else { return }
        NSWorkspace.shared.open(url)
    }

    nonisolated static func freeBytes(_ mount: String) -> Int64? {
        VolumeSpace.read(mount)?.free
    }

    nonisolated static func volumeName(of mount: String) -> String? {
        (try? URL(fileURLWithPath: mount).resourceValues(forKeys: [.volumeNameKey]))?.volumeName
    }
}
