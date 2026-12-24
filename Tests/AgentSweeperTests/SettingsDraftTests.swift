import XCTest

/// Settings page draft (SPEC §13): nothing is written or applied until Save.
@MainActor
final class SettingsDraftTests: XCTestCase {
    private var suiteName = ""
    private var real: AppSettings!

    override func setUp() {
        super.setUp()
        suiteName = "SettingsDraftTests-\(UUID().uuidString)"
        real = AppSettings(defaults: UserDefaults(suiteName: suiteName)!)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func draft() -> SettingsModel {
        SettingsModel(draftOf: real, systemLanguage: { .en }, systemIsDark: { false },
                      volumeFree: { _ in nil }, volumeName: { _ in nil })
    }

    func testEditsStayInTheDraftUntilSave() {
        let m = draft()
        XCTAssertFalse(m.hasChanges)
        m.staleDays = 12
        m.worktreeIdleDays = 3
        m.language = .vi
        XCTAssertTrue(m.hasChanges)
        XCTAssertEqual(m.staleDays, 12, "the page shows the draft")
        XCTAssertEqual(real.staleDays, 30, "nothing written yet")
        XCTAssertEqual(real.language, .system)

        m.save()
        XCTAssertFalse(m.hasChanges)
        XCTAssertEqual(real.staleDays, 12)
        XCTAssertEqual(real.worktreeIdleDays, 3)
        XCTAssertEqual(real.language, .vi)
    }

    func testDiscardRestoresTheSavedValues() {
        let m = draft()
        m.staleDays = 12
        m.setEnabled(.simulators, false)
        m.discard()
        XCTAssertFalse(m.hasChanges)
        XCTAssertEqual(m.staleDays, 30)
        XCTAssertTrue(m.isEnabled(.simulators))
        XCTAssertEqual(real.staleDays, 30)
    }

    func testChangingBackIsNoChange() {
        let m = draft()
        m.setEnabled(.simulators, false)
        m.setEnabled(.simulators, true)
        m.staleDays = 9
        m.staleDays = 30
        XCTAssertFalse(m.hasChanges)
    }

    func testEffectsRunOnlyOnSave() {
        real.alertsEnabled = false
        let m = draft()
        var toggled: [(Category, Bool)] = []
        var autoClean = 0, notifications = 0, thresholds = 0, saved = 0
        var batches: [[Category]] = []
        m.onRescanCategories = { batches.append($0) }
        var login: [Bool] = []
        m.onCategoryToggled = { toggled.append(($0, $1)) }
        m.onAutoCleanChanged = { autoClean += 1 }
        m.onNeedsNotifications = { notifications += 1 }
        m.onScanSettingsSaved = { thresholds += 1 }
        m.onSaved = { saved += 1 }
        m.applyLaunchAtLogin = { login.append($0) }

        m.setEnabled(.sessions, false)
        m.setSchedule(.daily)
        m.setLaunchAtLogin(false)
        m.alertsEnabled = true
        m.staleDays = 5
        XCTAssertTrue(toggled.isEmpty && autoClean == 0 && notifications == 0 && thresholds == 0 && login.isEmpty)

        m.save()
        XCTAssertEqual(toggled.map(\.0), [.sessions])
        XCTAssertEqual(toggled.map(\.1), [false])
        XCTAssertEqual(autoClean, 1)
        XCTAssertEqual(notifications, 1)
        XCTAssertEqual(thresholds, 0, "a threshold rescans only the categories that use it")
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(Set(batches[0]), Set([.simulators, .build, .agentData]).intersection(real.enabledCategories))
        XCTAssertEqual(login, [false])
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(real.autoCleanSchedule, CleanSchedule.daily.rawValue)
        XCTAssertFalse(real.launchAtLogin)
    }

    /// One full rescan for folders; otherwise only the categories that need it.
    func testSaveRescansWhatTheChangesAffect() {
        var toggled: [(Category, Bool)] = []
        var full = 0
        var batches: [[Category]] = []
        func make() -> SettingsModel {
            let m = draft()
            m.onCategoryToggled = { toggled.append(($0, $1)) }
            m.onScanSettingsSaved = { full += 1 }
            m.onRescanCategories = { batches.append($0) }
            return m
        }

        var m = make()
        m.addFolder("/tmp/projects-\(UUID().uuidString)", source: .manual)
        m.save()
        XCTAssertEqual(full, 1, "a new project folder rescans")

        m = make(); full = 0; toggled = []
        m.setEnabled(.sessions, false)
        m.setEnabled(.installers, true)
        m.staleDays = 9
        m.worktreeIdleDays = 3
        m.save()
        XCTAssertEqual(full, 0)
        XCTAssertEqual(toggled.map(\.0), [.sessions], "turned off: dropped")
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(Set(batches[0]), Set([.installers, .worktrees, .simulators, .build, .agentData]).intersection(real.enabledCategories),
                       "turned on, plus what the thresholds classify; not the category turned off")

        m = make(); full = 0; toggled = []; batches = []
        real.enabledCategories = real.enabledCategories.union([.screenshots])
        m.reloadIfUnchanged()
        m.screenshotsMinAgeDays = 3
        m.save()
        XCTAssertEqual(full, 0)
        XCTAssertTrue(toggled.isEmpty)
        XCTAssertEqual(batches, [[.screenshots]], "only the category whose options changed")

        m = make(); full = 0; batches = []
        m.setEnabled(.installers, true)
        m.installersStaleDays = 3
        m.screenshotsMinAgeDays = 5
        m.save()
        XCTAssertEqual(batches.count, 1, "one scan for everything this save needs")
        XCTAssertEqual(Set(batches[0]), [.installers, .screenshots])

        m = make(); full = 0; toggled = []; batches = []
        m.setShowMenuBarIcon(false)
        m.save()
        XCTAssertEqual(full, 0)
        XCTAssertTrue(toggled.isEmpty && batches.isEmpty, "no rescan for a setting that does not affect the scan")
    }

    /// The popup saves each change at once; its rescans wait for one flush when it closes.
    func testAutoSaveWritesAtOnceAndRescansOnClose() {
        let m = draft()
        m.autoSave = true
        var full = 0
        var batches: [[Category]] = []
        m.onScanSettingsSaved = { full += 1 }
        m.onRescanCategories = { batches.append($0) }
        m.worktreeIdleDays = 1
        m.worktreeIdleDays = 12
        XCTAssertEqual(real.worktreeIdleDays, 12, "saved at once")
        XCTAssertFalse(m.hasChanges)
        XCTAssertTrue(batches.isEmpty, "no scan per keystroke")
        m.staleDays = 4
        m.flushRescans()
        XCTAssertEqual(full, 0)
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(Set(batches[0]), Set([.worktrees, .simulators, .sessions, .build, .agentData]).intersection(real.enabledCategories))
        m.flushRescans()
        XCTAssertEqual(batches.count, 1, "nothing owed twice")
        m.addFolder("/tmp/projects-\(UUID().uuidString)", source: .manual)
        m.flushRescans()
        XCTAssertEqual(full, 1, "new folders: everything")
    }

    /// Gated settings still ask in the draft, and are written only by Save.
    func testConfirmationWritesToTheDraft() {
        let m = draft()
        m.environment = AppEnvironment(bundleID: "app.chind.AgentSweeper", info: [:], environment: [:])
        m.setAutoClean(true)
        XCTAssertEqual(m.pending, .autoClean)
        m.acknowledged = true
        m.confirmPending()
        XCTAssertTrue(m.autoCleanEnabled)
        XCTAssertFalse(real.autoCleanEnabled)
        m.save()
        XCTAssertTrue(real.autoCleanEnabled)
    }

    /// Turned on from the menu bar: confirming saves that one setting at once (the menu shows it on),
    /// while other unsaved edits on the page stay a draft. Cancel saves nothing.
    func testConfirmFromTheMenuSavesOnlyAutoClean() {
        let m = draft()
        m.environment = AppEnvironment(bundleID: "app.chind.AgentSweeper", info: [:], environment: [:])
        var saved = 0
        m.onSaved = { saved += 1 }
        m.staleDays = 12                    // an unsaved edit already on the page
        m.setAutoClean(true)
        m.saveOnConfirm = .autoClean
        m.acknowledged = true
        m.confirmPending()
        XCTAssertTrue(real.autoCleanEnabled, "saved at once")
        XCTAssertEqual(saved, 1)
        XCTAssertNotEqual(real.staleDays, 12, "the other edit is still a draft")
        XCTAssertEqual(m.changedKeys, [SettingsKey.staleDays])
        XCTAssertNil(m.saveOnConfirm)

        real.autoCleanEnabled = false
        m.adoptSaved([SettingsKey.autoCleanEnabled])
        m.setAutoClean(true)
        m.saveOnConfirm = .autoClean
        m.cancelPending()
        XCTAssertFalse(real.autoCleanEnabled)
        XCTAssertNil(m.saveOnConfirm)
    }

    /// Save writes only what the page changed: a change made from the menu bar meanwhile is kept.
    func testSaveKeepsChangesMadeElsewhere() {
        let m = draft()
        m.staleDays = 12
        real.launchAtLogin = false          // menu bar, while the page has unsaved edits
        m.save()
        XCTAssertFalse(real.launchAtLogin)
        XCTAssertEqual(real.staleDays, 12)
    }

    /// Review R1: turning auto clean off from the menu while the draft holds an unsaved "on" must
    /// not be undone by a later Save of something else.
    func testMenuChangeIsNotUndoneBySave() {
        let m = draft()
        m.environment = AppEnvironment(bundleID: "app.chind.AgentSweeper", info: [:], environment: [:])
        m.setAutoClean(true)
        m.acknowledged = true
        m.confirmPending()                  // draft: on, unsaved
        m.staleDays = 12                    // another unsaved edit
        real.autoCleanEnabled = false       // menu bar: off
        m.adoptSaved([SettingsKey.autoCleanEnabled])
        XCTAssertFalse(m.autoCleanEnabled)
        m.save()
        XCTAssertFalse(real.autoCleanEnabled)
        XCTAssertEqual(real.staleDays, 12)
    }

    /// SPEC §15.7: the six keys follow the draft like the rest, clamped, and rescan no disk category.
    func testRunningProcessSettingsStayInTheDraftUntilSave() {
        for k in [SettingsKey.processesEnabled, SettingsKey.processesIdleHours, SettingsKey.processesStuckMinutes,
                  SettingsKey.memoryAlerts, SettingsKey.batteryAlerts, SettingsKey.batteryRecheckMinutes] {
            XCTAssertTrue(SettingsKey.editable.contains(k), k)
            XCTAssertTrue(SettingsModel.categoriesAffected(by: k).isEmpty, k)
        }
        real.batteryAlerts = false
        let m = draft()
        var notifications = 0, full = 0
        var batches: [[Category]] = []
        m.onNeedsNotifications = { notifications += 1 }
        m.onScanSettingsSaved = { full += 1 }
        m.onRescanCategories = { batches.append($0) }

        m.processesEnabled = false
        m.processesIdleHours = 100
        m.processesStuckMinutes = 2
        m.batteryAlerts = true
        m.batteryRecheckMinutes = 60
        XCTAssertEqual(m.processesIdleHours, 72, "the draft clamps too")
        XCTAssertEqual(m.processesStuckMinutes, 5)
        XCTAssertEqual(Set(m.changedKeys), [SettingsKey.processesEnabled, SettingsKey.processesIdleHours,
                                            SettingsKey.processesStuckMinutes, SettingsKey.batteryAlerts,
                                            SettingsKey.batteryRecheckMinutes])
        XCTAssertTrue(real.processesEnabled, "nothing written yet")
        XCTAssertEqual(real.processesIdleHours, 6)
        XCTAssertEqual(notifications, 0, "no permission prompt before Save")

        m.save()
        XCTAssertFalse(m.hasChanges)
        XCTAssertFalse(real.processesEnabled)
        XCTAssertEqual(real.processesIdleHours, 72)
        XCTAssertEqual(real.processesStuckMinutes, 5)
        XCTAssertTrue(real.batteryAlerts)
        XCTAssertEqual(real.batteryRecheckMinutes, 60)
        XCTAssertEqual(notifications, 1, "battery alerts turned on: ask for notifications")
        XCTAssertEqual(full, 0)
        XCTAssertTrue(batches.isEmpty, "no disk category is rescanned")

        m.processesIdleHours = 12
        m.discard()
        XCTAssertEqual(m.processesIdleHours, 72, "Discard restores the saved value")
    }

    func testReloadPicksUpOutsideChangesOnlyWhenClean() {
        let m = draft()
        real.launchAtLogin = false
        m.reloadIfUnchanged()
        XCTAssertFalse(m.launchAtLogin)

        m.staleDays = 12
        real.showMenuBarIcon = false
        m.reloadIfUnchanged()
        XCTAssertEqual(m.staleDays, 12, "unsaved edits are not dropped")
    }

    func testDraftNeverTouchesStandardDefaults() {
        let key = SettingsKey.staleDays
        let before = UserDefaults.standard.object(forKey: key) as? Int
        let m = SettingsModel(draftOf: real)
        m.staleDays = 77
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Int, before)
    }
}
