import XCTest
import SwiftUI
import AppKit

/// Sharing after a cleanup (SPEC §9.3): when the card shows, what it counts, what the shared text
/// holds (never a path or a name), and how long it stays.
@MainActor
final class ShareTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = nil }

    private func outcome(_ c: Category, _ bytes: Int64, _ result: ExecutionResult = .done,
                         path: String = "/Users/secret-name/src/private-repo/.claude/worktrees/x",
                         action: CleanAction? = nil, dryRun: Bool = false) -> ExecutionOutcome {
        let item = CleanItem(id: UUID().uuidString, category: c, title: "private-repo-title", path: path, repoPath: nil,
                             safety: .safe, reason: "r", bytes: bytes, lastUsed: nil, action: action ?? .delete([path]))
        return ExecutionOutcome(item: item, result: result, reason: "r", dryRun: dryRun)
    }

    private func disk(_ free: Int64) -> DiskStatus { DiskStatus(name: "Macintosh HD", totalBytes: 1000 * gb, freeBytes: free) }

    private func sample() -> [ExecutionOutcome] {
        [outcome(.worktrees, 41 * gb), outcome(.simulators, 12 * gb), outcome(.caches, 8 * gb),
         outcome(.build, 2_200_000_000), outcome(.caches, 3 * gb, .skipped), outcome(.sessions, 1 * gb, .failed)]
    }

    // MARK: When

    func testShowsFrom5GBOfDoneOutcomesOnManualCleansOnly() {
        XCTAssertNotNil(ShareSummary.make(outcomes: [outcome(.caches, 5 * gb)], trigger: .manual, before: nil, after: nil, history: []))
        XCTAssertNil(ShareSummary.make(outcomes: [outcome(.caches, 5 * gb - 1)], trigger: .manual, before: nil, after: nil, history: []))
        XCTAssertNil(ShareSummary.make(outcomes: [outcome(.caches, 50 * gb)], trigger: .auto, before: nil, after: nil, history: []),
                     "automatic cleaning never suggests sharing")
        // Skipped and failed items free nothing; shutdowns are not cleaning.
        let notDone = [outcome(.caches, 9 * gb, .skipped), outcome(.caches, 9 * gb, .failed),
                       outcome(.simulators, 9 * gb, action: .simctlShutdown(udid: "U"))]
        XCTAssertNil(ShareSummary.make(outcomes: notDone, trigger: .manual, before: nil, after: nil, history: []))
    }

    func testStoppedProcessesAreNeverCountedAsReclaimed() {
        // Stopping a process frees memory, not disk (SPEC §15): never a share card, never in the total.
        XCTAssertNil(ShareSummary.make(outcomes: [outcome(.processes, 50 * gb)], trigger: .manual, before: nil, after: nil, history: []))
        let s = ShareSummary.make(outcomes: [outcome(.caches, 5 * gb), outcome(.processes, 50 * gb)], trigger: .manual,
                                  before: nil, after: nil, history: [])
        XCTAssertEqual(s?.bytes, 5 * gb)
        XCTAssertEqual(s?.parts.map(\.category), [.caches])
        let history = [
            HistoryEntry(date: Date(), category: .processes, path: "pid 1234 · node", action: .delete, bytes: 50 * gb,
                         result: .done, reason: "", trigger: .manual),
        ]
        XCTAssertEqual(ShareSummary.lifetime(history).bytes, 0)
        XCTAssertEqual(ShareSummary.lifetime(history).runs, 0)
    }

    // MARK: What it counts

    func testCountsPartsFreeSpaceAndLifetime() throws {
        let now = Date()
        let history = [
            HistoryEntry(date: now.addingTimeInterval(-86_400), category: .caches, path: "/x", action: .delete, bytes: 100 * gb,
                         result: .done, reason: "", trigger: .auto),
            HistoryEntry(date: now.addingTimeInterval(-86_400), category: .caches, path: "/y", action: .delete, bytes: 7 * gb,
                         result: .skipped, reason: "", trigger: .auto),
            HistoryEntry(date: now.addingTimeInterval(-3600), category: .simulators, path: "U", action: .simctlShutdown, bytes: 9 * gb,
                         result: .done, reason: "", trigger: .manual),
            HistoryEntry(date: now, category: .worktrees, path: "/z", action: .gitWorktreeRemove, bytes: 63_200_000_000,
                         result: .done, reason: "", trigger: .manual),
        ]
        let s = try XCTUnwrap(ShareSummary.make(outcomes: sample(), trigger: .manual, before: disk(84 * gb),
                                                after: disk(147 * gb), history: history))
        XCTAssertEqual(s.bytes, 63_200_000_000)
        XCTAssertEqual([s.done, s.skipped, s.failed], [4, 1, 1])
        XCTAssertEqual(s.parts.map(\.category), [.worktrees, .simulators, .caches, .build])
        XCTAssertEqual(s.top.count, 3)
        XCTAssertEqual(s.freeBefore, 84 * gb)
        XCTAssertEqual(s.freeAfter, 147 * gb)
        XCTAssertEqual(s.volume, "Macintosh HD")
        XCTAssertEqual(s.lifetimeBytes, 163_200_000_000, "done lines only, shutdowns left out")
        XCTAssertEqual(s.lifetimeRuns, 2)
        XCTAssertFalse(s.dryRun)
    }

    func testRounding() {
        XCTAssertEqual(ShareSummary.roundedGB(63_200_000_000, vietnamese: false), "63 GB")
        XCTAssertEqual(ShareSummary.roundedGB(10_000_000_000, vietnamese: false), "10 GB")
        XCTAssertEqual(ShareSummary.roundedGB(9_940_000_000, vietnamese: false), "9.9 GB")
        XCTAssertEqual(ShareSummary.roundedGB(5_000_000_000, vietnamese: false), "5 GB")
        XCTAssertEqual(ShareSummary.roundedGB(6_440_000_000, vietnamese: true), "6,4 GB")
    }

    // MARK: Text

    func testTextHasNumbersCategoriesAndLinkButNoNames() throws {
        let s = try XCTUnwrap(ShareSummary.make(outcomes: sample(), trigger: .manual, before: nil, after: nil, history: []))
        XCTAssertEqual(s.shareText,
                       "I just reclaimed 63 GB my AI coding agents left behind: 41 GB of old git worktrees, 12 GB of iOS simulators, "
                       + "8 GB of caches. Cleaned with Agent Sweeper → https://sweeper.chind.app/?ref=share")
        L10n.override = .vi
        XCTAssertEqual(s.shareText,
                       "Mình vừa lấy lại 63 GB ổ đĩa mà các AI coding agent bỏ lại: 41 GB git worktree cũ, 12 GB simulator iOS, "
                       + "8 GB cache. Dọn bằng Agent Sweeper → https://sweeper.chind.app/?ref=share")
        // The link is fixed text (its domain can contain the account name of the maintainer's Mac):
        // check everything around it.
        for text in [s.shareText.replacingOccurrences(of: ShareSummary.link, with: ""),
                     ShareSummary.imageLabel(.worktrees, 41 * gb)] {
            for secret in ["secret-name", "private-repo", "/Users", "Macintosh HD", NSUserName(), Host.current().localizedName ?? "∅"] {
                XCTAssertFalse(text.contains(secret), "\(secret) leaked into \(text)")
            }
        }
    }

    // MARK: How long it stays

    func testCardOutlivesItsOwnRescanButNotTheNext() {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.finishClean(sample(), freeBefore: disk(84 * gb))
        XCTAssertNotNil(s.share)
        s.apply(.completed(Date()))          // the rescan started by the clean
        XCTAssertNotNil(s.share, "stays through the rescan its own clean started")
        s.beginScan(s.categories)
        s.apply(.completed(Date()))          // the next scan
        XCTAssertNil(s.share)
        XCTAssertNil(s.report, "the banner it stood in for goes with it")
    }

    func testShutdownResultReplacesTheCard() {
        let s = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        s.finishClean(sample(), freeBefore: nil)
        XCTAssertNotNil(s.share)
        s.finishShutdown([outcome(.simulators, 0, action: .simctlShutdown(udid: "U"))])
        XCTAssertNil(s.share)
        s.apply(.completed(Date()))          // the simulators rescan
        XCTAssertNotNil(s.report, "the shutdown banner stays")
    }

    func testUnder5GBOrSwitchedOffKeepsTheBanner() {
        let s = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        s.finishClean([outcome(.caches, 2 * gb)], freeBefore: nil)
        XCTAssertNil(s.share)
        XCTAssertNotNil(s.report)
        s.sharePromptEnabled = { false }
        s.finishClean(sample(), freeBefore: nil)
        XCTAssertNil(s.share)
        XCTAssertNotNil(s.report)
    }

    func testDontSuggestAgainTurnsTheSettingOff() {
        let s = SweeperStore(provider: SampleScanProvider(stepDelay: 0))
        var disabled = false
        s.onDisableSharePrompt = { disabled = true }
        s.finishClean(sample(), freeBefore: nil)
        s.disableSharePrompt()
        XCTAssertTrue(disabled)
        XCTAssertNil(s.share)
    }

    func testSettingDefaultsOnAndIsEditable() {
        let suite = "AgentSweeperTests.share." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: d)
        XCTAssertTrue(settings.sharePrompt)
        settings.sharePrompt = false
        XCTAssertFalse(AppSettings(defaults: d).sharePrompt)
        XCTAssertTrue(SettingsKey.editable.contains(SettingsKey.sharePrompt))
    }

    // MARK: Snapshots (artboard ShareCard.dc.html A, B)

    func testRenderOverviewWithTheCard() throws {
        let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AgentSweeperSnapshots")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (lang, palette) in [(AppLanguage.en, Palette.dark), (.vi, Palette.light)] {
            L10n.override = lang
            let provider = SampleScanProvider(stepDelay: 0)
            let s = SweeperStore(provider: provider)
            s.load(provider.allScans(), at: Date())
            s.finishClean(sample(), freeBefore: disk(84 * gb))
            s.apply(.completed(Date()))
            XCTAssertNotNil(s.share)
            let size = CGSize(width: 1232, height: 900)
            let view = MainContent(store: s).environment(\.palette, palette).environment(\.isSnapshot, true)
                .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let cg = try XCTUnwrap(renderer.cgImage)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("24-share-card-\(palette.isDark ? "dark" : "light")-\(lang.rawValue).png"))
            var progress = CleanProgress(items: sample().map(\.item))
            for (i, o) in sample().prefix(2).enumerated() { progress.note(i, o.item, o) }
            progress.note(2, sample()[2].item, nil)
            let card = CleanProgressCard(progress: progress).padding(24).frame(width: 1184)
                .background(palette.bg).environment(\.palette, palette).environment(\.isSnapshot, true)
            let pr = ImageRenderer(content: card)
            pr.scale = 2
            let pcg = try XCTUnwrap(pr.cgImage)
            try XCTUnwrap(NSBitmapImageRep(cgImage: pcg).representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("24-clean-progress-\(palette.isDark ? "dark" : "light")-\(lang.rawValue).png"))
            let image = try XCTUnwrap(ShareImageView.png(try XCTUnwrap(s.share)))
            try image.write(to: dir.appendingPathComponent("24-share-image-\(lang.rawValue).png"))
        }
    }

    // MARK: Progress while cleaning

    func testProgressCountsEachOutcome() {
        let outs = sample()
        var p = CleanProgress(items: outs.map(\.item))
        XCTAssertEqual(p.total, 6)
        XCTAssertEqual(p.totalBytes, 41 * gb + 12 * gb + 8 * gb + 2_200_000_000 + 3 * gb + 1 * gb)
        p.note(0, outs[0].item, nil)
        XCTAssertEqual(p.finished, 0)
        XCTAssertEqual(p.currentCategory, .worktrees)
        for (i, o) in outs.enumerated() { p.note(i, o.item, nil); p.note(i, o.item, o) }
        XCTAssertEqual([p.finished, p.done, p.skipped, p.failed], [6, 4, 1, 1])
        XCTAssertEqual(p.bytes, 63_200_000_000)
        XCTAssertEqual(p.fraction, 1)
    }

    func testExecutorReportsProgressBeforeAndAfterEachItem() throws {
        let env = try TestEnv()
        defer { env.cleanup() }
        let a = try env.pathItem(env.mkdir(env.home + "/cache-a"))
        let b = try env.pathItem(env.mkdir(env.home + "/cache-b"))
        var events: [(Int, Bool)] = []
        let out = env.executor(rechecker: PassThroughRechecker(), fileOps: RecordingFileOps())
            .execute([a, b], trigger: .manual) { i, _, outcome in events.append((i, outcome != nil)) }
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(events.map(\.0), [0, 0, 1, 1])
        XCTAssertEqual(events.map(\.1), [false, true, false, true])
    }

    func testDryRunShowsWhatWouldBeFreed() throws {
        let outs = [outcome(.caches, 6 * gb, dryRun: true)]
        let s = try XCTUnwrap(ShareSummary.make(outcomes: outs, trigger: .manual, before: disk(89 * gb),
                                                after: disk(89 * gb), history: []))
        XCTAssertTrue(s.dryRun)
        XCTAssertEqual(s.freeAfter, 95 * gb)
    }

    // MARK: Image

    func testImageIs1200x630() throws {
        let s = try XCTUnwrap(ShareSummary.make(outcomes: sample(), trigger: .manual, before: nil, after: nil, history: []))
        let data = try XCTUnwrap(ShareImageView.png(s))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(rep.pixelsWide, 1200)
        XCTAssertEqual(rep.pixelsHigh, 630)
    }
}
