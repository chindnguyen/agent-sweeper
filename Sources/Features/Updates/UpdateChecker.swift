import SwiftUI

/// What installs updates (Sparkle in the app, a fake in tests). Its own window shows the progress,
/// the release notes, "Install Update" / "Remind Me Later" / "Skip This Version", or "up to date".
@MainActor
protocol UpdateDriver: AnyObject {
    var automaticallyChecks: Bool { get set }
    /// Scheduled checks download and verify the update in the background; it installs on quit.
    var automaticallyDownloads: Bool { get set }
    /// "Check for Updates…": always reports back, and offers a skipped version again.
    func checkForUpdates()
    /// Installs the update a scheduled check downloaded, then relaunches (no window).
    func installDownloadedUpdate()
}

/// Updates (SPEC §9.1): Sparkle reads the signed `appcast.xml` from the download store once a day
/// (and on "Check Now"). With "Download and install automatically" on it downloads the new version in
/// the background, checks its EdDSA signature and Developer ID, and installs it when the app quits;
/// a notification (once per version) and the menu row offer to install it now. With it off, the
/// update is announced the same quiet way and Sparkle's window opens only when the user asks.
/// This object holds what the UI shows: the switches, the last result and the menu row.
/// The dev build has no driver unless it is given a test feed.
@MainActor
final class UpdateChecker: ObservableObject {
    enum Status: Equatable {
        case idle
        case upToDate(Date)
        case available(String)
        /// Downloaded and verified: installs on quit, or now from the menu or the notification.
        case ready(String)
        case failed
    }

    @Published private(set) var status: Status = .idle
    /// The newer version found by the last check (drives the menu row).
    @Published private(set) var available: String?
    /// The version downloaded and waiting to install ("Install Update (X)").
    @Published private(set) var ready: String?

    let currentVersion: String
    private let settings: AppSettings
    private let environment: AppEnvironment
    private var automatic: Bool
    private let now: () -> Date
    private(set) var driver: UpdateDriver?
    /// Where the update notices go (set by the app; nil in most tests).
    var notifier: Notifying?
    /// Sparkle's own window changed a setting (its "Automatically download and install" box): the
    /// Settings drafts take the saved value so a later Save cannot write the old one back.
    var onSettingsChanged: ([String]) -> Void = { _ in }

    init(settings: AppSettings, environment: AppEnvironment, currentVersion: String = AppVersion.short,
         notifier: Notifying? = nil, now: @escaping () -> Date = Date.init) {
        self.settings = settings
        self.environment = environment
        self.currentVersion = currentVersion
        self.automatic = !environment.isDev
        self.notifier = notifier
        self.now = now
        // A "ready to install" notice from before the update was installed would now lead nowhere.
        if let v = settings.updatesNotifiedReady.flatMap(Version.init), let mine = Version(currentVersion), v <= mine {
            notifier?.withdraw(id: AppNotification.updateID)
        }
    }

    /// Sparkle downloads by itself only while it also checks by itself, as the switches show it.
    private func applyToDriver() {
        driver?.automaticallyChecks = automatic && settings.updatesAutoCheck
        driver?.automaticallyDownloads = automatic && settings.updatesAutoCheck && settings.updatesAutoInstall
    }

    /// Called once at launch with the updater, if this build has one. `testFeed`: the dev build was
    /// given a test feed, so it behaves like the release build (the switches drive Sparkle).
    func attach(_ d: UpdateDriver, testFeed: Bool = false) {
        driver = d
        if testFeed { automatic = true }
        applyToDriver()
        objectWillChange.send()
    }

    var autoCheck: Bool {
        get { settings.updatesAutoCheck }
        set {
            objectWillChange.send()
            settings.updatesAutoCheck = newValue
            applyToDriver()
        }
    }

    var autoInstall: Bool {
        get { settings.updatesAutoInstall }
        set {
            objectWillChange.send()
            settings.updatesAutoInstall = newValue
            applyToDriver()
        }
    }

    /// Whether this build checks by itself (off in the dev build, whatever the setting says).
    var autoCheckAllowed: Bool { automatic }
    var canCheck: Bool { driver != nil }

    func checkNow() { driver?.checkForUpdates() }

    /// The menu row: installs the downloaded update, or shows the one found (Sparkle's window).
    func menuRowAction() {
        if ready != nil { installReady() } else { offerAvailable() }
    }

    /// Shows the update found (Sparkle's window, with "Install Update").
    func offerAvailable() { driver?.checkForUpdates() }

    /// "Install Update": installs the downloaded update and relaunches.
    func installReady() {
        guard ready != nil, let d = driver else { return offerAvailable() }
        notifier?.withdraw(id: AppNotification.updateID)
        d.installDownloadedUpdate()
    }

