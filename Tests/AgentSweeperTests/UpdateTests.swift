import XCTest

final class ReleaseInfoTests: XCTestCase {
    let o = ReleaseInfo.origin
    let sha = String(repeating: "a1", count: 32)

    func json(version: String = "1.1.2", url: String? = nil, sha256: String? = nil, sumsURL: String? = nil,
              size: Int = 3_300_000) -> Data {
        let obj: [String: Any] = ["version": version, "url": url ?? "\(o)/releases/AgentSweeper-\(version).dmg",
                                  "sha256": sha256 ?? sha, "sha256Url": sumsURL ?? "\(o)/releases/SHA256SUMS-\(version).txt",
                                  "size": size]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    func testParsesTheFileReleaseBlobWrites() throws {
        let r = try XCTUnwrap(ReleaseInfo.parse(json()))
        XCTAssertEqual(r.version, "1.1.2")
        XCTAssertEqual(r.url.absoluteString, "\(o)/releases/AgentSweeper-1.1.2.dmg")
        XCTAssertEqual(r.size, 3_300_000)
    }

    /// A tampered or broken file can never send the user anywhere but the download store.
    func testRejectsAnythingOffOriginOrMalformed() {
        XCTAssertNil(ReleaseInfo.parse(json(url: "https://evil.example/AgentSweeper.dmg")))
        XCTAssertNil(ReleaseInfo.parse(json(url: "http://q5kljwp8sd6p0oml.public.blob.vercel-storage.com/releases/a.dmg")))
        XCTAssertNil(ReleaseInfo.parse(json(url: "\(o).evil.example/releases/a.dmg")))
        XCTAssertNil(ReleaseInfo.parse(json(url: "\(o)/releases/AgentSweeper.pkg")))
        XCTAssertNil(ReleaseInfo.parse(json(sumsURL: "https://evil.example/sums.txt")))
        XCTAssertNil(ReleaseInfo.parse(json(version: "1.2")))
        XCTAssertNil(ReleaseInfo.parse(json(version: "1.2.x")))
        XCTAssertNil(ReleaseInfo.parse(json(sha256: "abc")))
        XCTAssertNil(ReleaseInfo.parse(json(sha256: String(repeating: "A1", count: 32))))
        XCTAssertNil(ReleaseInfo.parse(json(size: 0)))
        XCTAssertNil(ReleaseInfo.parse(Data("<html>".utf8)))
    }

    func testVersionsCompareNumerically() {
        XCTAssertTrue(Version("1.10.0")! > Version("1.9.2")!)
        XCTAssertTrue(Version("2.0.0")! > Version("1.99.99")!)
        XCTAssertFalse(Version("1.1.1")! > Version("1.1.1")!)
        XCTAssertNil(Version("1.1"))
        XCTAssertNil(Version("v1.1.1"))
        XCTAssertNil(Version("1.1.1-beta"))
    }
}

private final class FakeDriver: UpdateDriver {
    var automaticallyChecks = false
    var automaticallyDownloads = false
    var checks = 0
    var installs = 0
    func checkForUpdates() { checks += 1 }
    func installDownloadedUpdate() { installs += 1 }
}

@MainActor
final class UpdateCheckerTests: XCTestCase {
    var settings: AppSettings!

    override func setUp() async throws {
        let suite = "UpdateCheckerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        settings = AppSettings(defaults: defaults)
    }

