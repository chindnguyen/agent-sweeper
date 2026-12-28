import XCTest

/// Settings window and onboarding logic (screens 5, 6, 16) on a throwaway UserDefaults suite.
@MainActor
final class SettingsModelTests: XCTestCase {
    var suite: UserDefaults!
    var suiteName = ""
    var env: TestEnv!
    var loginCalls: [Bool] = []

    override func setUpWithError() throws {
        suiteName = "AgentSweeperTests.settings." + UUID().uuidString
        suite = UserDefaults(suiteName: suiteName)
        env = try TestEnv()
        loginCalls = []
    }

    override func tearDown() {
        suite.removePersistentDomain(forName: suiteName)
        env.cleanup()
        L10n.defaults = .standard
        L10n.override = nil
    }

    private func model() -> SettingsModel {
        SettingsModel(settings: AppSettings(defaults: suite), systemLanguage: { .en }, systemIsDark: { true },
                      applyLaunchAtLogin: { [unowned self] in self.loginCalls.append($0) },
                      volumeFree: { $0 == "/" ? 20_000_000_000 : 51_000_000_000 },
                      volumeName: { $0 == "/" ? "Macintosh HD" : ($0 as NSString).lastPathComponent })
    }

    func testDefaultsMatchSpec() {
        let m = model()
        XCTAssertEqual(m.language, .system)
        XCTAssertEqual(m.appearance, .system)
        XCTAssertEqual(m.worktreeIdleDays, 7)
        XCTAssertEqual(m.staleDays, 30)
        XCTAssertTrue(Category.agentCategories.allSatisfy(m.isEnabled))
        XCTAssertFalse(Category.fileCategories.contains(where: m.isEnabled))
        XCTAssertFalse(m.deleteMergedBranches)
        XCTAssertTrue(m.launchAtLogin)
        XCTAssertTrue(m.showMenuBarIcon)
        XCTAssertFalse(m.autoCleanEnabled, "auto clean is off by default")
        XCTAssertEqual(m.freeBelowGB, 30)
        XCTAssertEqual(m.reclaimAboveGB, 10)
        XCTAssertNil(m.schedule)
        XCTAssertEqual(m.graceSeconds, 60)
        XCTAssertEqual(SettingsModel.autoCleanChoices.filter(m.isAutoCleaned), [.caches, .build])
        XCTAssertTrue(m.alertsEnabled)
        XCTAssertEqual(m.warnBelowGB, 30)
        XCTAssertEqual(m.criticalBelowGB, 10)
        // Running processes & battery (SPEC §15.7)
        XCTAssertTrue(m.processesEnabled)
        XCTAssertEqual(m.processesIdleHours, 6)
        XCTAssertEqual(m.processesStuckMinutes, 30)
        XCTAssertTrue(m.memoryAlerts)
        XCTAssertTrue(m.batteryAlerts)
        XCTAssertEqual(m.batteryRecheckMinutes, 30)
        XCTAssertNil(m.batteryAlertsHint)
    }

    /// SPEC §15.7 ranges: a value outside is clamped when written and when read back.
    func testRunningProcessNumbersAreClamped() {
        let m = model()
        m.processesIdleHours = 0
        XCTAssertEqual(m.processesIdleHours, 1)
        m.processesIdleHours = 500
        XCTAssertEqual(m.processesIdleHours, 72)
        XCTAssertEqual(suite.integer(forKey: SettingsKey.processesIdleHours), 72, "stored clamped")
        m.processesStuckMinutes = 1
        XCTAssertEqual(m.processesStuckMinutes, 5)
        m.processesStuckMinutes = 241
        XCTAssertEqual(m.processesStuckMinutes, 240)
        m.batteryRecheckMinutes = 9
        XCTAssertEqual(m.batteryRecheckMinutes, 10)
        m.batteryRecheckMinutes = 121
        XCTAssertEqual(m.batteryRecheckMinutes, 120)
        m.batteryRecheckMinutes = 45
        XCTAssertEqual(suite.integer(forKey: SettingsKey.batteryRecheckMinutes), 45, "in range: kept as typed")

        // A value written outside the app (defaults write) is clamped when read.
        suite.set(-3, forKey: SettingsKey.processesIdleHours)
        suite.set(10_000, forKey: SettingsKey.processesStuckMinutes)
        suite.set("abc", forKey: SettingsKey.batteryRecheckMinutes)
        XCTAssertEqual(m.processesIdleHours, 1)
        XCTAssertEqual(m.processesStuckMinutes, 240)
        XCTAssertEqual(m.batteryRecheckMinutes, 10)
    }

