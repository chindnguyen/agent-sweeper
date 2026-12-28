import XCTest

/// Claude Code's temporary files (SPEC §5.6) and Xcode's export folders (§5.4). The temporary folders are
/// made inside the TestEnv, and the process list is always faked.
final class TempFileScannerTests: ScannerTestCase {
    private struct FakeDetails: ProcessDetailsReading {
        var folders: [Int32: String] = [:]
        var starts: [Int32: Date] = [:]
        var open: [Int32: [String]] = [:]
        var programs: [Int32: String] = [:]
        func executablePath(_ pid: Int32) -> String? { programs[pid] }
        func openFiles(_ pid: Int32) -> [String] { open[pid] ?? [] }
        func startTime(_ pid: Int32) -> Date? { starts[pid] }
        func workingDirectory(_ pid: Int32) -> String? { folders[pid] ?? (pid == getpid() ? "/" : nil) }
    }

    private var root: String { env.base + "/claude-501" }
    private var temp: String { env.base + "/T" }
    private let id = "0b0e5a52-1111-4222-8333-444455556666"
    private let project = "-w-app"

    /// `ps` rows besides the test's own; nil = `ps` fails.
    private func tmpCtx(_ rows: [String]? = [], folders: [Int32: String] = [:], starts: [Int32: Date] = [:],
                     open: [Int32: [String]] = [:], programs: [Int32: String] = [:], running: Set<String> = []) -> ScanContext {
        let runner = RecordingRunner()
        runner.fake = { args in
            guard args.contains("pid=,ppid=,args=") else { return nil }
            guard let rows else { return ShellResult(out: "", err: "no", code: 1) }
            return ShellResult(out: (["\(getpid()) 1 xctest"] + rows).joined(separator: "\n"), err: "", code: 0)
        }
        var c = ctx(running: running, runner: runner)
        c.claudeTempDir = root
        c.userTempDir = temp
        c.processDetails = FakeDetails(folders: folders, starts: starts, open: open, programs: programs)
        return c
    }

    @discardableResult
    private func session(_ id: String? = nil, days: Double = 5, bytes: Int = 1_500_000) throws -> String {
        let p = root + "/" + project + "/" + (id ?? self.id)
        try env.write(p + "/scratchpad/result.txt", String(repeating: "x", count: bytes))
        try age(root, days: days)
        return p
    }

    private func only(_ c: ScanContext, file: StaticString = #file, line: UInt = #line) async throws -> CleanItem {
        let items = await scan(AgentDataScanner(), c)
        XCTAssertEqual(items.count, 1, file: file, line: line)
        return try XCTUnwrap(items.first, file: file, line: line)
    }

    private func daysAgo(_ d: Double) -> Date { Date().addingTimeInterval(-d * 86400) }

    // MARK: Claude Code

    func testOldSessionIsToReviewAndGoesToTheTrash() async throws {
        let p = try session()
        let it = try await only(tmpCtx())
        XCTAssertEqual(it.safety, .review)
        XCTAssertEqual(it.action, .trash([p]))
        XCTAssertEqual(it.title, "-w-app · 0b0e5a52")
        XCTAssertFalse(it.sensitive)
        XCTAssertTrue(it.reason.hasSuffix(" · result.txt"), it.reason)
        XCTAssertNotNil(CLICleanSelector.refusal(it, categories: [.agentData]))
        XCTAssertNotNil(AutoCleanSelector.refusal(it, categories: Set(Category.allCases)))
        // No sign-in warning: that sheet is for agent folders.
        XCTAssertEqual(ConfirmModel(items: [it]).kind, .bulk)
        XCTAssertEqual(ConfirmModel(items: [it, env.pathItem(env.home + "/.kiro", category: .agentData, safety: .review, trash: true)]).kind, .agentData)
        XCTAssertEqual(FolderGrouping.defaultHint(for: it, home: env.home).id, "dir:" + root)
    }

