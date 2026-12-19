import AppKit
import Sparkle

/// Sparkle behind `UpdateDriver`. The feed (`SUFeedURL`) and the EdDSA public key (`SUPublicEDKey`)
/// are in Info.plist; with `SURequireSignedFeed` Sparkle refuses an appcast that is not signed with
/// that key, and with `SUVerifyUpdateBeforeExtraction` it checks the download's signature before
/// opening it. It also refuses an app signed by another Developer ID team.
///
/// The app often runs in the background and should not throw a window at the user in the middle of their work: scheduled checks
/// download in the background (when "Download and install automatically" is on) and the update
/// installs on quit; a notification and the menu row offer to install it now. Sparkle's window opens
/// only when it proposes immediate focus (just launched, or the Mac was idle), or when the user asks
/// ("Check Now", the menu row, the notification).
@MainActor
final class SparkleUpdater: NSObject, UpdateDriver, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private var controller: SPUStandardUpdaterController!
    private weak var checker: UpdateChecker?
    /// Dev build only: a test feed (`AGENT_SWEEPER_FEED_URL`), to try an update end to end on the dev
    /// app. The release build always uses the feed in Info.plist.
    private let testFeed: String?
    /// From `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`: installs the update a
    /// scheduled check downloaded and relaunches. Can be called again if a quit was cancelled.
    private var installNow: (() -> Void)?

    var hasTestFeed: Bool { testFeed != nil }

    /// nil for the dev build unless it is given a test feed: it never updates itself otherwise.
    static func make(checker: UpdateChecker, environment: AppEnvironment) -> SparkleUpdater? {
        let feed = ProcessInfo.processInfo.environment["AGENT_SWEEPER_FEED_URL"]
        if environment.isDev && feed == nil { return nil }
        return SparkleUpdater(checker: checker, testFeed: environment.isDev ? feed : nil)
    }

    private init(checker: UpdateChecker, testFeed: String?) {
        self.checker = checker
        self.testFeed = testFeed
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                  userDriverDelegate: self)
    }

    func start() {
        controller.startUpdater()
        if testFeed != nil {
            // Trying an update on the dev app: run a scheduled-style check now (same path as the daily one).
            controller.updater.checkForUpdatesInBackground()
        }
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloads: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    func installDownloadedUpdate() {
        if let installNow { installNow() } else { checkForUpdates() }
    }

    // MARK: SPUUpdaterDelegate

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        MainActor.assumeIsolated { testFeed }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let v = item.displayVersionString
        MainActor.assumeIsolated { checker?.found(version: v) }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { checker?.notFound() }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let e = error as NSError
        NSLog("Agent Sweeper: update aborted: %@ (%@ %ld)", e.localizedDescription, e.domain, e.code)
        guard e.domain == SUSparkleErrorDomain, e.code != Int(SUError.noUpdateError.rawValue),
              e.code != Int(SUError.installationCanceledError.rawValue) else { return }
        MainActor.assumeIsolated { checker?.failed() }
    }

    /// Downloaded, verified and extracted in the background: we take over (return true) so Sparkle
    /// shows nothing; it still installs on quit, and the block installs now and relaunches.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let v = item.displayVersionString
        NSLog("Agent Sweeper: update %@ downloaded; installs on quit", v)
        MainActor.assumeIsolated {
            installNow = immediateInstallHandler
            checker?.readyToInstall(version: v)
        }
        return true
    }

    // MARK: SPUStandardUserDriverDelegate

    /// Gentle reminders: a scheduled update is shown by us (menu row, one notification) unless Sparkle
    /// proposes immediate focus.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                          andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        let v = update.displayVersionString
        MainActor.assumeIsolated {
            if handleShowingUpdate {
                // The app is usually in the background: bring it forward so the window is seen.
                NSApp.activate(ignoringOtherApps: true)
            } else if !state.userInitiated {
                checker?.remind(version: v)
            }
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { checker?.attended() }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { checker?.syncFromDriver() }
    }
}
