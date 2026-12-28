import XCTest
import SwiftUI
import AppKit

/// Renders the main screens with sample data in dark/light × EN/VI through `ImageRenderer`, for
/// comparison with docs/design/*.dc.html. Images go to `$SNAPSHOT_DIR` (pass it to xcodebuild as
/// `TEST_RUNNER_SNAPSHOT_DIR=…`), or to a temp folder. Nothing here touches app data or the disk
/// outside that folder.
@MainActor
final class SnapshotTests: XCTestCase {
    private var savedLanguage: Any?

    override func setUp() {
        savedLanguage = UserDefaults.standard.object(forKey: SettingsKey.language)
    }

    override func tearDown() {
        UserDefaults.standard.set(savedLanguage, forKey: SettingsKey.language)
    }

    enum Screen: String, CaseIterable {
        case overview = "01-overview"
        case simulators = "02-simulators"
        case confirm = "03-confirm"
        case worktrees = "08-worktrees"
        case sessions = "09-sessions"
        case caches = "10-caches"
        case build = "11-build"
        case agentData = "12-agentdata"
        case confirmSim = "13-confirm-sim"
        case confirmSimUnlocked = "13b-confirm-sim-ticked"
        case confirmAgent = "14-confirm-agent"
    }

    private var outputDir: URL {
        let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AgentSweeperSnapshots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testRenderAllScreens() throws {
        var written: [String] = []
        for vi in [false, true] {
            UserDefaults.standard.set(vi ? "vi" : "en", forKey: SettingsKey.language)
            for (themeName, palette) in [("dark", Palette.dark), ("light", Palette.light)] {
                for screen in Screen.allCases {
                    let view = makeScreen(screen).environment(\.palette, palette)
                    let url = outputDir.appendingPathComponent("\(screen.rawValue)-\(themeName)-\(vi ? "vi" : "en").png")
                    let size = try render(view, to: url)
                    XCTAssertEqual(size.width, 1232, accuracy: 1)
                    XCTAssertEqual(size.height, 752, accuracy: 1)
                    written.append(url.path)
                }
            }
        }
        // Short content (groups collapsed) at the default size and full-screen width: the action
        // bar must sit right under the content, inside the capped column.
        UserDefaults.standard.set("en", forKey: SettingsKey.language)
        for (name, size) in [("02s-simulators-short", CGSize(width: 1232, height: 752)),
                             ("02w-simulators-short-fullscreen", CGSize(width: 1920, height: 1080)),
                             ("10w-caches-fullscreen", CGSize(width: 1920, height: 1080))] {
            let s = store()
            let c: Category = name.hasPrefix("10") ? .caches : .simulators
            s.route = .category(c)
            if c == .simulators {
                s.update(.simulators) { page in
                    for g in s.groups(.simulators) { page.collapsed[g.id] = true }
                }
            }
            let url = outputDir.appendingPathComponent("\(name)-dark-en.png")
            _ = try render(SnapshotFrame(store: s, size: size).environment(\.palette, .dark), to: url, size: size)
            written.append(url.path)
        }
        // Mid-rescan: 2 of 6 categories done, older numbers faded, spinners and header progress.
        for (name, route, lang, palette) in [("15-scanning-overview", Route.overview, "vi", Palette.dark),
                                             ("15-scanning-overview", Route.overview, "en", Palette.light),
                                             ("15b-scanning-simulators", Route.category(.simulators), "en", Palette.dark)] {
            UserDefaults.standard.set(lang, forKey: SettingsKey.language)
            let s = store()
            s.beginScan(s.categories)
            for c in [Category.caches, .build] { s.apply(.finished(s.scan(c))) }
            s.route = route
            let theme = palette.isDark ? "dark" : "light"
            let url = outputDir.appendingPathComponent("\(name)-\(theme)-\(lang).png")
            _ = try render(SnapshotFrame(store: s).environment(\.palette, palette), to: url)
            written.append(url.path)
        }
        // Sorted by size (descending) with the first row's detail panel open.
        do {
            UserDefaults.standard.set("vi", forKey: SettingsKey.language)
            let s = store()
            s.route = .category(.caches)
            s.update(.caches) { $0.sort = ColumnSort(column: .size, ascending: true) }
            let group = s.groups(.caches).first
            s.update(.caches) { $0.detail = group?.rows.first?.id; if let g = group { $0.collapsed[g.id] = false } }
            let url = outputDir.appendingPathComponent("16-sorted-detail-dark-vi.png")
            _ = try render(SnapshotFrame(store: s).environment(\.palette, .dark), to: url)
            written.append(url.path)
        }
        // Overview with the chart, live reading and a category changed after its scan (artboard 1c).
        for (lang, palette) in [("vi", Palette.dark), ("en", Palette.light)] {
            UserDefaults.standard.set(lang, forKey: SettingsKey.language)
            let s = store()
            s.noteChange(.build)
            let size = CGSize(width: 1232, height: 900)
            let url = outputDir.appendingPathComponent("17-overview-live-\(palette.isDark ? "dark" : "light")-\(lang).png")
            _ = try render(SnapshotFrame(store: s, size: size).environment(\.palette, palette), to: url, size: size)
            written.append(url.path)
        }
        // Your files: both pages with a row's detail open, their confirmation, and the off state.
        defer { L10n.override = nil }
        for (lang, palette) in [("en", Palette.dark), ("vi", Palette.light)] {
            L10n.override = lang == "vi" ? .vi : .en   // independent of what other suites left in L10n.defaults
            let theme = palette.isDark ? "dark" : "light"
            for c in Category.fileCategories {
                let s = store()
                s.route = .category(c)
                let group = s.groups(c).first(where: { $0.rows.contains(where: { $0.isSelectable }) })
                s.update(c) { $0.detail = group?.rows.first?.id; if let g = group { $0.collapsed[g.id] = false } }
                let name = c == .installers ? "19-installers" : "20-screenshots"
                let url = outputDir.appendingPathComponent("\(name)-\(theme)-\(lang).png")
                _ = try render(SnapshotFrame(store: s).environment(\.palette, palette), to: url)
                written.append(url.path)
                let sheet = store()
                sheet.route = .category(c)
                sheet.update(c) { $0.selection.set(sheet.scan(c).items.filter(\.isSelectable), selected: true) }
                sheet.requestClean(c)
                XCTAssertNotNil(sheet.confirm, "\(c) offers a confirmation")
                let curl = outputDir.appendingPathComponent("\(name)-confirm-\(theme)-\(lang).png")
                _ = try render(SnapshotFrame(store: sheet).environment(\.palette, palette), to: curl)
                written.append(curl.path)
            }
            let provider = SampleScanProvider(stepDelay: 0)
            for c in Category.fileCategories { provider.setEnabled(c, false) }
            let off = SweeperStore(provider: provider)
            off.load(provider.allScans().filter { !$0.category.isUserFiles }, at: Date())
            XCTAssertFalse(off.isEnabled(.installers))
            for (name, route) in [("21-files-off", Route.category(.screenshots)), ("21b-overview-files-off", Route.overview)] {
                off.route = route
                let size = CGSize(width: 1232, height: route == .overview ? 900 : 752)
                let url = outputDir.appendingPathComponent("\(name)-\(theme)-\(lang).png")
                _ = try render(SnapshotFrame(store: off, size: size).environment(\.palette, palette), to: url, size: size)
                written.append(url.path)
            }
        }
        // Chart tooltip two days back (hover state).
        do {
            UserDefaults.standard.set("vi", forKey: SettingsKey.language)
            let s = store()
            let size = CGSize(width: 900, height: 360)
            let card = FreeSpaceCard(store: s, hover: Date().addingTimeInterval(-2 * 86_400)).padding(20)
                .frame(width: size.width, height: size.height).background(Palette.dark.bg)
            let url = outputDir.appendingPathComponent("18-chart-hover-dark-vi.png")
            _ = try render(card.environment(\.palette, .dark), to: url, size: size)
            written.append(url.path)
        }
        // History sheet opened from the chart marker, scrolled to this morning's run.
        do {
            UserDefaults.standard.set("vi", forKey: SettingsKey.language)
            let s = store()
            let run = CleanupRun.make(s.history).first!
            let size = CGSize(width: 760, height: 620)
            let sheet = HistorySheet(history: s.history, home: s.provider.displayHome, focus: run.minute, onClose: {})
                .frame(width: size.width, height: size.height).background(Palette.dark.bg)
            let url = outputDir.appendingPathComponent("19-history-sheet-dark-vi.png")
            _ = try render(sheet.environment(\.palette, .dark).environment(\.isSnapshot, true), to: url, size: size)
            written.append(url.path)
        }
        // Kept groups: the app-open reason sits next to the group title.
        do {
            UserDefaults.standard.set("vi", forKey: SettingsKey.language)
            let s = store()
            s.route = .category(.caches)
            s.update(.caches) { $0.filter = .keep }
            let url = outputDir.appendingPathComponent("20-caches-kept-dark-vi.png")
            _ = try render(SnapshotFrame(store: s).environment(\.palette, .dark), to: url)
            written.append(url.path)
        }
        // Same overview idle and mid-rescan: cards must keep their size and position.
        for (name, scanning) in [("21a-overview-idle", false), ("21b-overview-rescan", true)] {
            UserDefaults.standard.set("vi", forKey: SettingsKey.language)
            let s = store()
            s.noteChange(.build)
            if scanning {
                s.beginScan(s.categories)
                for c in [Category.caches, .sessions] { s.apply(.finished(s.scan(c))) }
            }
            let size = CGSize(width: 1232, height: 960)
            let url = outputDir.appendingPathComponent("\(name)-dark-vi.png")
            _ = try render(SnapshotFrame(store: s, size: size).environment(\.palette, .dark), to: url, size: size)
            written.append(url.path)
        }
        // Running pages (SPEC §15.4) with made-up rows, and the stop confirmations.
        for (lang, palette) in [("en", Palette.dark), ("vi", Palette.light), ("en", Palette.light), ("vi", Palette.dark)] {
            L10n.override = lang == "vi" ? .vi : .en
            let theme = palette.isDark ? "dark" : "light"
            for page in RunningPage.allCases {
                let s = store()
                s.applyRunning(SampleScanProvider.sampleRunning(now: Date()))
                s.route = .running(page)
                let url = outputDir.appendingPathComponent("22-running-\(page.rawValue)-\(theme)-\(lang).png")
                _ = try render(SnapshotFrame(store: s).environment(\.palette, palette), to: url)
                written.append(url.path)
            }
            // MCP servers declared for every project: one row for the copies of each.
            do {
                let s = store()
                s.applyRunning(SampleScanProvider.sampleMCPCopies(now: Date()))
                s.route = .running(.mcp)
                let url = outputDir.appendingPathComponent("22b-running-mcp-copies-\(theme)-\(lang).png")
                _ = try render(SnapshotFrame(store: s).environment(\.palette, palette), to: url)
                written.append(url.path)
            }
            for (name, page, force) in [("23-stop-sessions", RunningPage.sessions, false), ("23b-stop-docker", .docker, false),
                                        ("23c-force-stop", .mcp, true)] {
                let s = store()
                s.applyRunning(SampleScanProvider.sampleRunning(now: Date()))
                s.route = .running(page)
                let rows = s.runningItems(page).filter(\.isSelectable)
                s.stop = StopModel(items: force ? Array(rows.prefix(1)) : rows, force: force)
                XCTAssertNotNil(s.stop, name)
                let url = outputDir.appendingPathComponent("\(name)-\(theme)-\(lang).png")
                _ = try render(SnapshotFrame(store: s).environment(\.palette, palette), to: url)
                written.append(url.path)
            }
        }
        // Overview with the "Running now" card (SPEC §15.4).
        for (lang, palette) in [("en", Palette.dark), ("vi", Palette.light)] {
            L10n.override = lang == "vi" ? .vi : .en
            let s = store()
            s.applyRunning(SampleScanProvider.sampleRunning(now: Date()))
            XCTAssertNotNil(s.runningOverview)
            s.route = .overview
            let size = CGSize(width: 1232, height: 1200)
            let url = outputDir.appendingPathComponent("24-overview-running-\(palette.isDark ? "dark" : "light")-\(lang).png")
            _ = try render(SnapshotFrame(store: s, size: size).environment(\.palette, palette), to: url, size: size)
            written.append(url.path)
        }
        print("SNAPSHOTS:\n" + written.joined(separator: "\n"))
    }

    // MARK: Screens

    private func store() -> SweeperStore {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        let cal = Calendar(identifier: .gregorian)
        s.load(provider.allScans(), at: cal.date(bySettingHour: 9, minute: 48, second: 0, of: Date()) ?? Date())
        return s
    }

    private func makeScreen(_ screen: Screen) -> AnyView {
        let s = store()
        // Mirror the selections drawn in the design.
        s.update(.simulators) { page in
            page.selection.set(Array(s.scan(.simulators).items.prefix(4)), selected: true)
        }
        s.update(.agentData) { page in
            page.selection.set(s.scan(.agentData).items.filter { $0.title == "~/.agent-browser" }, selected: true)
        }
        switch screen {
        case .overview: s.route = .overview
        case .simulators: s.route = .category(.simulators)
        case .worktrees: s.route = .category(.worktrees)
        case .sessions: s.route = .category(.sessions)
        case .caches: s.route = .category(.caches)
        case .build: s.route = .category(.build)
        case .agentData: s.route = .category(.agentData)
        case .confirm:
            s.route = .overview
            s.requestSafeClean()
        case .confirmSim, .confirmSimUnlocked:
            s.route = .category(.simulators)
            s.requestClean(.simulators)
            if screen == .confirmSimUnlocked { s.confirm?.set(.permanentSimulatorDelete, true) }
        case .confirmAgent:
            s.route = .category(.agentData)
            s.requestClean(.agentData)
        }
        return AnyView(SnapshotFrame(store: s))
    }

    private func render<V: View>(_ view: V, to url: URL, size: CGSize = CGSize(width: 1232, height: 752)) throws -> CGSize {
        let renderer = ImageRenderer(content: view.environment(\.isSnapshot, true).frame(width: size.width, height: size.height))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { throw NSError(domain: "snapshot", code: 1) }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "snapshot", code: 2) }
        try png.write(to: url)
        return CGSize(width: CGFloat(cg.width) / renderer.scale, height: CGFloat(cg.height) / renderer.scale)
    }
}

/// The window content, with the pending confirmation drawn as a centered sheet over a scrim
/// (ImageRenderer cannot show real sheets).
private struct SnapshotFrame: View {
    @ObservedObject var store: SweeperStore
    var size = CGSize(width: 1232, height: 752)
    @Environment(\.palette) private var p

    var body: some View {
        ZStack(alignment: .top) {
            MainContent(store: store)
            if let model = store.confirm {
                p.scrim
                ConfirmSheet(model: model, home: store.provider.displayHome, scans: store.scans, onCancel: {}, onConfirm: { _ in })
                    .shadow(color: p.shadow, radius: 30, y: 12)
                    .padding(.top, 40)
            }
            if let model = store.stop {
                p.scrim
                StopSheet(model: model, all: store.running?.items ?? [], onCancel: {}, onConfirm: { _ in })
                    .shadow(color: p.shadow, radius: 30, y: 12)
                    .padding(.top, 40)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}
