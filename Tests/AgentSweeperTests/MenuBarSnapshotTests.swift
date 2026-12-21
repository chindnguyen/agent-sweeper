import XCTest
import SwiftUI
import AppKit

/// Renders screens 4 (menu bar), 7 (notifications) and 15 (turn on automatic cleaning, plus the
/// gated worktree alert) in dark/light × EN/VI. Sample data only, settings in a throwaway suite;
/// nothing is scanned or cleaned. Images go to `$SNAPSHOT_DIR` or a temp folder.
@MainActor
final class MenuBarSnapshotTests: XCTestCase {
    private var suite: UserDefaults!
    private var suiteName = ""
    private let prod = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:])
    private let gb: Int64 = 1_000_000_000

    override func setUp() {
        suiteName = "AgentSweeperTests.m5snap." + UUID().uuidString
        suite = UserDefaults(suiteName: suiteName)
        L10n.defaults = suite
    }

    override func tearDown() {
        L10n.defaults = .standard
        L10n.override = nil
        suite.removePersistentDomain(forName: suiteName)
    }

    private var outputDir: URL {
        let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AgentSweeperSnapshots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func store() -> SweeperStore {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.load(provider.allScans(), at: Self.scanDate)
        return s
    }

    static let scanDate: Date = {
        var c = DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 48)
        c.timeZone = .current
        return Calendar(identifier: .gregorian).date(from: c)!
    }()

    private var startup: VolumeReading {
        VolumeReading(mount: "/", name: "Macintosh HD", freeBytes: 20 * gb, totalBytes: 995 * gb)
    }

    private func menu(_ s: SweeperStore, phase: AutoCleanPhase = .idle, level: DiskLevel = .warning) -> MenuBarSnapshot {
        let stats = s.overview
        return MenuBarSnapshot(level: level, volume: startup, warnGB: 30, criticalGB: 10,
                               safeBytes: stats.safeBytes, safeCount: stats.safeCount,
                               rows: MenuBarSnapshot.rows(from: stats, categories: s.categories, pending: { _ in false }),
                               lastScan: Self.scanDate, isScanning: false, autoClean: phase,
                               autoCleanEnabled: true, autoCleanLocked: false, autoCleanWillRun: true,
                               launchAtLogin: true, loginItemLocked: false, isDev: false)
    }

    private func settingsModel(autoCleanOn: Bool = false) -> SettingsModel {
        let s = AppSettings(defaults: suite)
        s.projectFolders = [ProjectFolder(path: SampleScanProvider.sources, source: .auto, bookmark: nil)]
        s.autoCleanEnabled = autoCleanOn
        let m = SettingsModel(settings: s, systemLanguage: { .en }, systemIsDark: { true },
                              volumeFree: { $0 == "/" ? 20_000_000_000 : 51_000_000_000 },
                              volumeName: { $0 == "/" ? "Macintosh HD" : ($0 as NSString).lastPathComponent })
        m.environment = prod
        m.folderExists = { _ in true }
        m.autoCleanableBytes = { 25_900_000_000 }
        return m
    }

    func testRenderM5Screens() throws {
        var written: [String] = []
        for vi in [false, true] {
            L10n.override = vi ? .vi : .en
            for (themeName, palette) in [("dark", Palette.dark), ("light", Palette.light)] {
                let suffix = "\(themeName)-\(vi ? "vi" : "en")"
                let s = store()
                XCTAssertGreaterThan(s.overview.safeCount, 0)

                // Screen 4: disk below the warning threshold, auto clean on.
                written.append(try render(MenuBarFrame(state: menu(s), palette: palette), palette: palette, name: "04-menubar-\(suffix)"))
                // Screen 4 with the "Left running" line (SPEC §15.4).
                s.applyRunning(SampleScanProvider.sampleRunning(now: Self.scanDate))
                var running = menu(s)
                running.runningLine = s.runningOverview?.menuLine
                running.runningRows = Array((s.runningOverview?.rows ?? []).prefix(3))
                XCTAssertNotNil(running.runningLine)
                XCTAssertFalse(running.runningRows.isEmpty)
                written.append(try render(MenuBarFrame(state: running, palette: palette), palette: palette,
                                          name: "04-menubar-running-\(suffix)"))
                // Screen 4 during the 60-second notice.
                let plan = AutoCleanPlan(items: AutoCleanSelector.select(s.scans.values.flatMap(\.items), categories: [.caches, .build]))
                XCTAssertFalse(plan.items.isEmpty)
                let countdown = menu(s, phase: .countdown(deadline: Self.scanDate.addingTimeInterval(42), plan: plan))
                written.append(try render(MenuBarFrame(state: countdown, palette: palette, now: Self.scanDate), palette: palette,
                                          name: "04-menubar-countdown-\(suffix)"))

                // Screen 7: the four notifications.
                let cards: [(String, AppNotification)] = [
                    (L("Before automatic cleaning"), .autoCleanPending(plan: plan, seconds: 60, environment: prod)),
                    (L("Disk below the warning threshold"),
                     .disk(DiskAlertEvent(level: .warning, mount: "/", volume: "Macintosh HD", freeBytes: 20 * gb, thresholdGB: 30),
                           safeBytes: s.overview.safeBytes, environment: prod)),
                    (L("Disk at the critical level"),
                     .disk(DiskAlertEvent(level: .critical, mount: "/", volume: "Macintosh HD", freeBytes: 8 * gb, thresholdGB: 10),
                           safeBytes: nil, environment: prod)),
                    (L("Still running on battery"),
                     .battery(BatteryFindings.make(SampleScanProvider.sampleRunning(now: Self.scanDate), unheldSimulators: 2,
                                                   now: Self.scanDate), environment: prod)),
                    (L("After automatic cleaning"),
                     .autoCleanDone(plan: plan, bytes: plan.bytes, attempted: plan.items.count, dryRun: false,
                                    free: ("Macintosh HD", 46 * gb), environment: prod)),
                ]
                written.append(try render(NotificationsFrame(cards: cards), palette: palette, name: "07-notifications-\(suffix)"))

                // Screen 15 over Settings › Automatic: unticked (button locked) and ticked.
                for ticked in [false, true] {
                    let m = settingsModel()
                    m.setAutoClean(true)
                    XCTAssertEqual(m.pending, .autoClean)
                    m.acknowledged = ticked
                    XCTAssertEqual(m.canConfirmPending, ticked)
                    written.append(try render(GateFrame(model: m), palette: palette,
                                              name: "15-confirm-auto\(ticked ? "-ticked" : "")-\(suffix)"))
                }
                // The worktree alert (same gate).
                let w = settingsModel(autoCleanOn: true)
                w.setAutoCleaned(.worktrees, true)
                XCTAssertEqual(w.pending, .autoCleanWorktrees)
                written.append(try render(GateFrame(model: w), palette: palette, name: "15-confirm-worktrees-\(suffix)"))

                // Dev build: screen 15 locked with the reason.
                let d = settingsModel()
                d.pending = .autoClean
                d.environment = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [:], environment: [:])
                written.append(try render(GateFrame(model: d), palette: palette, name: "15-confirm-auto-dev-\(suffix)"))
            }
        }
        print("MENU BAR SNAPSHOTS:\n" + written.joined(separator: "\n"))
    }

    private func render<V: View>(_ view: V, palette: Palette, name: String) throws -> String {
        let url = outputDir.appendingPathComponent(name + ".png")
        let renderer = ImageRenderer(content: view
            .environment(\.palette, palette)
            .environment(\.isSnapshot, true)
            .environment(\.locale, L10n.locale()))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { throw NSError(domain: "snapshot", code: 1) }
        guard let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw NSError(domain: "snapshot", code: 2)
        }
        try png.write(to: url)
        return url.path
    }
}

