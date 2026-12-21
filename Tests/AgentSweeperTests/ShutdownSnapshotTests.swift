import XCTest
import SwiftUI
import AppKit

/// Renders the Simulators page (Running filter: who holds each device, "Shut down…") and the Shut down
/// sheet (held: checkbox locked / unlocked; unheld) in dark/light × EN/VI. Sample data only: the
/// UDIDs are made up and the sample provider cannot re-check simulators, so nothing can run.
/// Images go to `$SNAPSHOT_DIR` or a temp folder.
@MainActor
final class ShutdownSnapshotTests: XCTestCase {
    override func tearDown() { L10n.override = nil }

    private var outputDir: URL {
        let dir = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AgentSweeperSnapshots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func store() -> SweeperStore {
        let provider = SampleScanProvider(stepDelay: 0)
        let s = SweeperStore(provider: provider)
        s.load(provider.allScans(), at: Date())
        s.route = .category(.simulators)
        s.update(.simulators) { $0.filter = .running }
        return s
    }

    func testRenderShutdownScreens() throws {
        var written: [String] = []
        for vi in [false, true] {
            L10n.override = vi ? .vi : .en
            for (themeName, palette) in [("dark", Palette.dark), ("light", Palette.light)] {
                let suffix = "\(themeName)-\(vi ? "vi" : "en")"
                let page = store()
                XCTAssertEqual(page.groups(.simulators).flatMap(\.rows).filter(\.canShutDown).count, 2)
                written.append(try render(Frame(store: page), palette: palette, name: "17-simulators-running-\(suffix)"))

                for (variant, pick) in [("held", 0), ("held-ticked", 0), ("unheld", 1)] {
                    let s = store()
                    let running = s.scan(.simulators).items.filter(\.canShutDown)
                    s.requestShutdown([running[pick]])
                    XCTAssertEqual(s.shutdown?.requiresAcknowledgement, pick == 0)
                    XCTAssertEqual(s.shutdown?.canConfirm, pick == 1)
                    if variant == "held-ticked" { s.shutdown?.acknowledged = true; XCTAssertEqual(s.shutdown?.canConfirm, true) }
                    written.append(try render(Frame(store: s), palette: palette, name: "18-shutdown-\(variant)-\(suffix)"))
                }

                // Kept filter: runtime on the second line, "×2" on the two iPad (A16), "Large" on kept
                // devices from 5 GB, and the detail panel of the largest one with "Erase data…".
                let kept = store()
                kept.update(.simulators) { $0.filter = .keep }
                let erasable = kept.scan(.simulators).items.filter { $0.canErase && $0.safety == .keep }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
                let big = try XCTUnwrap(erasable.first)
                XCTAssertTrue(big.isLargeKeptSimulator)
                kept.update(.simulators) { $0.detail = big.id }
                written.append(try render(Frame(store: kept), palette: palette, name: "19-simulators-kept-\(suffix)"))
                kept.requestErase(big)
                XCTAssertEqual(kept.erase?.canConfirm, false)
                written.append(try render(Frame(store: kept), palette: palette, name: "20-erase-\(suffix)"))
            }
        }
        print("SHUTDOWN SNAPSHOTS:\n" + written.joined(separator: "\n"))
    }

    private func render<V: View>(_ view: V, palette: Palette, name: String) throws -> String {
        let url = outputDir.appendingPathComponent(name + ".png")
        let renderer = ImageRenderer(content: view
            .environment(\.palette, palette)
            .environment(\.isSnapshot, true)
            .environment(\.locale, L10n.locale())
            .frame(width: 1232, height: 752))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { throw NSError(domain: "snapshot", code: 1) }
        guard let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw NSError(domain: "snapshot", code: 2)
        }
        try png.write(to: url)
        return url.path
    }
}

/// The window with the pending Shut down sheet drawn over a scrim (ImageRenderer cannot show sheets).
private struct Frame: View {
    @ObservedObject var store: SweeperStore
    @Environment(\.palette) private var p

    var body: some View {
        ZStack(alignment: .top) {
            MainContent(store: store)
            if let model = store.shutdown {
                p.scrim
                ShutdownSheet(model: model, repos: store.scan(.simulators).repos, onCancel: {}, onConfirm: { _ in })
                    .shadow(color: p.shadow, radius: 30, y: 12)
                    .padding(.top, 40)
            }
            if let model = store.erase {
                p.scrim
                EraseSheet(model: model, repos: store.scan(.simulators).repos, onCancel: {}, onConfirm: { _ in })
                    .shadow(color: p.shadow, radius: 30, y: 12)
                    .padding(.top, 40)
            }
        }
        .frame(width: 1232, height: 752)
        .clipped()
    }
}