    func testBatteryAlertsNeedRunningProcesses() {
        let m = model()
        var notifications = 0
        m.onNeedsNotifications = { notifications += 1 }
        m.processesEnabled = false
        XCTAssertFalse(m.settings.batteryAlertsActive)
        XCTAssertNotNil(m.batteryAlertsHint, "the switch says why it does nothing")
        m.batteryAlerts = false
        XCTAssertNil(m.batteryAlertsHint)
        XCTAssertEqual(notifications, 0)
        m.batteryAlerts = true
        XCTAssertEqual(notifications, 1, "turning it on asks for notification permission")
        m.processesEnabled = true
        XCTAssertTrue(m.settings.batteryAlertsActive)
        XCTAssertNil(m.batteryAlertsHint)
    }

    func testRunningTabStaysHiddenUntilTheFeatureShips() {
        XCTAssertTrue(SettingsTab.allCases.contains(.running))
        XCTAssertEqual(SettingsTab.shown.contains(.running), RunningProcesses.isBuilt)
        XCTAssertEqual(SettingsTab.shown.filter { $0 != .running }, [.general, .automatic, .files])
    }

    func testChangesAreWrittenToUserDefaultsAtOnce() {
        let m = model()
        m.language = .vi
        m.appearance = .light
        m.worktreeIdleDays = 14
        m.staleDays = 0
        m.setEnabled(.simulators, false)
        XCTAssertEqual(suite.string(forKey: SettingsKey.language), "vi")
        XCTAssertEqual(suite.string(forKey: SettingsKey.appearance), "light")
        XCTAssertEqual(suite.integer(forKey: SettingsKey.worktreeIdleDays), 14)
        XCTAssertEqual(suite.integer(forKey: SettingsKey.staleDays), 1, "clamped to at least 1 day")
        XCTAssertFalse((suite.stringArray(forKey: SettingsKey.enabledCategories) ?? []).contains("simulators"))
    }

    func testLanguageChangeSwitchesStringsWithoutRestart() {
        L10n.defaults = suite
        let m = model()
        m.language = .en
        XCTAssertEqual(SettingsTab.general.title, "General")
        XCTAssertEqual(m.languageTitle(.system), "Match system (English)")
        m.language = .vi
        XCTAssertEqual(SettingsTab.general.title, "Chung")
        XCTAssertEqual(m.languageTitle(.system), "Theo hệ thống (English)")
        XCTAssertEqual(m.appearanceTitle(.system), "Theo hệ thống (Tối)")
        XCTAssertEqual(m.languageTitle(.vi), "Tiếng Việt")
    }

    func testGatedSettingsNeedConfirmation() {
        let m = model()
        m.setDeleteMergedBranches(true)
        XCTAssertEqual(m.pending, .deleteMergedBranches)
        XCTAssertFalse(m.deleteMergedBranches, "nothing written before the OK")
        m.cancelPending()
        XCTAssertFalse(m.deleteMergedBranches)

        m.setAutoClean(true)
        XCTAssertFalse(m.autoCleanEnabled)
        m.acknowledged = true
        m.confirmPending()
        XCTAssertTrue(m.autoCleanEnabled)
        m.setAutoClean(false)
        XCTAssertNil(m.pending, "turning off never asks")
        XCTAssertFalse(m.autoCleanEnabled)

        m.setAutoCleaned(.worktrees, true)
        XCTAssertEqual(m.pending, .autoCleanWorktrees)
        XCTAssertFalse(m.isAutoCleaned(.worktrees))
        m.acknowledged = true
        m.confirmPending()
        XCTAssertTrue(m.isAutoCleaned(.worktrees))
        m.setAutoCleaned(.simulators, true)
        XCTAssertEqual(m.pending, .autoCleanSimulators)
        m.cancelPending()
        XCTAssertFalse(m.isAutoCleaned(.simulators))
        m.setAutoCleaned(.caches, false)
        XCTAssertNil(m.pending)
        XCTAssertFalse(m.isAutoCleaned(.caches))
    }

