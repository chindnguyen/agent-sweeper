import XCTest
import SwiftUI
import AppKit

/// The sidebar grouped by benefit (DESIGN §4): the "Free up disk" figure, and renders at the
/// smallest window size with the user's files on and off. Sample data only.
@MainActor
final class SidebarTests: XCTestCase {
    override func tearDown() { L10n.override = nil }

    private func item(_ id: String, _ c: Category, _ safety: Safety, _ bytes: Int64) -> CleanItem {
        CleanItem(id: id, category: c, title: id, path: "/Users/x/\(id)", repoPath: nil, safety: safety, reason: "r",
                  bytes: bytes, lastUsed: nil, action: safety == .keep ? nil : .trash(["/Users/x/\(id)"]))
    }

    func testFreeUpDiskCountsSafeAndReviewButNeverKept() {
        let scans: [Category: CategoryScan] = [
            .caches: CategoryScan(category: .caches, items: [item("a", .caches, .safe, 100), item("b", .caches, .keep, 1_000)]),
            .agentData: CategoryScan(category: .agentData, items: [item("c", .agentData, .review, 20)]),
            .installers: CategoryScan(category: .installers, items: [item("d", .installers, .safe, 5)]),
        ]
        let stats = OverviewStats(scans: scans, categories: Category.allCases)
        XCTAssertEqual(stats.diskBytes(enabled: { _ in false }), 120, "kept items and turned-off files do not count")
        XCTAssertEqual(stats.diskBytes(enabled: { $0 == .installers }), 125)
        XCTAssertEqual(stats.card(.caches)?.selectableBytes, 100)
    }

    func testSampleSidebarFigureMatchesItsCategories() {
        let provider = SampleScanProvider(stepDelay: 0)
        let store = SweeperStore(provider: provider)
        store.load(provider.allScans(), at: Date())
        let stats = store.overview
        let expected = store.categories
            .filter { !$0.isUserFiles || store.isEnabled($0) }
            .flatMap { store.scan($0).items }
            .filter(\.isSelectable)
            .reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        XCTAssertGreaterThan(expected, 0)
        XCTAssertEqual(stats.diskBytes(enabled: store.isEnabled), expected)
    }

    /// The new group titles fit next to a wide size without being cut, in both languages.
    func testFittingWidthStaysInRange() {
        XCTAssertGreaterThanOrEqual(SidebarWidth.fitting, SidebarWidth.standard)
        XCTAssertLessThanOrEqual(SidebarWidth.fitting, SidebarWidth.range.upperBound)
    }

    /// The smallest window (960×560): the list scrolls, Settings and the disk stay visible.
    func testRenderSidebarAtMinimumSize() throws {
        var written: [String] = []
        for (lang, palette) in [(AppLanguage.en, Palette.dark), (.vi, Palette.light)] {
            L10n.override = lang
            for filesOn in [true, false] {
                let provider = SampleScanProvider(stepDelay: 0)
                for c in Category.fileCategories { provider.setEnabled(c, filesOn) }
                let store = SweeperStore(provider: provider)
                store.load(provider.allScans().filter { filesOn || !$0.category.isUserFiles }, at: Date())
                store.route = .category(.caches)
                let name = "22-sidebar-min-\(filesOn ? "files-on" : "files-off")-\(palette.isDark ? "dark" : "light")-\(lang.rawValue)"
                written.append(try render(MainContent(store: store), palette: palette, name: name, size: CGSize(width: 960, height: 560)))
            }
        }
        print("SIDEBAR SNAPSHOTS:\n" + written.joined(separator: "\n"))
    }

    private var outputDir: URL {
        let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AgentSweeperSnapshots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func render<V: View>(_ view: V, palette: Palette, name: String, size: CGSize) throws -> String {
        let url = outputDir.appendingPathComponent(name + ".png")
        let renderer = ImageRenderer(content: view
            .environment(\.palette, palette)
            .environment(\.isSnapshot, true)
            .environment(\.locale, L10n.locale())
            .frame(width: size.width, height: size.height))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { throw NSError(domain: "snapshot", code: 1) }
        XCTAssertEqual(CGFloat(cg.width), size.width * 2, accuracy: 2)
        guard let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw NSError(domain: "snapshot", code: 2)
        }
        try png.write(to: url)
        return url.path
    }
}
