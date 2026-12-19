import XCTest

/// `tools/demo-home.sh` (screenshots and demos): it fills a fake HOME inside the TestEnv sandbox, and
/// the scanners find every category in it with the tiers the screenshots rely on. The refusal tests
/// only pass paths the script must reject before it writes anything.
final class DemoHomeTests: ScannerTestCase {
    private var script: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("tools/demo-home.sh").path
    }

    private func run(_ args: [String]) -> ShellResult {
        ProcessRunner().run("/bin/bash", [script] + args, environment: ProcessInfo.processInfo.environment)
    }

    func testFillsAFakeHomeTheScannersRead() async throws {
        let r = run(["--small", env.home])
        XCTAssertEqual(r.code, 0, r.err)
        let c = ctx(folders: [env.home + "/Developer"])

        let worktrees = await scan(WorktreeScanner(), c)
        XCTAssertEqual(try item(worktrees, "/checkout-copy-a1b2c3").safety, .safe)
        XCTAssertEqual(try item(worktrees, "/pricing-table-9f8e7d").safety, .keep, "unpushed commit")
        XCTAssertEqual(try item(worktrees, "/onboarding-flow-5c6d7e").safety, .keep, "modified file")
        XCTAssertEqual(try item(worktrees, "/color-tokens-1e2f3a").safety, .keep, "recently used")
        XCTAssertEqual(try item(worktrees, "/ingest-retry-3b4c5d").safety, .safe, "folder gone")

        let caches = await scan(CacheScanner(), c)
        XCTAssertEqual(try item(caches, "/.npm/_cacache").safety, .safe)
        XCTAssertEqual(try item(caches, "/chromium-1169").safety, .safe)
        XCTAssertEqual(try item(caches, "/chromium-1181").safety, .keep)
        XCTAssertEqual(items(caches, containing: "/_npx/"), 3)

        let build = await scan(DerivedDataScanner(), c)
        XCTAssertEqual(try item(build, "/DemoStore-bqzkxlrmhwtdfa").safety, .safe, "project gone")
        XCTAssertEqual(try item(build, "/PixelLab-cnhgfxuvzpqoib").safety, .safe, "not built for 30+ days")
        XCTAssertEqual(try item(build, "/DemoBudget-ehdkqmzpwlvyrs").safety, .keep)

        let sessions = await scan(SessionScanner(), c)
        XCTAssertGreaterThanOrEqual(sessions.filter { $0.safety == .safe }.count, 5)

        let agents = await scan(AgentDataScanner(), c)
        // --small files leave every agent folder nearly empty: one "Empty agent folders" group, to review.
        XCTAssertFalse(agents.isEmpty)
        XCTAssertTrue(agents.allSatisfy { $0.safety == .review })
    }

    func testRefusesTheRealHomeAndNonEmptyFolders() throws {
        XCTAssertEqual(run(["--small", NSHomeDirectory()]).code, 2)
        XCTAssertEqual(run(["/"]).code, 2)
        try env.write(env.home + "/existing.txt")
        XCTAssertEqual(run(["--small", env.home]).code, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: env.home), ["existing.txt"])
    }

    private func items(_ items: [CleanItem], containing s: String) -> Int {
        items.filter { $0.path.contains(s) }.count
    }
}
