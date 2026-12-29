import XCTest
import SwiftUI
import AppKit

/// Renders screens 5 (Settings › General), 6 (Settings › Automatic) and 16 (onboarding, 3 steps) in
/// dark/light × EN/VI through `ImageRenderer`. Settings live in a throwaway UserDefaults suite and the
/// data mirrors docs/design (no folder is read). Images go to `$SNAPSHOT_DIR` or a temp folder.
@MainActor
final class SettingsSnapshotTests: XCTestCase {
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        suiteName = "AgentSweeperTests.m4snap." + UUID().uuidString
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

    private func settingsModel() -> SettingsModel {
        let s = AppSettings(defaults: suite)
        s.projectFolders = [ProjectFolder(path: SampleScanProvider.sources, source: .auto, bookmark: nil)]
        s.autoCleanEnabled = true   // as drawn in screen 6
        let m = SettingsModel(settings: s, systemLanguage: { .en }, systemIsDark: { true },
                              volumeFree: { $0 == "/" ? 20_000_000_000 : 51_000_000_000 },
                              volumeName: { $0 == "/" ? "Macintosh HD" : ($0 as NSString).lastPathComponent })
        m.folderExists = { _ in true }
        m.setRepoCount(45, for: SampleScanProvider.sources)
        return m
    }

    private func onboarding(step: Int) -> OnboardingModel {
        let o = OnboardingModel(settings: settingsModelForOnboarding())
        o.setResult(FolderSuggester.Result(
            suggestions: [.init(path: SampleScanProvider.sources, repoCount: 45,
                                sessions: ["Claude Code": 321, "Cursor": 57, "Windsurf": 3],
                                totalSessions: 381, recommended: true, accessible: true)],
            skipped: [SampleScanProvider.sampleHome + "/Sites": ""]))
        o.step = step
        return o
    }

    private func settingsModelForOnboarding() -> SettingsModel {
        let m = SettingsModel(settings: AppSettings(defaults: suite), systemLanguage: { .en }, systemIsDark: { true })
        return m
    }

    /// Settings is a popup over the main window: the page stays behind it.
    func testSettingsPopupInMainWindow() throws {
        defer { L10n.override = nil }
        L10n.override = .en
        let provider = SampleScanProvider(stepDelay: 0)
        let store = SweeperStore(provider: provider)
        store.load(provider.allScans(), at: Date())
        store.openSettings(.general)
        XCTAssertTrue(store.showingSettings)
        XCTAssertEqual(store.route, .overview, "the page behind stays")
        let m = settingsModel()
        let view = MainContent(store: store, settings: m).frame(width: 1232, height: 752)
        let url = outputDir.appendingPathComponent("05b-settings-page-dark-en.png")
        let size = try render(view, palette: .dark, to: url)
        XCTAssertEqual(size.width, 1232, accuracy: 1)
        print("SNAPSHOT: \(url.path)")
    }

    func testRenderM4Screens() throws {
        var written: [String] = []
        for vi in [false, true] {
            L10n.override = vi ? .vi : .en
            for (themeName, palette) in [("dark", Palette.dark), ("light", Palette.light)] {
                let suffix = "\(themeName)-\(vi ? "vi" : "en")"
                for tab in SettingsTab.allCases {
                    let m = settingsModel()
                    let view = SettingsContent(model: m, tab: .constant(tab))
                        .frame(width: 640)
                        .fixedSize(horizontal: false, vertical: true)
                    let name: String
                    switch tab {
                    case .general: name = "05-settings-general"
                    case .automatic: name = "06-settings-auto"
                    case .files: name = "22-settings-files"
                    case .running: name = "28-settings-running"
                    }
                    let size = try render(view, palette: palette, to: outputDir.appendingPathComponent("\(name)-\(suffix).png"))
                    XCTAssertEqual(size.width, 640, accuracy: 1)
                    written.append(outputDir.appendingPathComponent("\(name)-\(suffix).png").path)
                }
                // Automatic cleaning off (the default): its options are dimmed and locked.
                let off = settingsModel()
                off.setAutoClean(false)
                let offURL = outputDir.appendingPathComponent("06-settings-auto-off-\(suffix).png")
                _ = try render(SettingsContent(model: off, tab: .constant(.automatic))
                    .frame(width: 640)
                    .fixedSize(horizontal: false, vertical: true), palette: palette, to: offURL)
                written.append(offURL.path)
                for step in 1...3 {
                    let url = outputDir.appendingPathComponent("16-onboarding-step\(step)-\(suffix).png")
                    let view = OnboardingView(model: onboarding(step: step), home: SampleScanProvider.sampleHome)
                    let size = try render(view, palette: palette, to: url)
                    XCTAssertEqual(size.width, OnboardingView.size.width, accuracy: 1)
                    XCTAssertEqual(size.height, OnboardingView.size.height, accuracy: 1)
                    written.append(url.path)
                }
            }
        }
        print("SETTINGS SNAPSHOTS:\n" + written.joined(separator: "\n"))
    }