    func testRecentSmallAndForeignFoldersAreNotOffered() async throws {
        try session(days: 2)
        var it = try await only(tmpCtx())
        XCTAssertEqual(it.safety, .keep)
        // An old folder whose transcript was written today, in another project's folder.
        try age(root, days: 5)
        try env.write(env.home + "/.claude/projects/-w-other/\(id).jsonl", "{\"cwd\":\"/w/other\"}\n")
        it = try await only(tmpCtx())
        XCTAssertEqual(it.safety, .keep)
        XCTAssertEqual(it.title, "other · 0b0e5a52")

        try session("1b0e5a52-1111-4222-8333-444455556666", bytes: 10)      // too small to matter
        try session("shared-cache")                                          // not a session
        let outside = try env.mkdir(env.outside + "/2b0e5a52-1111-4222-8333-444455556666")
        try env.write(outside + "/x", String(repeating: "x", count: 1_500_000))
        try FileManager.default.createSymbolicLink(atPath: root + "/" + project + "/2b0e5a52-1111-4222-8333-444455556666", withDestinationPath: outside)
        _ = try await only(tmpCtx())
    }

    func testRunningSessionsKeepTheirFiles() async throws {
        let p = try session()
        let old = daysAgo(1), before = daysAgo(9)
        func safety(_ rows: [String]?, folders: [Int32: String] = [:], starts: [Int32: Date] = [:]) async throws -> Safety {
            try await only(tmpCtx(rows, folders: folders, starts: starts)).safety
        }
        let named = try await safety(["20 1 claude --resume \(id)"], folders: [20: "/w/x"], starts: [20: old])
        XCTAssertEqual(named, .keep, "its own id")
        let sameProject = try await safety(["20 1 claude"], folders: [20: "/w/app"], starts: [20: old])
        XCTAssertEqual(sameProject, .keep, "an unnamed session of the same project")
        let longRunning = try await safety(["20 1 claude --resume 9b0e5a52-1111-4222-8333-444455556666"], folders: [20: "/w/x"], starts: [20: before])
        XCTAssertEqual(longRunning, .keep, "used while that process was already running")
        let noStart = try await safety(["20 1 claude"], folders: [20: "/w/x"])
        XCTAssertEqual(noStart, .keep, "start time unknown")
        let noFolder = try await safety(["20 1 claude"], starts: [20: old])
        XCTAssertEqual(noFolder, .keep, "working folder unknown")
        let shell = try await safety(["20 1 zsh"], folders: [20: p + "/scratchpad"])
        XCTAssertEqual(shell, .keep, "a shell in it")
        let server = try await safety(["20 1 node \(p)/scratchpad/server.js"])
        XCTAssertEqual(server, .keep, "a program from it")
        let unreadable = try await safety(nil)
        XCTAssertEqual(unreadable, .keep, "processes unknown")

        let resumedInside = try await safety(["20 1 claude --resume 9b0e5a52-1111-4222-8333-444455556666"], folders: [20: "/w/app"], starts: [20: old])
        XCTAssertEqual(resumedInside, .keep, "it may have switched to this one with /resume")

        let elsewhere = try await safety(["20 1 claude", "21 1 claude --resume 9b0e5a52-1111-4222-8333-444455556666"],
                                         folders: [20: "/w/x", 21: "/w/y"], starts: [20: old, 21: old])
        XCTAssertEqual(elsewhere, .review, "neither can be this session")
    }