/// Screen 4 as drawn: the menu bar strip with the label, the panel under it.
private struct MenuBarFrame: View {
    let state: MenuBarSnapshot
    let palette: Palette
    var now = Date()
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(spacing: 14) {
                Spacer()
                MenuBarLabelContent(label: state.label, level: state.level, isDev: state.isDev, palette: p)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(p.border))
                Text(Fmt.time(MenuBarSnapshotTests.scanDate)).font(Typo.body).foregroundColor(p.text)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(p.panel)
            MenuBarPanel(state: state, actions: MenuBarActions(), now: now)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.control, lineWidth: 1))
                .shadow(color: p.shadow, radius: 20, y: 8)
                .padding(.top, 6)
                .padding(.trailing, 10)
                .padding(.bottom, 24)
        }
        .frame(width: 380)
        .background(p.outer)
    }
}

/// Screen 7: the four notifications with their captions.
private struct NotificationsFrame: View {
    let cards: [(String, AppNotification)]
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(cards.enumerated()), id: \.offset) { i, c in
                Text(c.0).font(Typo.sans(12, .semibold)).foregroundColor(p.secondary).padding(.top, i == 0 ? 0 : 6)
                NotificationCard(notification: c.1, appName: "Agent Sweeper", when: i == 3 ? L("2 minutes ago") : L("now"))
                    .shadow(color: p.shadow.opacity(0.5), radius: 12, y: 4)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 400, alignment: .leading)
        .background(p.outer)
    }
}

/// Settings › Automatic with the pending confirmation drawn over a scrim.
private struct GateFrame: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.palette) private var p

    var body: some View {
        ZStack(alignment: .top) {
            SettingsContent(model: model, tab: .constant(.automatic))
                .frame(width: 680)
            p.scrim
            PendingGateView(model: model)
                .shadow(color: p.shadow, radius: 30, y: 12)
                .padding(.top, 130)
        }
        .frame(width: 680, height: 1000, alignment: .top)
        .background(p.bg)
        .clipped()
    }
}