    /// The onboarding switches language and theme the moment a choice is made: same model, two renders.
    func testOnboardingRerendersAfterLanguageChange() throws {
        L10n.override = nil
        let o = onboarding(step: 1)
        o.settings.language = .en
        let en = try render(OnboardingView(model: o), palette: .dark, to: outputDir.appendingPathComponent("16-switch-en.png"))
        o.settings.language = .vi
        XCTAssertEqual(L("Continue"), "Tiếp tục")
        let vi = try render(OnboardingView(model: o), palette: .dark, to: outputDir.appendingPathComponent("16-switch-vi.png"))
        XCTAssertEqual(en, vi)
    }

    /// Step 2 grows with the folders found or added: it has to scroll inside the fixed window and leave
    /// room for the footer, or Continue ends up below the window's edge.
    func testLongFolderStepScrollsAboveTheFooter() throws {
        for lang in [AppLanguage.en, .vi] {
            L10n.override = lang
            let o = onboarding(step: 2)
            for i in 1...6 { o.addManual("/tmp/example/projects-\(i)") }
            let scroll = try scrollView(of: o)
            let document = try XCTUnwrap(scroll.documentView)
            XCTAssertGreaterThan(document.frame.height, scroll.contentView.bounds.height, "the step scrolls (\(lang))")
            _ = try render(OnboardingView(model: o, home: SampleScanProvider.sampleHome), palette: .light,
                           to: outputDir.appendingPathComponent("16-onboarding-step2-long-\(lang).png"))
        }
    }

    /// The other steps have a fixed content: they fit without scrolling.
    func testFixedStepsFitWithoutScrolling() throws {
        for lang in [AppLanguage.en, .vi] {
            L10n.override = lang
            for step in [1, 3] {
                let scroll = try scrollView(of: onboarding(step: step))
                let document = try XCTUnwrap(scroll.documentView)
                XCTAssertLessThanOrEqual(document.frame.height, scroll.contentView.bounds.height + 1, "step \(step) (\(lang))")
            }
        }
    }

    /// Lays the onboarding out in a window of its own size (never shown) and returns the step's scroll
    /// view, after checking that it sits between the title bar and the footer.
    private func scrollView(of model: OnboardingModel) throws -> NSScrollView {
        Typo.registerBundledFonts()
        let host = NSHostingView(rootView: OnboardingView(model: model, home: SampleScanProvider.sampleHome)
            .environment(\.palette, .light)
            .environment(\.locale, L10n.locale()))
        let size = OnboardingView.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        func find(_ v: NSView) -> NSScrollView? {
            (v as? NSScrollView) ?? v.subviews.lazy.compactMap(find).first
        }
        let scroll = try XCTUnwrap(find(host), "the step is in a scroll view")
        let frame = scroll.convert(scroll.bounds, to: host)
        let top = host.isFlipped ? frame.minY : size.height - frame.maxY
        let bottom = host.isFlipped ? size.height - frame.maxY : frame.minY
        XCTAssertGreaterThanOrEqual(top, 44 - 1, "below the title bar")
        XCTAssertGreaterThanOrEqual(bottom, 40, "room for the footer")
        XCTAssertLessThanOrEqual(bottom, 90, "only the footer is below")
        return scroll
    }

    private func render<V: View>(_ view: V, palette: Palette, to url: URL) throws -> CGSize {
        let renderer = ImageRenderer(content: view
            .environment(\.palette, palette)
            .environment(\.isSnapshot, true)
            .environment(\.locale, L10n.locale()))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { throw NSError(domain: "snapshot", code: 1) }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "snapshot", code: 2) }
        try png.write(to: url)
        return CGSize(width: CGFloat(cg.width) / renderer.scale, height: CGFloat(cg.height) / renderer.scale)
    }
}
