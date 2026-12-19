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
}