    func testScreenshotAutoTrashNeedsConfirmationAndHints() {
        L10n.override = .en
        let m = model()
        XCTAssertFalse(m.screenshotsAutoTrash, "off by default")
        XCTAssertEqual(m.screenshotsAutoTrashHint, "Turn on automatic cleaning above first.", "said while off too: the switch is locked")
        XCTAssertFalse(m.screenshotsAutoTrashBlocked, "nothing is blocked while it is off")
        XCTAssertEqual(m.screenshotsAutoTrashStatus, "Off · old screenshots wait for you")
        m.setScreenshotsAutoTrash(true)
        XCTAssertEqual(m.pending, .screenshotsAutoTrash)
        XCTAssertFalse(m.screenshotsAutoTrash, "nothing written before the OK")
        XCTAssertFalse(m.canConfirmPending, "locked until the box is ticked")
        XCTAssertFalse(GatedSetting.screenshotsAutoTrash.isDestructive, "Trash, not delete")
        XCTAssertTrue(GatedSetting.screenshotsAutoTrash.message.contains("never deleted outright"))
        m.cancelPending()
        XCTAssertFalse(m.screenshotsAutoTrash)

        m.setScreenshotsAutoTrash(true)
        m.acknowledged = true
        m.confirmPending()
        XCTAssertTrue(m.screenshotsAutoTrash)
        XCTAssertEqual(m.screenshotsAutoTrashHint, "Turn on automatic cleaning above first.")
        XCTAssertTrue(m.screenshotsAutoTrashBlocked)
        XCTAssertEqual(m.screenshotsAutoTrashStatus, "On, but screenshots are not scanned: nothing moves")
        m.setEnabled(.screenshots, true)
        XCTAssertEqual(m.screenshotsAutoTrashHint, "Turn on automatic cleaning above first.")
        XCTAssertTrue(m.screenshotsAutoTrashBlocked)
        XCTAssertEqual(m.screenshotsAutoTrashStatus, "On, but automatic cleaning is off: nothing moves")
        m.setAutoClean(true); m.acknowledged = true; m.confirmPending()
        XCTAssertNil(m.screenshotsAutoTrashHint)
        XCTAssertFalse(m.screenshotsAutoTrashBlocked)
        m.setEnabled(.screenshots, false)
        XCTAssertEqual(m.screenshotsAutoTrashHint, "Has no effect: screenshots are not scanned. Turn that on in Settings › Your files.")
        XCTAssertTrue(m.screenshotsAutoTrashBlocked)
        m.setEnabled(.screenshots, true)
        XCTAssertEqual(m.screenshotsAutoTrashStatus, "On · safe screenshots only, when automatic cleaning runs")
        XCTAssertTrue(m.settings.effectiveAutoCleanCategories.contains(.screenshots))
        XCTAssertFalse(m.isAutoCleaned(.screenshots), "not one of the category checkboxes")

        m.setScreenshotsAutoTrash(false)
        XCTAssertNil(m.pending, "turning off never asks")
        XCTAssertFalse(m.screenshotsAutoTrash)
        XCTAssertFalse(m.settings.effectiveAutoCleanCategories.contains(.screenshots))

        // Dev build: shown off and locked, nothing to confirm.
        let d = model()
        d.environment = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [:], environment: [:])
        d.setScreenshotsAutoTrash(true)
        XCTAssertNil(d.pending)
        XCTAssertFalse(d.screenshotsAutoTrash)
        XCTAssertEqual(d.screenshotsAutoTrashHint, d.autoCleanLockReason)
        XCTAssertEqual(d.screenshotsAutoTrashStatus, d.autoCleanLockReason)
    }

    /// The options are locked while automatic cleaning is off, never reset.
    func testTurningAutoCleanOffKeepsItsOptions() {
        let m = model()
        m.setAutoClean(true); m.acknowledged = true; m.confirmPending()
        m.setFreeBelow(enabled: true, gb: 42)
        m.setReclaimAbove(enabled: false)
        m.setSchedule(.daily)
        m.setAutoCleaned(.build, false)
        m.setScreenshotsAutoTrash(true); m.acknowledged = true; m.confirmPending()
        for on in [false, true] {
            m.setAutoClean(on)
            if on { m.acknowledged = true; m.confirmPending() }
            XCTAssertEqual(m.autoCleanEnabled, on)
            XCTAssertEqual(m.freeBelowGB, 42)
            XCTAssertNil(m.reclaimAboveGB)
            XCTAssertEqual(m.schedule, .daily)
            XCTAssertTrue(m.isAutoCleaned(.caches))
            XCTAssertFalse(m.isAutoCleaned(.build))
            XCTAssertTrue(m.screenshotsAutoTrash)
        }
    }

    func testSessionsAndAgentDataAreNeverAutoCleaned() {
        let m = model()
        m.setAutoCleaned(.sessions, true)
        m.setAutoCleaned(.agentData, true)
        XCTAssertFalse(m.isAutoCleaned(.sessions))
        XCTAssertFalse(m.isAutoCleaned(.agentData))
    }

    func testAutoCleanConditionsAndSchedule() {
        let m = model()
        m.setFreeBelow(enabled: false)
        XCTAssertNil(m.freeBelowGB)
        m.setFreeBelow(enabled: true)
        XCTAssertEqual(m.freeBelowGB, 30)
        m.setReclaimAbove(enabled: true, gb: 25)
        XCTAssertEqual(m.reclaimAboveGB, 25)
        m.setSchedule(.weeklySunday)
        XCTAssertEqual(suite.string(forKey: SettingsKey.autoCleanSchedule), "weekly:sun@02:00")
        m.setSchedule(nil)
        XCTAssertNil(m.schedule)
    }

    func testProjectFoldersAddRemoveAndDeduplicate() throws {
        let m = model()
        let a = try env.mkdir(env.home + "/src")
        XCTAssertTrue(m.addFolder(a, source: .manual))
        XCTAssertFalse(m.addFolder(a + "/", source: .auto), "same folder once")
        XCTAssertEqual(m.folders.map(\.path), [a])
        XCTAssertEqual(m.folderRows.first?.accessible, true)
        m.addFolder("/Volumes/Unplugged-\(UUID().uuidString)", source: .manual)
        XCTAssertEqual(m.folderRows.last?.accessible, false)
        XCTAssertEqual(m.folderMeta(m.folderRows.last!), L("not reachable"))
        m.removeFolder(a)
        XCTAssertEqual(m.folders.count, 1)
    }

    func testSuggestionsSkipFoldersAlreadyListed() throws {
        let m = model()
        let a = try env.mkdir(env.home + "/src")
        m.addFolder(a, source: .manual)
        m.setSuggestions(FolderSuggester.Result(suggestions: [
            .init(path: a, repoCount: 3, sessions: ["Claude Code": 4], totalSessions: 4, recommended: true, accessible: true),
            .init(path: env.home + "/other", repoCount: 1, sessions: [:], totalSessions: 0, recommended: false, accessible: true),
        ], skipped: [:]))
        XCTAssertEqual(m.suggestions.map(\.path), [env.home + "/other"])
        m.addFolder(env.home + "/other", source: .auto)
        XCTAssertTrue(m.suggestions.isEmpty)
        XCTAssertEqual(m.folders.last?.source, .auto)
    }

    func testLaunchAtLoginIsApplied() {
        let m = model()
        m.setLaunchAtLogin(false)
        XCTAssertEqual(loginCalls, [false])
        XCTAssertFalse(m.launchAtLogin)
    }

    func testWatchedVolumesAndAlertStatus() {
        let m = model()
        m.addFolder("/Volumes/TESTDATA-not-mounted/sources", source: .auto)
        XCTAssertEqual(m.volumeChoices.map(\.name), ["Macintosh HD", "TESTDATA-not-mounted"])
        XCTAssertTrue(m.volumeChoices.allSatisfy(m.isWatched), "empty setting = every default volume")
        // 20 GB free on the startup disk: under the 30 GB warning, above the 10 GB critical threshold.
        let s = try? XCTUnwrap(m.alertStatus)
        XCTAssertEqual(s?.volume, "Macintosh HD")
        XCTAssertEqual(s?.critical, false)
        m.setWatched(m.volumeChoices[0], false)
        XCTAssertEqual(suite.stringArray(forKey: SettingsKey.alertsVolumes), ["/Volumes/TESTDATA-not-mounted"])
        XCTAssertNil(m.alertStatus, "the other disk has 51 GB")
        m.criticalBelowGB = 60
        m.warnBelowGB = 80
        XCTAssertEqual(m.alertStatus?.critical, true)
    }

    // MARK: Onboarding

    func testOnboardingWritesChoicesOnFinish() throws {
        let sm = model()
        let o = OnboardingModel(settings: sm)
        let rec = try env.mkdir(env.home + "/Developer")
        o.setResult(FolderSuggester.Result(suggestions: [
            .init(path: rec, repoCount: 45, sessions: ["Claude Code": 321, "Cursor": 57], totalSessions: 378, recommended: true, accessible: true),
            .init(path: env.home + "/Other", repoCount: 2, sessions: ["Windsurf": 3], totalSessions: 3, recommended: false, accessible: true),
        ], skipped: [env.home + "/Sites": "no repo"]))
        XCTAssertEqual(o.selected, [rec], "recommended folder starts ticked")
        let extra = try env.mkdir(env.home + "/manual")
        o.addManual(extra)
        o.toggle(.sessions)
        o.showMenuBarIcon = false
        o.launchAtLogin = false

        var finished = false
        o.step = 3
        o.next { finished = true }
        XCTAssertTrue(finished)
        let s = sm.settings
        XCTAssertEqual(s.projectFolders.map(\.path), [rec, extra])
        XCTAssertEqual(s.projectFolders.map(\.source), [.auto, .manual])
        XCTAssertFalse(s.enabledCategories.contains(.sessions))
        XCTAssertFalse(s.showMenuBarIcon)
        XCTAssertFalse(s.launchAtLogin)
        XCTAssertEqual(loginCalls, [false])
        XCTAssertTrue(s.onboardingCompleted)
        XCTAssertFalse(s.autoCleanEnabled, "onboarding never turns on auto clean")
    }

    func testOnboardingLanguageAndAppearanceApplyImmediately() {
        L10n.defaults = suite
        let o = OnboardingModel(settings: model())
        o.settings.language = .vi
        XCTAssertEqual(L("Continue"), "Tiếp tục")
        o.settings.appearance = .light
        XCTAssertEqual(Theme.palette(for: o.settings.appearance, systemIsDark: true), .light)
        o.settings.language = .en
        XCTAssertEqual(L("Continue"), "Continue")
    }

    func testOnboardingKeepsFoldersFrom1_0AndCopy() throws {
        let sm = model()
        let legacy = try env.mkdir(env.home + "/projects")
        sm.addFolder(legacy, source: .manual)
        let o = OnboardingModel(settings: sm)
        XCTAssertEqual(o.manual, [legacy])
        XCTAssertTrue(o.selected.contains(legacy))
        L10n.override = .vi
        let meta = OnboardingCopy.suggestionMeta(.init(path: "/x", repoCount: 45, sessions: ["Claude Code": 321, "Cursor": 57, "Windsurf": 3],
                                                       totalSessions: 381, recommended: true, accessible: true))
        XCTAssertEqual(meta, "45 repo · Claude Code 321 · Cursor 57 · Windsurf 3")
        XCTAssertEqual(OnboardingCopy.skippedNote(env.home + "/Sites", home: env.home),
                       "~/Sites có trên máy nhưng không chứa repo git nên không được gợi ý.")
        L10n.override = .en
        XCTAssertEqual(OnboardingCopy.skippedNote(env.home + "/Sites", home: env.home),
                       "~/Sites exists but holds no git repos, so it is not suggested.")
    }
}
