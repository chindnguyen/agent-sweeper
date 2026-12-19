import XCTest

/// SPEC §4.2 (allowlist) and §4.3 (symlinks).
///
/// System paths ("/", "/System"…) are only ever given to the pure `PathAllowlist.check`. Executor
/// refusal tests use `RecordingFileOps`, which never deletes anything, and assert it was not called.
final class AllowlistTests: XCTestCase {
    var env: TestEnv!

    override func setUpWithError() throws { env = try TestEnv() }
    override func tearDown() { env.cleanup() }

    func testAllowlistDecisions() throws {
        let a = PathAllowlist(home: env.home)
        let inside = try env.mkdir(env.home + "/cache/thing")
        XCTAssertTrue(a.check(inside).isAllowed)

        XCTAssertFalse(a.check("/").isAllowed)
        XCTAssertFalse(a.check(env.home).isAllowed, "HOME itself")
        XCTAssertFalse(a.check(env.home + "/").isAllowed, "HOME itself with a trailing slash")
        XCTAssertFalse(a.check("/System").isAllowed)
        XCTAssertFalse(a.check("/System/Library/CoreServices").isAllowed)
        XCTAssertFalse(a.check("/Library/Caches/foo").isAllowed)
        XCTAssertFalse(a.check("/Applications/Xcode.app").isAllowed)
        XCTAssertFalse(a.check("/Volumes/External").isAllowed, "volume root")
        XCTAssertFalse(a.check("/a/b").isAllowed, "fewer than 3 components")
        XCTAssertFalse(a.check("/private/tmp").isAllowed, "a root itself")
        XCTAssertFalse(a.check("relative/path/here").isAllowed)
        XCTAssertFalse(a.check(env.home + "/cache/../../outside").isAllowed, "dot-dot")
        XCTAssertFalse(a.check(env.outside + "/x").isAllowed, "outside every root")
        XCTAssertFalse(a.check(env.home + "/.ssh").isAllowed)
        XCTAssertFalse(a.check(env.home + "/.ssh/id_ed25519").isAllowed)
        XCTAssertFalse(a.check(env.home + "/Library").isAllowed)
        XCTAssertFalse(a.check(env.home + "/.claude").isAllowed)
        try env.mkdir(env.home + "/.claude/projects")
        XCTAssertTrue(a.check(env.home + "/.claude/projects/-x-y").isAllowed)
        XCTAssertTrue(a.check("/private/tmp/agent-sweeper-test-nonexistent").isAllowed, "under /private/tmp")
        XCTAssertFalse(a.check(env.home + "/no/such/parent").isAllowed, "parent cannot be resolved")
    }

    func testProjectFoldersThatAreSystemLocationsAreIgnored() {
        let a = PathAllowlist(home: env.home, projectFolders: ["/", "/Library", "/System/Volumes", "/Volumes"])
        XCTAssertEqual(a.roots, [env.home, "/private/tmp"])
        XCTAssertFalse(a.check("/Library/Developer/foo").isAllowed)
    }

    /// Pure check only (nothing is executed): the folder holding this test's sources stands in for a
    /// project folder, because temp folders live under /private/var, which is never an allowed root.
    func testProjectFolderIsAllowedRoot() throws {
        let testsDir = ((#filePath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let proj = try XCTUnwrap(FS.realpath(testsDir))
        let a = PathAllowlist(home: env.home, projectFolders: [proj])
        XCTAssertTrue(a.roots.contains(proj))
        XCTAssertTrue(a.check(proj + "/AgentSweeperTests").isAllowed)
        XCTAssertFalse(a.check(proj).isAllowed, "the project folder itself")
        XCTAssertFalse(PathAllowlist(home: env.home, projectFolders: [env.outside]).roots.contains(env.outside),
                       "folders under /private/var are never roots")
    }

    func testExecutorRefusesPathOutsideAllowlist() throws {
        let victim = try env.write(env.outside + "/data/file.txt")
        let dir = (victim as NSString).deletingLastPathComponent
        let ops = RecordingFileOps()
        let out = env.executor(fileOps: ops).execute([env.pathItem(dir), env.pathItem(dir, trash: true)], trigger: .manual)
        XCTAssertEqual(out.map(\.result), [.skipped, .skipped])
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.exists(victim))
        XCTAssertEqual(env.history.load().map(\.result), [.skipped, .skipped])
    }

    func testExecutorRefusesHomeItselfAndShortPaths() throws {
        let ops = RecordingFileOps()
        var homeItem = env.pathItem(env.home)
        homeItem.action = .delete([env.home])
        var short = homeItem
        short.path = "/nonexistent-as-test/x"
        short.action = .trash([short.path])
        let out = env.executor(fileOps: ops).execute([homeItem, short], trigger: .manual)
        XCTAssertEqual(out.map(\.result), [.skipped, .skipped])
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testDeleteOfSymlinkRemovesOnlyTheLink() throws {
        let target = try env.write(env.outside + "/precious/data.txt", "do not lose")
        let targetDir = (target as NSString).deletingLastPathComponent
        try env.mkdir(env.home + "/caches")
        let link = env.home + "/caches/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: targetDir)

        let out = env.executor().execute([env.pathItem(link)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(link), "link removed")
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "do not lose", "target untouched")
    }

    func testTrashOfSymlinkIsRefused() throws {
        let target = try env.write(env.outside + "/precious/data.txt")
        try env.mkdir(env.home + "/sessions")
        let link = env.home + "/sessions/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: (target as NSString).deletingLastPathComponent)
        let ops = RecordingFileOps()
        let out = env.executor(fileOps: ops).execute([env.pathItem(link, category: .sessions, trash: true)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.isSymlink(link))
        XCTAssertTrue(FS.exists(target))
    }

    func testSymlinkedParentPointingOutsideIsRefused() throws {
        let victim = try env.write(env.outside + "/real/victim/file.txt")
        let escape = env.home + "/escape"
        try FileManager.default.createSymbolicLink(atPath: escape, withDestinationPath: env.outside + "/real")
        let viaLink = escape + "/victim"
        XCTAssertTrue(FS.isDirectory(viaLink), "reachable through the link")
        XCTAssertFalse(PathAllowlist(home: env.home).check(viaLink).isAllowed)

        let ops = RecordingFileOps()
        let out = env.executor(fileOps: ops).execute([env.pathItem(viaLink)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.exists(victim))
    }

    func testDeleteInsideAllowlistWorks() throws {
        let dir = try env.mkdir(env.home + "/.npm/_cacache")
        try env.write(dir + "/a/b.bin")
        let out = env.executor().execute([env.pathItem(dir)], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(dir))
    }
}
