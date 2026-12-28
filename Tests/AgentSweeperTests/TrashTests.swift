import XCTest

/// `trash` really moves to the Trash (SPEC §4). The test creates its own file in the temp sandbox
/// and trashes only that; the trashed copy is left in the Trash (named AgentSweeperTest-<uuid>).
final class TrashTests: XCTestCase {
    var env: TestEnv!

    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    func testTrashMovesItemToTheTrash() throws {
        let name = "AgentSweeperTest-" + UUID().uuidString
        let dir = try env.mkdir(env.home + "/.claude/projects/" + name)
        try env.write(dir + "/session.jsonl", "{\"cwd\":\"/gone\"}\n")

        let out = env.executor().execute([env.pathItem(dir, category: .sessions, trash: true)], trigger: .manual)
        let o = try XCTUnwrap(out.first)
        XCTAssertEqual(o.result, .done, o.reason)
        XCTAssertFalse(FS.exists(dir), "gone from its original place")
        let trashed = try XCTUnwrap(o.trashedTo.first)
        XCTAssertTrue(trashed.contains("/.Trash"), trashed)
        XCTAssertTrue(FS.exists(trashed + "/session.jsonl"), "recoverable from the Trash")
        XCTAssertEqual(env.history.load().last?.action, .trash)
    }

    /// Claude Code's temporary files are outside the home folder (SPEC §5.6).
    func testTrashMovesAFolderOutOfPrivateTmp() throws {
        let base = try env.mkdir("/private/tmp/AgentSweeperTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(atPath: base) }
        let dir = try env.mkdir(base + "/AgentSweeperTest-" + UUID().uuidString)
        try env.write(dir + "/result.txt", "x")
        let out = env.executor().execute([env.pathItem(dir, category: .agentData, safety: .review, trash: true)], trigger: .manual)
        let o = try XCTUnwrap(out.first)
        XCTAssertEqual(o.result, .done, o.reason)
        XCTAssertFalse(FS.exists(dir))
        XCTAssertTrue(FS.exists(try XCTUnwrap(o.trashedTo.first) + "/result.txt"), "recoverable from the Trash")
    }
}
