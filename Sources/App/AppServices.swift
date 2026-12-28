import SwiftUI
import AppKit
import UserNotifications

/// Everything the menu bar, the main window, Settings and the notifications share: one store (one
/// scan), one settings model, the disk monitor, automatic cleaning and the notifier.
@MainActor
final class AppServices: ObservableObject {
    static let shared = AppServices()

    let environment: AppEnvironment
    let settings: AppSettings
    /// Live settings (menu bar): every change applies at once.
    let settingsModel: SettingsModel
    /// The Settings popup: a draft that saves each change at once (SPEC §13).
    let settingsDraft: SettingsModel
    let provider: LiveScanProvider
    let store: SweeperStore
    let notifier: UserNotifier
    let disk: DiskMonitor
    let autoClean: AutoCleanController
    let updates: UpdateChecker
    /// Growth watching (SPEC §9.2).
    let growth: GrowthMonitor
    private var updater: SparkleUpdater?

    /// Captured from a SwiftUI view (`openWindow` / `openSettings` exist only in the view tree).
    var openWindowAction: ((String) -> Void)?

    private var rescanTimer: Timer?
    private var started = false
    /// Battery mode (SPEC §15.5).
    private var battery: BatteryController?
    private var memory: MemoryAlertController?
    private var power: PowerSourceWatcher?

