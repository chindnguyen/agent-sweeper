import SwiftUI
import AppKit
import ServiceManagement

/// "Open at login" through SMAppService. The dev build never registers itself: its bundle lives in
/// build/dev and a Login Item there would outlive the checkout.
enum LoginItem {
    static var isEnabled: Bool {
        AppEnvironment.current.loginItemAllowed && SMAppService.mainApp.status == .enabled
    }

    static func set(_ on: Bool) throws {
        guard AppEnvironment.current.loginItemAllowed else {
            NSLog("Agent Sweeper Dev: open at login is not registered in the dev build")
            return
        }
        if on {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(Bundle.main.bundlePath, forKey: LoginItemRefresh.pathKey)
        } else {
            try SMAppService.mainApp.unregister()
            UserDefaults.standard.removeObject(forKey: LoginItemRefresh.pathKey)
        }
    }

    /// After the app moves, re-registers an enabled Login Item for this bundle.
    static func refreshIfMoved() {
        let path = Bundle.main.bundlePath
        guard LoginItemRefresh.needsRefresh(
            allowed: AppEnvironment.current.loginItemAllowed,
            enabled: SMAppService.mainApp.status == .enabled,
            recordedPath: UserDefaults.standard.string(forKey: LoginItemRefresh.pathKey),
            currentPath: path) else { return }
        do {
            try SMAppService.mainApp.unregister()
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(path, forKey: LoginItemRefresh.pathKey)
            NSLog("Agent Sweeper: open at login now points at %@", path)
        } catch {
            NSLog("Agent Sweeper: could not refresh open at login: \(error.localizedDescription)")
        }
    }
}

extension SettingsModel {
    /// The app's settings model: "Open at login" goes through SMAppService.
    static func app() -> SettingsModel {
        SettingsModel(applyLaunchAtLogin: applyLoginItem)
    }

    /// The Settings popup's draft of the app's settings (each change is saved at once, SPEC §13).
    static func appDraft(of settings: AppSettings) -> SettingsModel {
        SettingsModel(draftOf: settings, applyLaunchAtLogin: applyLoginItem)
    }

    private static func applyLoginItem(_ on: Bool) {
        do {
            try LoginItem.set(on)
        } catch {
            NSLog("Agent Sweeper: open at login: \(error.localizedDescription)")
        }
    }
}

/// Root of the "Agent Sweeper" window: onboarding on first run (SPEC §11), then the main window.
struct AppRoot: View {
    @AppStorage(SettingsKey.onboardingCompleted) private var onboardingDone = false
    @StateObject private var onboarding = OnboardingModel(settings: .app())
    @Environment(\.openWindow) private var openWindow
    let services: AppServices

    var body: some View {
        Group {
            if onboardingDone {
                MainWindow(store: services.store, settings: services.settingsDraft)
                    .background(OnboardingWindowSizer(onboardingSize: nil))
            } else {
                ThemedRoot {
                    OnboardingView(model: onboarding, onFinish: { onboardingDone = true })
                        .devBanner()
                        .fixedSize()
                        .onAppear { Typo.registerBundledFonts() }
                        // The window takes the onboarding's own size (DESIGN §7).
                        .background(GeometryReader { g in OnboardingWindowSizer(onboardingSize: g.size) })
                }
            }
        }
        .onAppear { services.openWindowAction = { openWindow(id: $0) } }
    }
}

/// Screen 4 inside the `MenuBarExtra` window. Redrawn every second only during the auto-clean
/// countdown; otherwise when the store, disk, auto-clean or settings change.
struct MenuBarContent: View {
    @ObservedObject var store: SweeperStore
    @ObservedObject var disk: DiskMonitor
    @ObservedObject var autoClean: AutoCleanController
    @ObservedObject var settings: SettingsModel
    @ObservedObject var updates: UpdateChecker
    let services: AppServices

    var body: some View {
        ThemedRoot {
            Group {
                if case .countdown = autoClean.phase {
                    // Only the 60-second countdown needs a clock: redraw every second then.
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        MenuBarPanel(state: services.menuSnapshot(), actions: services.menuActions(), now: context.date)
                    }
                } else {
                    // Otherwise the panel redraws only when something it shows changes (observed objects).
                    MenuBarPanel(state: services.menuSnapshot(), actions: services.menuActions(), now: Date())
                }
            }
            .onAppear { Typo.registerBundledFonts() }
            // While the menu is open, show the same free space as the window (read every 5 s), not
            // the last 15-minute check.
            .task {
                while !Task.isCancelled {
                    disk.refreshReadings()
                    services.refreshNotificationState()
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                }
            }
        }
    }
}

/// The icon in the menu bar: plain (template) when the disk is fine, tinted when it is low
/// (review / danger, SPEC §10). The dev build keeps its "DEV" tag.
struct MenuBarLabel: View {
    @ObservedObject var store: SweeperStore
    @ObservedObject var disk: DiskMonitor
    let services: AppServices
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let snap = services.menuSnapshot()
        Group {
            if snap.level == .normal {
                HStack(spacing: 3) {
                    Image("MenuBarIcon")   // template glyph (DESIGN §6), drawn in the menu bar's own color
                    if snap.isDev { Text("DEV").font(.system(size: 9, weight: .heavy)) }
                    if let label = snap.label { Text(label) }
                }
            } else if let image = Self.tinted(snap) {
                Image(nsImage: image)
            } else {
                Image("MenuBarIcon")
            }
        }
        .onAppear { services.openWindowAction = { openWindow(id: $0) } }
        .accessibilityLabel(AppEnvironment.current.title("Agent Sweeper"))
    }

    /// A colored label has to be an image: the menu bar draws SwiftUI text as a template.
    @MainActor static func tinted(_ snap: MenuBarSnapshot) -> NSImage? {
        let r = ImageRenderer(content: MenuBarLabelContent(label: snap.label, level: snap.level, isDev: snap.isDev).padding(.vertical, 1))
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let img = r.nsImage else { return nil }
        img.isTemplate = false
        return img
    }
}

struct AgentSweeperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage(SettingsKey.showMenuBarIcon) private var showMenuBarIcon = true
    private let services = AppServices.shared

    var body: some Scene {
        Window(AppEnvironment.current.title("Agent Sweeper"), id: "sweeper") {
            AppRoot(services: services)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1232, height: 752)
        // Settings is a popup over this window, so ⌘, opens it there.
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(L("Settings…")) { services.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        // Screen 4. "Show icon in the menu bar" off → the app lives in the Dock only.
        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarContent(store: services.store, disk: services.disk, autoClean: services.autoClean,
                           settings: services.settingsModel, updates: services.updates, services: services)
        } label: {
            MenuBarLabel(store: services.store, disk: services.disk, services: services)
        }
        .menuBarExtraStyle(.window)
    }
}
