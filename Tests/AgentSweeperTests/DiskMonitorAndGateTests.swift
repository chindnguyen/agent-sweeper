import XCTest

/// SPEC §9 disk alerts (thresholds, 2 GB re-arm) and SPEC §8 checkbox gates (screen 15, alerts).
@MainActor
final class DiskMonitorAndGateTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000
    private var suite: UserDefaults!

    override func setUp() { suite = UserDefaults(suiteName: "DiskMonitorAndGateTests-\(UUID().uuidString)") }
    override func tearDown() { L10n.override = nil }

    private func reading(_ free: Int64, mount: String = "/") -> VolumeReading {
        VolumeReading(mount: mount, name: mount == "/" ? "Macintosh HD" : "External", freeBytes: free * gb, totalBytes: 995 * gb)
    }

    // MARK: Tracker

    func testLevels() {
        XCTAssertEqual(DiskLevel.of(freeBytes: 31 * gb, warnGB: 30, criticalGB: 10), .normal)
        XCTAssertEqual(DiskLevel.of(freeBytes: 30 * gb, warnGB: 30, criticalGB: 10), .normal)
        XCTAssertEqual(DiskLevel.of(freeBytes: 29 * gb, warnGB: 30, criticalGB: 10), .warning)
        XCTAssertEqual(DiskLevel.of(freeBytes: 9 * gb, warnGB: 30, criticalGB: 10), .critical)
    }

    func testCrossingNotifiesOnceUntilBackAboveThresholdPlusTwo() {
        var t = DiskAlertTracker()
        XCTAssertNil(t.update(reading(40), warnGB: 30, criticalGB: 10))
        XCTAssertEqual(t.update(reading(20), warnGB: 30, criticalGB: 10)?.level, .warning)
        XCTAssertNil(t.update(reading(19), warnGB: 30, criticalGB: 10), "same level: no repeat")
        XCTAssertNil(t.update(reading(31), warnGB: 30, criticalGB: 10), "above 30 but below 32: not re-armed")
        XCTAssertNil(t.update(reading(29), warnGB: 30, criticalGB: 10), "still not re-armed")
        XCTAssertNil(t.update(reading(32), warnGB: 30, criticalGB: 10), "32 GB re-arms")
        XCTAssertEqual(t.update(reading(29), warnGB: 30, criticalGB: 10)?.level, .warning)
        // Worsening to critical notifies again.
        let crit = t.update(reading(8), warnGB: 30, criticalGB: 10)
        XCTAssertEqual(crit, DiskAlertEvent(level: .critical, mount: "/", volume: "Macintosh HD", freeBytes: 8 * gb, thresholdGB: 10))
        XCTAssertNil(t.update(reading(11), warnGB: 30, criticalGB: 10))
        XCTAssertNil(t.update(reading(9), warnGB: 30, criticalGB: 10), "11 < 12: critical not re-armed")
        XCTAssertNil(t.update(reading(13), warnGB: 30, criticalGB: 10), "back to warning level: already notified")
        XCTAssertEqual(t.update(reading(9), warnGB: 30, criticalGB: 10)?.level, .critical)
        // Volumes are tracked separately.
        XCTAssertEqual(t.update(reading(25, mount: "/Volumes/External"), warnGB: 30, criticalGB: 10)?.volume, "External")
    }

    func testMonitorCheckUsesWatchedVolumesAndSettings() {
        let s = AppSettings(defaults: suite)
        s.projectFolders = [ProjectFolder(path: "/Volumes/External/code", source: .auto, bookmark: nil)]
        var free: [String: Int64] = ["/": 20, "/Volumes/External": 51]
        let m = DiskMonitor(settings: s) { mount in free[mount].map { self.reading($0, mount: mount) } }
        XCTAssertEqual(m.watchedMounts, ["/", "/Volumes/External"], "default: startup + project volumes")
        var events: [DiskAlertEvent] = []
        var checked = 0
        m.onEvent = { events.append($0) }
        m.onChecked = { _ in checked += 1 }
        m.check()
        XCTAssertEqual(events.map(\.level), [.warning])
        XCTAssertEqual(m.level, .warning)
        XCTAssertEqual(m.worst?.mount, "/")
        m.check()
        XCTAssertEqual(events.count, 1, "cooldown: no second notification")
        XCTAssertEqual(checked, 2, "auto clean is evaluated after every check")

        free["/"] = 5
        m.check()
        XCTAssertEqual(events.last?.level, .critical)
        XCTAssertEqual(m.level, .critical)

        // Alerts off: no notification, normal color.
        s.alertsEnabled = false
        free["/Volumes/External"] = 1
        m.check()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(m.level, .normal)
        // Only the volumes chosen in settings.
        s.alertsVolumes = ["/Volumes/External"]
        XCTAssertEqual(m.watchedMounts, ["/Volumes/External"])
        XCTAssertFalse(m.isRunning, "no timer until start()")
    }

    /// Opening the menu re-reads free space for display without notifying anything.
    func testRefreshReadingsUpdatesWithoutAlerts() {
        let s = AppSettings(defaults: UserDefaults(suiteName: "disk-\(UUID().uuidString)")!)
        var free: Int64 = 9
        let m = DiskMonitor(settings: s) { mount in self.reading(free, mount: mount) }
        var events = 0, checks = 0
        m.onEvent = { _ in events += 1 }
        m.onChecked = { _ in checks += 1 }
        m.check()
        let before = events
        free = 28
        m.refreshReadings()
        XCTAssertEqual(m.readings.first?.freeBytes, self.reading(28, mount: "/").freeBytes)
        XCTAssertEqual(events, before)
        XCTAssertEqual(checks, 1, "no auto-clean evaluation from a display refresh")
    }

    /// Only a volume that holds something to clean can start a low-space run.
    func testLowSpaceCountsOnlyVolumesWithSomethingToClean() {
        let all = [reading(200, mount: "/"), reading(5, mount: "/Volumes/Backup")]
        XCTAssertEqual(DiskMonitor.cleanable(all, home: "/Users/me", itemPaths: ["/Users/me/.npm/_cacache"]).map(\.mount), ["/"])
        XCTAssertEqual(DiskMonitor.cleanable(all, home: "/Users/me", itemPaths: []).map(\.mount), ["/"], "before the first scan")
        XCTAssertEqual(DiskMonitor.cleanable(all, home: "/Users/me", itemPaths: ["/Volumes/Backup/app/build/dd"]).map(\.mount),
                       ["/", "/Volumes/Backup"])
        XCTAssertTrue(DiskMonitor.cleanable([all[1]], home: "/Users/me", itemPaths: []).isEmpty, "startup disk not watched")
    }

    func testBlockedNotificationsAreReportedOnlyWhenCleaningNeedsThem() {
        let m = model(AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:]))
        m.notificationsBlocked = true
        XCTAssertFalse(m.autoCleanBlocked, "automatic cleaning is off")
        m.settings.autoCleanEnabled = true
        XCTAssertTrue(m.autoCleanBlocked)
        m.notificationsBlocked = false
        XCTAssertFalse(m.autoCleanBlocked)
    }

    func testDiskNotificationWording() {
        L10n.override = .en
        let prod = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:])
        let w = AppNotification.disk(DiskAlertEvent(level: .warning, mount: "/", volume: "Macintosh HD", freeBytes: 20 * gb, thresholdGB: 30),
                                     safeBytes: 30_200_000_000, environment: prod)
        XCTAssertEqual(w.title, "Macintosh HD has 20 GB left")
        XCTAssertEqual(w.body, "Below the 30 GB threshold. 30.2 GB can be cleaned safely right now.")
        XCTAssertEqual(w.actions.map(\.id), [.cleanSafe, .open])
        L10n.override = .vi
        let c = AppNotification.disk(DiskAlertEvent(level: .critical, mount: "/", volume: "Macintosh HD", freeBytes: 8 * gb, thresholdGB: 10),
                                     safeBytes: nil, environment: prod)
        XCTAssertEqual(c.kind, .diskCritical)
        XCTAssertEqual(c.title, "Macintosh HD chỉ còn 8 GB")
    }

    // MARK: Gates (screen 15 and the alerts)

    private func model(_ env: AppEnvironment? = nil) -> SettingsModel {
        let m = SettingsModel(settings: AppSettings(defaults: suite), systemLanguage: { .en }, systemIsDark: { true },
                              volumeFree: { _ in nil }, volumeName: { _ in nil })
        if let env { m.environment = env }
        return m
    }

    func testScreen15ConfirmIsLockedUntilTheBoxIsTicked() {
        let m = model()
        var rescheduled = 0
        var askedPermission = 0
        m.onAutoCleanChanged = { rescheduled += 1 }
        m.onNeedsNotifications = { askedPermission += 1 }
        m.setAutoClean(true)
        XCTAssertEqual(m.pending, .autoClean)
        XCTAssertFalse(m.acknowledged)
        XCTAssertFalse(m.canConfirmPending)
        m.confirmPending()   // button is disabled; even a stray call writes nothing
        XCTAssertFalse(m.autoCleanEnabled)
        XCTAssertEqual(m.pending, .autoClean)
        m.acknowledged = true
        XCTAssertTrue(m.canConfirmPending)
        m.confirmPending()
        XCTAssertTrue(m.autoCleanEnabled)
        XCTAssertNil(m.pending)
        XCTAssertEqual(rescheduled, 1)
        XCTAssertEqual(askedPermission, 1, "permission is asked when auto clean is turned on, not at launch")

        // A new confirmation starts unticked.
        m.setAutoCleaned(.simulators, true)
        XCTAssertEqual(m.pending, .autoCleanSimulators)
        XCTAssertFalse(m.acknowledged)
        XCTAssertFalse(m.canConfirmPending)
        m.cancelPending()
        XCTAssertFalse(m.isAutoCleaned(.simulators))
    }

    func testEveryGateHasACheckboxAndConsequences() {
        L10n.override = .vi
        for g in [GatedSetting.deleteMergedBranches, .autoClean, .autoCleanWorktrees, .autoCleanSimulators] {
            XCTAssertTrue(g.acknowledgement.hasPrefix("Tôi hiểu"), g.acknowledgement)
            XCTAssertFalse(g.confirmTitle.isEmpty)
            if g != .autoClean { XCTAssertFalse(g.consequences.isEmpty, "\(g)") }
        }
        let m = model()
        m.setDeleteMergedBranches(true)
        m.confirmPending()
        XCTAssertFalse(m.deleteMergedBranches)
        m.acknowledged = true
        m.confirmPending()
        XCTAssertTrue(m.deleteMergedBranches)
    }

    func testDevBuildLocksTheAutoCleanSwitch() {
        L10n.override = .en
        let dev = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [:], environment: [:])
        let m = model(dev)
        XCTAssertTrue(m.autoCleanLocked)
        XCTAssertFalse(m.autoCleanLockReason.isEmpty)
        m.setAutoClean(true)
        XCTAssertNil(m.pending, "the dev build never opens screen 15 to turn it on")
        // Even if the stored value is on (copied defaults), the dev build reports it off.
        m.settings.autoCleanEnabled = true
        XCTAssertFalse(m.autoCleanEnabled)
        m.pending = .autoClean
        m.acknowledged = true
        XCTAssertFalse(m.canConfirmPending)
    }

    func testScreen15CopyFollowsSettings() {
        L10n.override = .vi
        let m = model()
        m.setFreeBelow(enabled: true, gb: 30)
        m.setReclaimAbove(enabled: true, gb: 10)
        XCTAssertEqual(AutoCleanCopy.subtitle(m),
                       "Agent Sweeper sẽ tự xoá mà không hỏi lại từng lần, khi ổ còn dưới 30 GB hoặc khi dọn được hơn 10 GB.")
        XCTAssertEqual(AutoCleanCopy.willDelete(m), ["Cache & gói tải về, trừ app đang mở", "Build cache Xcode", "Chỉ mục An toàn"])
        m.autoCleanableBytes = { 25_900_000_000 }
        XCTAssertEqual(AutoCleanCopy.rightNow(m), "Hiện tại: 25,9 GB")
    }
}