    private init() {
        let env = AppEnvironment.current
        let settings = AppSettings()
        let provider = LiveScanProvider()
        let notifier = UserNotifier()
        let disk = DiskMonitor(settings: settings)
        environment = env
        self.settings = settings
        settingsModel = .app()
        settingsDraft = .appDraft(of: settingsModel.settings)
        self.provider = provider
        let store = SweeperStore(provider: provider)
        self.store = store
        store.cleanLock = ProcessLock.autoCleanURL
        growth = GrowthMonitor(store: store, settings: settings, environment: env) { notifier.post($0) }
        self.notifier = notifier
        self.disk = disk
        updates = UpdateChecker(settings: settings, environment: env, notifier: notifier)
        autoClean = AutoCleanController(settings: settings, environment: env) {
            AutoCleanDependencies(
                scan: { cats in await AppServices.collect(provider.scan(categories: Array(cats))) },
                execute: { items in
                    let executor = provider.makeExecutor()
                    return await Task.detached(priority: .utility) {
                        ProcessLock.tryRun(at: ProcessLock.autoCleanURL) { executor.execute(items, trigger: .auto) }
                    }.value
                },
                sleep: { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) },
                now: Date.init,
                notifier: notifier,
                environment: env,
                freeSpace: { disk.worst.map { ($0.name, $0.freeBytes) } })
        }
        wire()
    }

    /// Items of the last `.finished` event of each category.
    nonisolated static func collect(_ stream: AsyncStream<UIScanEvent>) async -> [CleanItem] {
        var byCategory: [Category: [CleanItem]] = [:]
        for await e in stream { if case .finished(let s) = e { byCategory[s.category] = s.items } }
        return byCategory.values.flatMap { $0 }
    }

    private func wire() {
        settingsModel.autoCleanableBytes = { [weak self] in self?.reclaimableBytes }
        settingsModel.onAutoCleanChanged = { [weak self] in self?.autoClean.reschedule() }
        settingsModel.onNeedsNotifications = { [weak self] in self?.askForNotifications() }
        settingsModel.onCategoryToggled = { [weak self] c, on in self?.store.categoryToggled(c, on: on) }
        settingsModel.updates = updates
        settingsDraft.autoCleanableBytes = { [weak self] in
            guard let self else { return nil }
            return reclaimableBytes(categories: settingsDraft.settings.effectiveAutoCleanCategories)
        }
        settingsDraft.onRescanCategories = { [weak self] cats in self?.store.rescan(only: cats) }
        settingsDraft.onAutoCleanChanged = { [weak self] in self?.autoClean.reschedule() }
        settingsDraft.onNeedsNotifications = { [weak self] in self?.askForNotifications() }
        settingsDraft.onCheckNotifications = { [weak self] in self?.refreshNotificationState() }
        settingsDraft.onCategoryToggled = { [weak self] c, on in self?.store.categoryToggled(c, on: on) }
        settingsDraft.onScanSettingsSaved = { [weak self] in self?.store.scanSettingsSaved() }
        settingsDraft.onSaved = { [weak self] in self?.settingsModel.objectWillChange.send() }
        settingsDraft.updates = updates
        updates.onSettingsChanged = { [weak self] keys in
            self?.settingsDraft.adoptSaved(keys)
            self?.settingsModel.objectWillChange.send()
        }
        store.onOpenSettings = { [weak self] tab in if let tab { self?.settingsDraft.tab = tab } }
        // Settings save as they change; the rescans they need run once, when the popup closes.
        settingsDraft.autoSave = true
        store.onSettingsClosed = { [weak self] in self?.settingsDraft.flushRescans() }
        disk.onEvent = { [weak self] e in
            guard let self else { return }
            notifier.post(.disk(e, safeBytes: store.lastScan == nil ? nil : store.overview.safeBytes, environment: environment))
        }
        growth.diskAlertShowing = { [weak self] in (self?.disk.level ?? .normal) != .normal }
        store.onCategoryComplete = { [weak self] c in self?.growth.categoryComplete(c) }
        store.onScanCompleted = { [weak self] in self?.growth.scanCompleted() }
        disk.onChecked = { [weak self] readings in
            guard let self else { return }
            growth.freeChecked(readings)
            // SPEC §15.6: what runs is read with the disk check (processes only, never Docker).
            if store.runningEnabled { store.refreshRunning() }
            // Sizes still being measured are last scan's: not a reason to start a run.
            let measuring = autoClean.config.categories.contains { self.store.isMeasuring($0) }
            refreshNotificationState()
            autoClean.evaluate(freeBytes: cleanable(readings).map(\.freeBytes).min(), reclaimableBytes: measuring ? nil : reclaimableBytes)
        }
        autoClean.onFinished = { [weak self] _ in self?.store.rescan() }
        // Sharing after a cleanup (SPEC §9.3): only the store's manual cleans ask; automatic runs never do.
        store.sharePromptEnabled = { [weak self] in self?.settings.sharePrompt ?? false }
        store.onDisableSharePrompt = { [weak self] in
            guard let self else { return }
            settings.sharePrompt = false
            settingsDraft.adoptSaved([SettingsKey.sharePrompt])
            settingsModel.objectWillChange.send()
        }
    }

    /// Size an automatic run would clean according to the last scan (nil before the first scan).
    var reclaimableBytes: Int64? { reclaimableBytes(categories: autoClean.config.categories) }

    /// The watched volumes a low-space run can free space on.
    private func cleanable(_ readings: [VolumeReading]) -> [VolumeReading] {
        let items = AutoCleanSelector.select(store.scans.values.flatMap(\.items), categories: autoClean.config.categories)
        return DiskMonitor.cleanable(readings, home: environment.home, itemPaths: items.map(\.path))
    }

    private func askForNotifications() {
        notifier.requestAuthorization { [weak self] _ in Task { @MainActor in self?.refreshNotificationState() } }
    }

    /// Reads whether macOS blocks the app's notifications, for the warnings in Settings and the menu:
    /// without them automatic cleaning never runs (SPEC §9).
    func refreshNotificationState() {
        Task { @MainActor in
            let off = await notifier.isBlocked()
            for m in [settingsModel, settingsDraft] where m.notificationsBlocked != off { m.notificationsBlocked = off }
        }
    }

    /// What an automatic run would clean right now from `categories` (the Settings draft passes its own).
    func reclaimableBytes(categories: Set<Category>) -> Int64? {
        guard store.lastScan != nil else { return nil }
        let items = store.scans.values.flatMap(\.items)
        return AutoCleanPlan(items: AutoCleanSelector.select(items, categories: categories)).bytes
    }

    /// Called once at launch.
    func start() {
        guard !started else { return }
        started = true
        notifier.registerCategories()
        refreshNotificationState()
        LoginItem.refreshIfMoved()
        if settings.onboardingCompleted { store.rescan() }
        let hours = TimeInterval(settings.rescanIntervalHours)
        let t = Timer(timeInterval: hours * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.settings.onboardingCompleted, !self.store.isScanning else { return }
                self.store.rescan()
            }
        }
        t.tolerance = 300
        RunLoop.main.add(t, forMode: .common)
        rescanTimer = t
        disk.start()
        startBatteryMode()
        autoClean.reschedule()
        if let u = SparkleUpdater.make(checker: updates, environment: environment) {
            updater = u
            updates.attach(u, testFeed: u.hasTestFeed)
            u.start()
        }
        if environment.autoCleanAllowed {
            NSLog("Agent Sweeper: auto clean %@, next scheduled run: %@",
                  settings.autoCleanEnabled ? "on" : "off", autoClean.nextScheduled.map { "\($0)" } ?? "none")
        } else {
            NSLog("Agent Sweeper Dev: auto clean is never scheduled in the dev build (timer armed: %@)",
                  autoClean.isScheduled ? "yes" : "no")
        }
    }

    // MARK: Battery mode

    private func startBatteryMode() {
        guard RunningProcesses.batteryBuilt else { return }
        let settings = self.settings
        let notifier = self.notifier
        // Nothing is posted before onboarding ends: posting asks for the notification permission.
        let controller = BatteryController(store: store,
                                           enabled: { settings.onboardingCompleted && settings.batteryAlertsActive },
                                           recheckMinutes: { settings.batteryRecheckMinutes },
                                           environment: environment,
                                           lastPost: settings.batteryLastPost,
                                           lastPostChanged: { settings.batteryLastPost = $0 },
                                           post: { notifier.post($0) })
        battery = controller
        let memory = MemoryAlertController(store: store,
                                           enabled: { settings.onboardingCompleted && settings.memoryAlerts && settings.processesEnabled },
                                           environment: environment, post: { notifier.post($0) })
        self.memory = memory
        store.onRunningApplied = { [weak controller, weak memory] in
            controller?.readLanded()
            memory?.readLanded()
        }
        let watcher = PowerSourceWatcher { onBattery in
            Task { @MainActor in controller.powerChanged(onBattery: onBattery) }
        }
        power = watcher
        watcher.start()
    }

    // MARK: Windows

    func showMainWindow() {
        closeMenuPanel()
        DockPresence.windowWillShow()
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("sweeper") == true }) {
            w.makeKeyAndOrderFront(nil)
            return
        }
        openWindowAction?("sweeper")
    }

    /// An action in the menu bar panel that opens the window (Open, Settings, a category, Clean…):
    /// the panel goes away instead of staying on top of the window.
    func closeMenuPanel() {
        // SwiftUI's MenuBarExtra (window style) is a private panel class at status-bar level.
        for w in NSApp.windows where w.isVisible && !DockPresence.isMainWindow(w)
            && (String(describing: type(of: w)).contains("MenuBarExtra")
                || (w is NSPanel && w.level.rawValue >= NSWindow.Level.statusBar.rawValue)) {
            w.close()
        }
    }

    /// Settings is a popup over the main window, not a window of its own.
    func showSettings(tab: SettingsTab? = nil) {
        store.openSettings(tab)
        showMainWindow()
    }

    func openCategory(_ c: Category) {
        store.route = .category(c)
        showMainWindow()
    }

    /// "Clean N safe items…" (menu) and "Clean 30.2 GB" (notification): the window with the screen-3 sheet.
    func requestSafeClean() {
        store.route = .overview
        showMainWindow()
        store.requestSafeClean()
    }

    /// Menu "Clean safe items automatically": turning on goes through screen 15 in Settings › Automatic.
    func setAutoClean(_ on: Bool) {
        if on {
            // Through the Settings draft: the confirmation there, which saves it (SPEC §13). Load the
            // saved settings first if the draft has no edits (it may predate onboarding).
            settingsDraft.reloadIfUnchanged()
            settingsDraft.setAutoClean(true)
            if settingsDraft.pending == .autoClean {
                settingsDraft.saveOnConfirm = .autoClean
                showSettings(tab: .automatic)
            }
        } else {
            settingsModel.setAutoClean(false)
            settingsDraft.adoptSaved([SettingsKey.autoCleanEnabled])
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        settingsModel.setLaunchAtLogin(on)
        settingsDraft.adoptSaved([SettingsKey.launchAtLogin])
    }

    // MARK: Notification buttons

    func handle(action: String, kind: String?, info: [String: String] = [:]) {
        switch NotificationActionID(rawValue: action) {
        case .growthView:
            growth.open(itemID: info["item"], category: info["category"].flatMap(Category.init(rawValue:)))
            showMainWindow()
        case .growthIgnore:
            if let key = info["key"] { growth.mute(key) }
        case .revealFile:
            if let p = info["path"] { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
        case .cancelAutoClean:
            autoClean.cancelPending()
        case .preview:
            if let plan = autoClean.pendingPlan {
                store.route = .overview
                showMainWindow()
                store.confirm = ConfirmModel(items: plan.items)
            } else {
                showMainWindow()
            }
        case .cleanSafe:
            requestSafeClean()
        case .installUpdate:
            updates.installReady()
        case .viewUpdate:
            updates.offerAvailable()
        case .reviewRunning:
            if let page = info["page"].flatMap(RunningPage.init(rawValue:)) {
                store.route = .running(page)
            } else if let category = info["category"].flatMap(Category.init(rawValue:)) {
                store.route = .category(category)
            } else {
                store.route = .overview
            }
            showMainWindow()
        case .history, .open:
            store.route = .overview
            showMainWindow()
        case .none:
            // Click on the notification itself.
            if kind == NotificationKind.autoCleanPending.rawValue {
                handle(action: NotificationActionID.preview.rawValue, kind: nil)
            } else if kind?.hasPrefix("growth.") == true, kind != NotificationKind.growthWeekly.rawValue {
                handle(action: NotificationActionID.growthView.rawValue, kind: nil, info: info)
            } else if kind == NotificationKind.batteryRunning.rawValue || kind == NotificationKind.memoryHeavy.rawValue {
                handle(action: NotificationActionID.reviewRunning.rawValue, kind: nil, info: info)
            } else if kind == NotificationKind.updateReady.rawValue || kind == NotificationKind.updateAvailable.rawValue {
                updates.offerAvailable()   // Sparkle's window: release notes, then install
            } else {
                store.route = .overview
                showMainWindow()
            }
        }
    }

    // MARK: Menu

    func menuSnapshot() -> MenuBarSnapshot {
        let stats = store.overview
        let level = disk.level
        let cfg = autoClean.config
        // Said about the volume in the banner, so only when the run is about that one.
        let lowWillRun = cfg.enabled && environment.autoCleanAllowed && !settingsModel.notificationsBlocked
            && (cfg.freeBelowGB.map { limit in
                // The threshold first: this runs on every redraw, and `cleanable` goes over every item.
                guard let worst = disk.worst, worst.freeBytes < Int64(limit) * DiskAlertTracker.gb else { return false }
                return !cleanable([worst]).isEmpty
            } ?? false)
        return MenuBarSnapshot(
            level: level, volume: disk.worst ?? disk.readings.first,
            warnGB: settings.alertsWarnBelowGB, criticalGB: settings.alertsCriticalBelowGB,
            safeBytes: stats.safeBytes, safeCount: stats.safeCount,
            rows: MenuBarSnapshot.rows(from: stats, categories: store.categories.filter(settings.enabledCategories.contains),
                                       pending: store.isPending),
            lastScan: store.lastScan, isScanning: store.isScanning,
            autoClean: autoClean.phase,
            autoCleanEnabled: settingsModel.autoCleanEnabled, autoCleanLocked: settingsModel.autoCleanLocked,
            autoCleanWillRun: lowWillRun, autoCleanBlocked: settingsModel.autoCleanBlocked,
            launchAtLogin: settingsModel.launchAtLogin, loginItemLocked: !environment.loginItemAllowed,
            isDev: environment.isDev,
            updateVersion: updates.available, updateReady: updates.ready != nil,
            growthLine: settings.growthEnabled ? GrowthCopy.menuLine(store.growth.unseen) : nil,
            shareBytes: store.share?.bytes,
            runningLine: store.runningOverview?.menuLine,
            runningRows: store.runningOverview?.menuLine == nil ? [] : Array((store.runningOverview?.rows ?? []).prefix(3)))
    }

    /// The menu bar growth line: the window at the largest unseen finding (all unseen are marked seen).
    func openTopGrowth() {
        let unseen = store.growth.unseen
        // An item cleaned or removed since has no page to open: open the largest one still there.
        let open = unseen.filter { f in
            guard let id = f.itemID, let c = f.category else { return true }
            return store.goneStatus(itemID: id, category: c) == nil
        }
        guard let top = open.filter({ $0.kind != .driveDrop }).max(by: { $0.delta < $1.delta })
                ?? unseen.first?.causes.first ?? unseen.first else { return }
        showMainWindow()
        growth.markSeen(unseen.map(\.key))
        growth.open(itemID: top.itemID, category: top.category)
    }

    /// The menu's "Left running" line: the window at the Running page that holds the most.
    func openRunning() {
        store.route = .running(store.runningOverview?.rows.first?.page ?? .sessions)
        showMainWindow()
    }

    /// The menu's "Reclaimed X GB · share" row: the window at the Overview, where the card is.
    func openShareCard() {
        store.route = .overview
        showMainWindow()
    }

    func menuActions() -> MenuBarActions {
        MenuBarActions(
            openCategory: { [weak self] in self?.openCategory($0) },
            cleanSafe: { [weak self] in self?.requestSafeClean() },
            openWindow: { [weak self] in self?.showMainWindow() },
            rescan: { [weak self] in self?.store.rescan() },
            setLaunchAtLogin: { [weak self] in self?.setLaunchAtLogin($0) },
            setAutoClean: { [weak self] in self?.setAutoClean($0) },
            cancelAutoClean: { [weak self] in self?.autoClean.cancelPending() },
            openNotificationSettings: { SettingsModel.openNotificationSettings() },
            openSettings: { [weak self] in self?.showSettings() },
            openUpdate: { [weak self] in self?.updates.menuRowAction() },
            openGrowth: { [weak self] in self?.openTopGrowth() },
            openShare: { [weak self] in self?.openShareCard() },
            openRunning: { [weak self] in self?.openRunning() },
            openRunningPage: { [weak self] page in
                self?.store.route = .running(page)
                self?.showMainWindow()
            },
            quit: { NSApp.terminate(nil) })
    }
}

/// Starts the services and routes notification buttons.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Started by macOS at login ("Open at login"): the app starts in the menu bar only, no window.
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        // Before the first frame, so a forced Light/Dark does not flash the system appearance.
        Theme.apply(AppSettings().appearance)
        if launchedAtLogin, AppSettings().onboardingCompleted, AppSettings().showMenuBarIcon {
            // SwiftUI opens the Window scene at launch: close it as soon as it exists.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for w in NSApp.windows where DockPresence.isMainWindow(w) { w.close() }
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow, DockPresence.isMainWindow(w) else { return }
            MainActor.assumeIsolated { DockPresence.mainWindowClosed() }
        }
        Task { @MainActor in AppServices.shared.start() }
    }

    /// The app keeps running with its window closed: scans, disk checks, automatic cleaning
    /// and updates go on, and the menu bar icon stays. Only Quit ends it. (SwiftUI quits an app whose
    /// single `Window` closes unless the delegate says otherwise.)
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon (or opening the app again from Finder) with no window open shows it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { AppServices.shared.showMainWindow() } }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let kind = response.notification.request.content.categoryIdentifier
        let info = response.notification.request.content.userInfo as? [String: String] ?? [:]
        Task { @MainActor in
            if action != UNNotificationDismissActionIdentifier {
                AppServices.shared.handle(action: action == UNNotificationDefaultActionIdentifier ? "" : action, kind: kind, info: info)
            }
            completionHandler()
        }
    }
}

/// The Dock icon follows the main window: shown while the window is open, gone once it closes, so
/// the app lives in the menu bar only. With "Show icon in the menu bar" off the Dock icon stays, as
/// it is then the only way back to the app.
@MainActor
enum DockPresence {
    static func isMainWindow(_ w: NSWindow) -> Bool { w.identifier?.rawValue.hasPrefix("sweeper") == true }

    static func windowWillShow() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    static func mainWindowClosed() {
        guard AppSettings().showMenuBarIcon else { return }
        // willClose fires before the window is gone: look once it has left the list.
        DispatchQueue.main.async {
            let stillOpen = NSApp.windows.contains { isMainWindow($0) && $0.isVisible }
            if !stillOpen { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