    // MARK: Results from the driver

    func found(version: String) {
        settings.updatesLastCheck = now()
        available = version
        if ready != version { status = .available(version) }
    }

    /// A scheduled check found an update and left showing it to us (gentle reminder): the menu row
    /// already says so; one notification per version tells a user who never opens the menu.
    func remind(version: String) {
        found(version: version)
        guard ready == nil, settings.updatesNotifiedAvailable != version else { return }
        settings.updatesNotifiedAvailable = version
        notifier?.post(.updateAvailable(version: version, environment: environment))
    }

    /// Downloaded and verified in the background: installs on quit unless installed now.
    func readyToInstall(version: String) {
        available = version
        ready = version
        status = .ready(version)
        guard settings.updatesNotifiedReady != version else { return }
        settings.updatesNotifiedReady = version
        notifier?.post(.updateReady(version: version, environment: environment))
    }

    func notFound() {
        settings.updatesLastCheck = now()
        available = nil
        ready = nil
        status = .upToDate(now())
    }

    func failed() { status = .failed }

    /// The user opened Sparkle's window for the update: the notice has done its job.
    func attended() { notifier?.withdraw(id: AppNotification.updateID) }

    /// After Sparkle's window closes: its "Automatically download and install" box writes Sparkle's
    /// own setting; the app's setting follows it so the two never disagree.
    func syncFromDriver() {
        guard automatic, let d = driver else { return }
        var changed: [String] = []
        if d.automaticallyChecks != settings.updatesAutoCheck {
            settings.updatesAutoCheck = d.automaticallyChecks
            changed.append(SettingsKey.updatesAutoCheck)
        }
        // Sparkle's box only means something while checks are on (it is off with them).
        if d.automaticallyChecks, d.automaticallyDownloads != settings.updatesAutoInstall {
            settings.updatesAutoInstall = d.automaticallyDownloads
            changed.append(SettingsKey.updatesAutoInstall)
        }
        guard !changed.isEmpty else { return }
        objectWillChange.send()
        onSettingsChanged(changed)
    }
}

/// Settings › General: "Check for updates automatically" with the last result and "Check Now", and
/// "Download and install automatically when quitting".
struct UpdatesSettingsRow: View {
    @ObservedObject var checker: UpdateChecker
    /// The switches show and edit the Settings draft, which saves each change at once.
    var autoCheck: Bool
    var setAutoCheck: (Bool) -> Void
    var autoInstall: Bool
    var setAutoInstall: (Bool) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        SettingsRow(L("Check for updates automatically"), subtitle: subtitle, subtitleColor: subtitleColor) {
            HStack(spacing: 10) {
                if checker.ready != nil {
                    Button(L("Install Update")) { checker.installReady() }
                        .buttonStyle(.sweep(.primary))
                } else {
                    Button(L("Check Now")) { checker.checkNow() }
                        .buttonStyle(.sweep(.secondary))
                        .disabled(!checker.canCheck)
                }
                PillToggle(isOn: autoCheck, locked: !checker.autoCheckAllowed,
                           label: L("Check for updates automatically")) { setAutoCheck($0) }
            }
        }
        SettingsRow(L("Download and install automatically when quitting"), subtitle: installSubtitle,
                    subtitleColor: pendingInstall == nil ? nil : p.accent, last: true) {
            PillToggle(isOn: autoInstall && autoCheck, locked: !checker.autoCheckAllowed || !autoCheck,
                       label: L("Download and install automatically when quitting")) { setAutoInstall($0) }
        }
    }

    /// Turning the switch off cannot take back an update Sparkle already downloaded: it still installs
    /// at quit, so the row says so instead of looking like it stopped it.
    private var pendingInstall: String? {
        guard let v = checker.ready, !(autoInstall && autoCheck) else { return nil }
        return v
    }

    private var installSubtitle: String {
        if let v = pendingInstall {
            return L("Agent Sweeper \(v) is already downloaded and installs when you quit")
        }
        return L("Downloads in the background and installs when you quit; a notification offers to install now")
    }

    private var subtitle: String {
        guard checker.autoCheckAllowed else {
            return L("Never checks by itself in the dev build · version \(checker.currentVersion)")
        }
        let base = L("Once a day · version \(checker.currentVersion)")
        switch checker.status {
        case .available(let v): return L("Agent Sweeper \(v) is available")
        case .ready(let v): return L("Agent Sweeper \(v) is ready to install")
        case .upToDate: return base + " · " + L("up to date")
        case .failed: return base + " · " + L("last check failed")
        case .idle: return base
        }
    }

    private var subtitleColor: Color? {
        switch checker.status {
        case .available, .ready: return p.accent
        default: return nil
        }
    }
}