    func testClaudeCodeIsRecognizedHoweverItWasStarted() async throws {
        let sdk = "node --max-old-space-size=4096 /w/node_modules/@anthropic-ai/claude-agent-sdk/cli.js"
        for args in ["claude", "/Users/me/.local/share/claude/versions/2.1.0 --resume", sdk,
                     "node --no-warnings /opt/lib/node_modules/@anthropic-ai/claude-code/cli.js"] {
            XCTAssertTrue(ClaudeTempFiles.isClaudeCode(args: args, program: nil), args)
        }
        XCTAssertFalse(ClaudeTempFiles.isClaudeCode(args: "node /w/claude-notes/server.js", program: "/usr/local/bin/node"))
        // Only the program file tells.
        try session()
        let it = try await only(tmpCtx(["20 1 2.1.0"], folders: [20: "/w/x"], starts: [20: daysAgo(6)],
                                       programs: [20: "/Users/me/.local/share/claude/versions/2.1.0"]))
        XCTAssertEqual(it.safety, .keep)

        XCTAssertTrue(ClaudeTempFiles.projectNames("/w/cafe\u{301}").isSuperset(of: ["-w-caf-", "-w-cafe-"]))
        XCTAssertEqual(ClaudeTempFiles.projectKey(String(repeating: "a", count: 230)).count, 200)
    }