    func env(dev: Bool) -> AppEnvironment {
        dev ? AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [AppEnvironment.infoKey: "dev"], environment: [:])
            : AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [AppEnvironment.infoKey: "production"], environment: [:])
    }

    /// The switch in Settings drives Sparkle's daily check; the dev build never checks by itself.
    func testSwitchDrivesTheDailyCheck() {
        let c = UpdateChecker(settings: settings, environment: env(dev: false))
        let d = FakeDriver()
        c.attach(d)
        XCTAssertTrue(d.automaticallyChecks, "on by default")
        c.autoCheck = false
        XCTAssertFalse(d.automaticallyChecks)
        XCTAssertFalse(settings.updatesAutoCheck)

        let dev = UpdateChecker(settings: settings, environment: env(dev: true))
        settings.updatesAutoCheck = true
        let dd = FakeDriver()
        dev.attach(dd)
        XCTAssertFalse(dd.automaticallyChecks)
        XCTAssertFalse(dev.autoCheckAllowed)
    }

    func testResultsAndTheMenuRow() {
        let c = UpdateChecker(settings: settings, environment: env(dev: false), currentVersion: "1.1.4")
        XCTAssertFalse(c.canCheck, "no updater: Check Now is off")
        c.checkNow()
        let d = FakeDriver()
        c.attach(d)
        c.checkNow()
        XCTAssertEqual(d.checks, 1)
        c.found(version: "1.1.5")
        XCTAssertEqual(c.available, "1.1.5")
        XCTAssertEqual(c.status, .available("1.1.5"))
        XCTAssertNotNil(settings.updatesLastCheck)
        c.offerAvailable()
        XCTAssertEqual(d.checks, 2, "the menu row opens the update window")
        c.notFound()
        XCTAssertNil(c.available)
        c.failed()
        XCTAssertEqual(c.status, .failed)
    }

    /// "Download and install automatically" drives Sparkle's background download; off in the dev
    /// build unless it runs against a test feed, where it behaves like the release build.
    func testAutoInstallDrivesBackgroundDownloads() {
        let c = UpdateChecker(settings: settings, environment: env(dev: false))
        let d = FakeDriver()
        c.attach(d)
        XCTAssertTrue(d.automaticallyDownloads, "on by default")
        c.autoInstall = false
        XCTAssertFalse(d.automaticallyDownloads)
        XCTAssertFalse(settings.updatesAutoInstall)

        settings.updatesAutoInstall = true
        let dev = UpdateChecker(settings: settings, environment: env(dev: true))
        let dd = FakeDriver()
        dev.attach(dd)
        XCTAssertFalse(dd.automaticallyDownloads)
        XCTAssertFalse(dd.automaticallyChecks)

        let test = UpdateChecker(settings: settings, environment: env(dev: true))
        let td = FakeDriver()
        test.attach(td, testFeed: true)
        XCTAssertTrue(td.automaticallyDownloads)
        XCTAssertTrue(td.automaticallyChecks)
        XCTAssertTrue(test.autoCheckAllowed)
    }

    /// Sparkle downloads by itself only while it also checks by itself, as the Settings switches show.
    func testDownloadsFollowChecks() {
        let c = UpdateChecker(settings: settings, environment: env(dev: false))
        let d = FakeDriver()
        settings.updatesAutoInstall = true
        settings.updatesAutoCheck = false
        c.attach(d)
        XCTAssertFalse(d.automaticallyDownloads, "checks off: Sparkle's own box must not show downloads on")
        c.autoCheck = true
        XCTAssertTrue(d.automaticallyDownloads)
        c.autoInstall = false
        XCTAssertFalse(d.automaticallyDownloads)
    }

    /// After the update installed, the old "ready to install" notice is taken away at launch.
    func testStaleReadyNoticeWithdrawnAfterInstall() {
        settings.updatesNotifiedReady = "1.1.4"
        let n = RecordingNotifier()
        _ = UpdateChecker(settings: settings, environment: env(dev: false), currentVersion: "1.1.4", notifier: n)
        XCTAssertEqual(n.withdrawn, [AppNotification.updateID])
        let n2 = RecordingNotifier()
        _ = UpdateChecker(settings: settings, environment: env(dev: false), currentVersion: "1.1.3", notifier: n2)
        XCTAssertTrue(n2.withdrawn.isEmpty, "not installed yet: the notice still offers it")
    }

    /// Downloaded in the background: one notification per version with "Install Update"; the menu row
    /// and the button install it through the block Sparkle gave.
    func testReadyUpdateNotifiesOncePerVersionAndInstalls() {
        let n = RecordingNotifier()
        let c = UpdateChecker(settings: settings, environment: env(dev: false), currentVersion: "1.1.3", notifier: n)
        let d = FakeDriver()
        c.attach(d)
        c.found(version: "1.1.4")
        XCTAssertTrue(n.posted.isEmpty, "finding an update that downloads by itself posts nothing yet")
        c.readyToInstall(version: "1.1.4")
        XCTAssertEqual(c.ready, "1.1.4")
        XCTAssertEqual(c.status, .ready("1.1.4"))
        XCTAssertEqual(n.posted.count, 1)
        XCTAssertEqual(n.posted.first?.kind, .updateReady)
        XCTAssertEqual(n.posted.first?.actions.map(\.id), [.installUpdate])
        XCTAssertEqual(n.posted.first?.id, AppNotification.updateID)

        // A relaunch that downloads the same version again (the quit was cancelled) does not repeat it.
        let again = UpdateChecker(settings: settings, environment: env(dev: false), notifier: n)
        again.attach(FakeDriver())
        again.readyToInstall(version: "1.1.4")
        XCTAssertEqual(n.posted.count, 1)

        c.menuRowAction()
        XCTAssertEqual(d.installs, 1, "the menu row installs the downloaded update")
        XCTAssertEqual(d.checks, 0)
        XCTAssertEqual(n.withdrawn, [AppNotification.updateID])

        c.readyToInstall(version: "1.1.5")
        XCTAssertEqual(n.posted.count, 2, "a newer version gets its own notice")
    }

    /// Automatic install off: a scheduled check that finds an update says so quietly (menu row, one
    /// notification with "View Update"); the menu row opens Sparkle's window.
    func testGentleReminderOncePerVersion() {
        let n = RecordingNotifier()
        let c = UpdateChecker(settings: settings, environment: env(dev: false), notifier: n)
        let d = FakeDriver()
        c.attach(d)
        c.remind(version: "1.1.4")
        c.remind(version: "1.1.4")
        XCTAssertEqual(n.posted.map(\.kind), [.updateAvailable])
        XCTAssertEqual(n.posted.first?.actions.map(\.id), [.viewUpdate])
        XCTAssertEqual(c.available, "1.1.4")
        XCTAssertNil(c.ready)
        c.menuRowAction()
        XCTAssertEqual(d.checks, 1, "the menu row opens the update window")
        XCTAssertEqual(d.installs, 0)
        c.installReady()
        XCTAssertEqual(d.installs, 0, "nothing downloaded: Install falls back to the window")
        XCTAssertEqual(d.checks, 2)
        c.attended()
        XCTAssertEqual(n.withdrawn, [AppNotification.updateID])
    }

    /// Sparkle's window has its own "Automatically download and install" box: the app's setting follows it.
    func testSettingFollowsSparklesWindow() {
        let c = UpdateChecker(settings: settings, environment: env(dev: false))
        let d = FakeDriver()
        c.attach(d)
        var changed: [String] = []
        c.onSettingsChanged = { changed = $0 }
        c.syncFromDriver()
        XCTAssertEqual(changed, [])
        d.automaticallyDownloads = false
        c.syncFromDriver()
        XCTAssertEqual(changed, [SettingsKey.updatesAutoInstall])
        XCTAssertFalse(settings.updatesAutoInstall)
    }

    func testUpdateSettingIsEditedThroughTheDraft() {
        XCTAssertTrue(SettingsKey.editable.contains(SettingsKey.updatesAutoInstall))
        XCTAssertFalse(SettingsKey.editable.contains(SettingsKey.updatesNotifiedReady))
    }
}