    func testNumberedScratchpads() async throws {
        let p = root + "/s/123456789012"
        try env.write(p + "/scratchpad/a/b/c/d/e/f/g/old", String(repeating: "x", count: 1_500_000))
        try env.write(root + "/bash-edit-diff/123456789012/big", String(repeating: "x", count: 1_500_000))
        try age(root, days: 5)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 500_000_000)],
                                              ofItemAtPath: p + "/scratchpad/a/b/c/d/e/f/g/old")
        let claude = "20 1 claude --args-from-env"
        let it = try await only(tmpCtx())
        XCTAssertEqual(it.safety, .review, it.reason)
        XCTAssertEqual(it.action, .trash([p]))
        XCTAssertEqual(it.title, "Scratchpad 123456789012")

        let running = try await only(tmpCtx([claude], folders: [20: "/w/app"], starts: [20: daysAgo(6)]))
        XCTAssertEqual(running.safety, .keep, "that process was there when it was last used")
        let writing = try await only(tmpCtx(["20 1 esbuild"], open: [20: [p + "/scratchpad/out.log"]]))
        XCTAssertEqual(writing.safety, .keep)
        XCTAssertEqual(writing.reason, "In use by esbuild")
        let neighbour = try await only(tmpCtx(["20 1 esbuild"], open: [20: [p + "3/scratchpad/out.log"]]))
        XCTAssertEqual(neighbour.safety, .review)

        try env.write(p + "/scratchpad/a/b/c/d/e/f/g/new")
        let deep = try await only(tmpCtx())
        XCTAssertEqual(deep.safety, .keep, "a change at any depth counts")
    }

    /// The number says nothing: the session is the one whose transcript declares the folder.
    func testNumberedScratchpadBelongsToTheSessionThatDeclaresIt() async throws {
        let p = root + "/s/123456789012"
        try env.write(p + "/scratchpad/old", String(repeating: "x", count: 1_500_000))
        try age(root, days: 5)
        let projects = env.home + "/.claude/projects"
        func transcript(_ project: String, _ id: String, _ text: String, days: Double = 4.5) throws {
            let t = try env.write(projects + "/" + project + "/" + id + ".jsonl", "{\"cwd\":\"/w/app\",\"text\":\"\(text)\"}\n")
            try age(t, days: days)
        }
        func current(_ folder: String, _ args: String = "claude --args-from-env") async throws -> CleanItem {
            try await only(tmpCtx(["20 1 " + args], folders: [20: folder], starts: [20: daysAgo(1)]))
        }
        let unknown = "Could not tell which Claude Code session it belongs to"
        var it = try await current("/w/x")
        XCTAssertEqual(it.safety, .keep)
        XCTAssertEqual(it.reason, unknown)

        // Mentioned, and a longer number declared: neither is this folder's session.
        try transcript("-w-other", "9b0e5a52-1111-4222-8333-444455556666", "ls \(p)/scratchpad; Scratchpad directory: \(p)3/scratchpad")
        it = try await current("/w/x")
        XCTAssertEqual(it.reason, unknown)

        try transcript("-w-app", id, "a\\n - Scratchpad directory: \(p)/scratchpad — always use it")
        it = try await current("/w/x")
        XCTAssertEqual(it.safety, .review, it.reason)
        XCTAssertEqual(it.action, .trash([p]))
        XCTAssertEqual(it.title, "app · 123456789012")
        // Reopened, nothing written since.
        for (folder, args) in [("/w/app", "claude --args-from-env"), ("/w/x", "claude --resume \(id)")] {
            it = try await current(folder, args)
            XCTAssertEqual(it.reason, "A running Claude Code session may be using it", args)
        }
        // The re-check before a clean applies the same rule.
        let listed = try await current("/w/x")
        let reopened = tmpCtx(["20 1 claude --args-from-env"], folders: [20: "/w/app"], starts: [20: Date()])
        guard case .current(let cur) = AgentDataScanner().recheck(listed, reopened) else { return XCTFail() }
        XCTAssertEqual(cur.safety, .keep)

        // A second session that declares it, in a folder of its own, counts as well.
        try transcript("-w-moved", "8b0e5a52-1111-4222-8333-444455556666", "Scratchpad directory: \(p)/scratchpad")
        it = try await current("/w/moved")
        XCTAssertEqual(it.safety, .keep)
        // The session went on without touching its scratchpad.
        try transcript("-w-app", id, "Scratchpad directory: \(p)/scratchpad.", days: 0.5)
        it = try await only(tmpCtx())
        XCTAssertEqual(it.safety, .keep)
    }

    /// Claude Desktop reopens a session whose worktree was removed in a new one: the first lines keep the old folder.
    func testScratchpadOfASessionThatMovedIsKept() async throws {
        let numbered = root + "/s/123456789012"
        try env.write(numbered + "/scratchpad/old", String(repeating: "x", count: 1_500_000))
        try session()
        let t = env.home + "/.claude/projects/-w-app/\(id).jsonl"
        try env.write(t, "{\"cwd\":\"/w/app\",\"text\":\"Scratchpad directory: \(numbered)/scratchpad\"}\n{\"cwd\":\"/w/new\"}\n")
        try age(t, days: 4.5)
        func items(_ folder: String) async -> [CleanItem] {
            await scan(AgentDataScanner(), tmpCtx(["20 1 claude --args-from-env"], folders: [20: folder], starts: [20: daysAgo(1)]))
        }
        let moved = await items("/w/new"), other = await items("/w/x")
        XCTAssertEqual(moved.map(\.safety), [.keep, .keep])
        XCTAssertEqual(other.map(\.safety), [.review, .review])

        // Another transcript cannot be read: it may belong to the numbered one too.
        let locked = try env.write(env.home + "/.claude/projects/-w-b/9b0e5a52-1111-4222-8333-444455556666.jsonl", "{}")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked) }
        let unsure = await items("/w/x")
        XCTAssertEqual(unsure.first { $0.path == numbered }?.reason, "Could not tell which Claude Code session it belongs to")
    }

    func testOnlyTranscriptsWrittenSinceTheFolderWasMadeCount() async throws {
        let p = root + "/s/123456789012"
        try env.write(p + "/scratchpad/old", String(repeating: "x", count: 1_500_000))
        try age(root, days: 5)
        let t = try env.write(env.home + "/.claude/projects/-w-app/\(id).jsonl", "{\"cwd\":\"/w/app\",\"text\":\"Scratchpad directory: \(p)/scratchpad\"}\n")
        try age(t, days: 7)
        let before = try await only(tmpCtx())
        XCTAssertEqual(before.title, "Scratchpad 123456789012")
        try age(t, days: 4.5)
        let after = try await only(tmpCtx())
        XCTAssertEqual(after.title, "app · 123456789012")
    }

    /// A transcript only grows: what was read is remembered, and a line cut by the last read is still found.
    func testGrowingTranscriptIsReadOn() throws {
        let line = "Scratchpad directory: \(root)/s/111111111111/scratchpad"
        let p = try env.write(env.base + "/grow.jsonl", String(repeating: "z", count: 300) + String(line.dropLast(20)))
        XCTAssertEqual(ClaudeTranscripts.numbers(in: p, root: root), [])
        let h = try XCTUnwrap(FileHandle(forWritingAtPath: p))
        try h.seekToEnd()
        try h.write(contentsOf: Data(line.suffix(20).utf8))
        XCTAssertEqual(ClaudeTranscripts.numbers(in: p, root: root), ["111111111111"])
        try h.write(contentsOf: Data(line.replacingOccurrences(of: "111111111111", with: "222222222222").utf8))
        try h.close()
        XCTAssertEqual(ClaudeTranscripts.numbers(in: p, root: root), ["111111111111", "222222222222"])
        try env.write(p, "{}")   // replaced by a shorter one
        XCTAssertEqual(ClaudeTranscripts.numbers(in: p, root: root), [])
    }

    func testDeclarationsAreFoundAnywhereInATranscript() throws {
        let root = "/private/tmp/claude-501"
        let text = String(repeating: "é", count: 301) + "Scratchpad directory: \(root)/s/111111111111/scratchpad — "
            + String(repeating: "y", count: 500) + "Scratchpad directory: /tmp/claude-501/s/222222222222/scratchpad\\n"
            + "Scratchpad directory: /tmp/claude-502/s/333333333333/scratchpad Scratchpad directory: \(root)/s/444444444444/other"
        let p = try env.write(env.base + "/t.jsonl", text)
        for chunk in [1, 7, 64, 333, 1 << 20] {
            XCTAssertEqual(ClaudeTranscripts.read(p, root: root, chunk: chunk), ["111111111111", "222222222222"], "chunk \(chunk)")
        }
        XCTAssertNil(ClaudeTranscripts.read(env.base + "/none.jsonl", root: root))
    }

    func testFolderLayouts() {
        let r = "/private/tmp/claude-501/"
        XCTAssertEqual(ClaudeTempFiles.folder(r + "s/123456789012"), .numbered("123456789012"))
        XCTAssertEqual(ClaudeTempFiles.folder(r + "-w-app/" + id.uppercased()), .session(id: id, project: "-w-app"))
        for p in [r + "s", r + "s/12", r + "s/1234567890ab", r + "s/123456789012/scratchpad", r + "-w-app/123456789012",
                  r + "bash-edit-diff/1-2-abc", "/private/tmp/claude-/s/123456789012", "/private/tmp/other/s/123456789012"] {
            XCTAssertNil(ClaudeTempFiles.folder(p), p)
        }
    }

    /// The real reader, on this process.
    func testOpenFilesOfAProcess() throws {
        let p = try env.write(env.base + "/open.txt")
        let h = try XCTUnwrap(FileHandle(forReadingAtPath: p))
        XCTAssertTrue(DarwinProcessDetails().openFiles(getpid()).contains(p))
        try h.close()
        XCTAssertFalse(DarwinProcessDetails().openFiles(getpid()).contains(p))
    }

    func testSessionStartedAfterTheScanIsKeptByTheRecheck() async throws {
        let p = try session()
        let it = try await only(tmpCtx())
        let busy = tmpCtx(["20 1 claude --resume=\(id)"], folders: [20: "/w/app"], starts: [20: Date()])
        guard case .current(let cur) = AgentDataScanner().recheck(it, busy) else { return XCTFail() }
        XCTAssertEqual(cur.safety, .keep)
        guard case .current(let same) = AgentDataScanner().recheck(it, tmpCtx()) else { return XCTFail() }
        XCTAssertEqual(same.action, it.action)
        try FileManager.default.removeItem(atPath: p)
        guard case .gone = AgentDataScanner().recheck(it, tmpCtx()) else { return XCTFail() }
    }

    func testGitLinksThatCrossTheFolderKeepIt() async throws {
        let git = GitFixture(env: env)
        let p = try session()
        func makeRepo(_ path: String) throws {
            try env.mkdir(path)
            try git.git(path, "init", "-q", "-b", "main")
            try git.git(path, "commit", "-q", "--allow-empty", "-m", "init")
        }
        // A clone of its own, with a worktree next to it: both move together.
        try makeRepo(p + "/scratchpad/clone")
        try git.git(p + "/scratchpad/clone", "worktree", "add", "-q", "-b", "inner", p + "/scratchpad/wt")
        try age(root, days: 5)
        let own = try await only(tmpCtx())
        XCTAssertEqual(own.safety, .review, own.reason)

        // That clone with a worktree elsewhere.
        try git.git(p + "/scratchpad/clone", "worktree", "add", "-q", "-b", "outer", env.outside + "/wt")
        try age(root, days: 5)
        let linkedOut = try await only(tmpCtx())
        XCTAssertEqual(linkedOut.safety, .keep)
        XCTAssertNil(linkedOut.action)

        // A worktree of a repo elsewhere.
        try FileManager.default.removeItem(atPath: p)
        try session()
        try makeRepo(env.outside + "/repo")
        try git.git(env.outside + "/repo", "worktree", "add", "-q", "-b", "agent", p + "/scratchpad/deep/wt")
        try age(root, days: 5)
        let linkedIn = try await only(tmpCtx())
        XCTAssertEqual(linkedIn.safety, .keep)
        XCTAssertTrue(linkedIn.reason.contains("scratchpad/deep/wt"), linkedIn.reason)
    }

    // MARK: Xcode

    private func export(_ name: String, days: Double) throws -> String {
        let p = temp + "/XcodeDistPipeline.~~~" + name
        try env.write(p + "/Root/Payload/x")
        try age(p, days: days)
        return p
    }

    func testExportLeftoversAreOneItemToReview() async throws {
        let a = try export("aaaaaa", days: 3), b = try export("bbbbbb", days: 2)
        _ = try export("cccccc", days: 0.2)   // may still be going on
        try age(env.mkdir(temp + "/OtherTool.abc"), days: 9)
        let found = await scan(DerivedDataScanner(), tmpCtx())
        let it = try XCTUnwrap(found.first)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(it.safety, .review)
        XCTAssertEqual(it.action, .delete([a, b]))
        XCTAssertNotNil(AutoCleanSelector.refusal(it, categories: [.build]))

        for busy in [tmpCtx(["20 1 /usr/bin/xcodebuild -exportArchive"]), tmpCtx(nil), tmpCtx(["20 1 ditto"], open: [20: [a + "/Root/x"]]), tmpCtx(running: [KnownApp.xcode.bundleID])] {
            let kept = await scan(DerivedDataScanner(), busy)
            XCTAssertEqual(kept.first?.safety, .keep)
            XCTAssertNil(kept.first?.action)
            XCTAssertEqual(kept.first?.bytes, FS.allocatedSize(a) + FS.allocatedSize(b), "the size of all of them")
        }

        // Written to since the scan: the whole item is skipped.
        try env.write(b + "/Root/new")
        guard case .current(let cur) = DerivedDataScanner().recheck(it, tmpCtx()) else { return XCTFail() }
        XCTAssertEqual(cur.safety, .keep)
    }

    func testOnlyExportFoldersInTheTemporaryFolderAreAllowed() throws {
        let a = try export("aaaaaa", days: 3)
        let other = try env.mkdir(temp + "/OtherTool.abc")
        let link = temp + "/XcodeDistPipeline.~~~linked"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: other)
        let list = PathAllowlist(home: env.home, userTemp: temp)
        XCTAssertTrue(list.check(a).isAllowed)
        for p in [other, link, temp, a + "/Root", try env.write(temp + "/XcodeDistPipeline.~~~file00"), try env.mkdir(other + "/XcodeDistPipeline.~~~inside"), try env.mkdir(temp + "/XcodeDistPipeline.x")] {
            XCTAssertFalse(list.check(p).isAllowed, p)
        }
        XCTAssertFalse(PathAllowlist(home: env.home).check(a).isAllowed)
    }

    func testExecutorDeletesOnlyTheListedExports() async throws {
        let a = try export("aaaaaa", days: 3), gone = try export("bbbbbb", days: 3), fresh = try export("cccccc", days: 0)
        let c = tmpCtx()
        let found = await scan(DerivedDataScanner(), c)
        let rechecker = DefaultRechecker(idleDays: 0)
        rechecker.custom[.build] = { DerivedDataScanner().recheck($0, c) }
        let ex = Executor(policy: ExecutorPolicy(home: env.home, userTempDir: temp), rechecker: rechecker, runningApps: FakeRunningApps(),
                          history: env.history, isRoot: { false })
        // macOS or Xcode removed one since the scan: the rest is still cleaned.
        try FileManager.default.removeItem(atPath: gone)
        let out = ex.execute(found, trigger: .manual)
        XCTAssertEqual(out.map(\.result), [.done], out.first?.reason ?? "")
        XCTAssertFalse(FS.exists(a))
        XCTAssertTrue(FS.exists(fresh))
    }

    /// The first measurement that includes temporary files does not report them as growth; later ones do.
    func testOldLeftoversAreNotReportedAsGrowth() {
        let gb = GrowthDetector.gb, t0 = Date(timeIntervalSince1970: 1_800_000_000), id = XcodeExportFiles.itemID
        func findings(_ d: LedgerData, _ t: Date) -> [GrowthFinding] { GrowthDetector.afterMeasure(.build, data: d, now: t, th: GrowthThresholds()) }
        var d = LedgerData()
        d.categories["build"] = [SizePoint(t: t0, b: gb / 2)]   // written by an earlier version
        let checkout = "/w/app/build/dd"   // found since the same version
        d.record(.build, sizes: ["a": gb / 2, id: 18 * gb, checkout: 8 * gb], titles: [:], profiles: [:], at: t0 + 3600)
        XCTAssertEqual(findings(d, t0 + 3600), [])
        XCTAssertEqual(GrowthDetector.topGrowers(d, window: 7 * 86_400, now: t0 + 3600, limit: 5), [])
        d.record(.build, sizes: ["a": gb / 2, id: 30 * gb, checkout: 8 * gb], titles: [:], profiles: [:], at: t0 + 7200)
        XCTAssertEqual(Set(findings(d, t0 + 7200).map(\.kind)), [.fastGrowth, .categoryGrowth])

        // What an earlier version would have listed is still new.
        var known = LedgerData()
        known.categories["build"] = [SizePoint(t: t0, b: gb / 2)]
        known.record(.build, sizes: ["/h/Library/Developer/Xcode/DerivedData/App-x": 8 * gb], titles: [:], profiles: [:], at: t0 + 3600)
        XCTAssertTrue(findings(known, t0 + 3600).map(\.kind).contains(.newLarge))

        var later = LedgerData()
        later.record(.build, sizes: ["a": gb / 2], titles: [:], profiles: [:], at: t0)
        later.record(.build, sizes: ["a": gb / 2, id: 6 * gb], titles: [:], profiles: [:], at: t0 + 3600)
        XCTAssertEqual(findings(later, t0 + 3600).map(\.kind), [.newLarge])
    }

    /// A fake HOME never shows this Mac's own temporary files.
    func testFakeHomeHasNoTemporaryFolders() {
        XCTAssertNil(TempFolders.claude(home: env.home))
        XCTAssertNil(TempFolders.user(home: env.home))
        XCTAssertEqual(TempFolders.user(home: NSHomeDirectory())?.hasPrefix("/private/var/folders/"), true)
    }
}
