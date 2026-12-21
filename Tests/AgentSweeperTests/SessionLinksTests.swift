import XCTest

// SPEC §15.2 a: links that open a session in its app. Made-up ids and folders; nothing is opened.
final class SessionLinksTests: XCTestCase {
    let cli = "0a1b2c3d-1111-4222-8333-444455556666"
    let desktopID = "local_9f8e7d6c-1111-4222-8333-444455556666"

    private func session(heldBy: String?, id: String?) -> RunningItem {
        RunningItem(id: "1@1", group: .session, safety: .keep, reason: .activeRecently(ago: 60),
                    identity: ProcessIdentity(pid: 1, start: Date(timeIntervalSince1970: 1)), pgid: 1, title: "Claude Code",
                    command: "claude", cwd: "/Users/me/code/demo-app", ports: [], rssBytes: 1, cpuTime: 1, processCount: 1,
                    agent: "Claude Code", heldBy: heldBy, sessionID: nil, groupKey: nil, copies: 1, canStop: heldBy == nil,
                    hint: nil, agentSessionID: id)
    }

    struct FakeDesktop: DesktopSessionReading {
        var sessions: [String: DesktopSession]
        func session(cliSessionID: String) -> DesktopSession? { sessions[cliSessionID] }
        func sessions(cwd: String) -> [DesktopSession] { sessions.values.filter { $0.cwd == cwd }.sorted { $0.id < $1.id } }
    }

    func testResumeID() {
        XCTAssertEqual(RunningClassifier.resumeID("/x/native-binary/claude --output-format stream-json --resume=\(cli.uppercased())"), cli)
        XCTAssertEqual(RunningClassifier.resumeID("claude --resume \(cli) --verbose"), cli)
        XCTAssertEqual(RunningClassifier.resumeID("claude --session-id=\(cli)"), cli)
        XCTAssertNil(RunningClassifier.resumeID("claude --resume"))
        XCTAssertNil(RunningClassifier.resumeID("claude --resume not-a-uuid"))
        XCTAssertNil(RunningClassifier.resumeID("claude --args-from-env"))
    }

    func testDesktopSessionOpensInClaude() throws {
        let desktop = FakeDesktop(sessions: [cli: DesktopSession(id: desktopID, title: "Fix the login form")])
        let found = try XCTUnwrap(SessionLinks.resolve(session(heldBy: "Claude", id: cli), desktop: desktop))
        XCTAssertEqual(found.link, SessionLink(url: "claude://code/continue?session=" + desktopID, app: "Claude"))
        XCTAssertEqual(found.name, "Fix the login form")
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "Claude", id: "11111111-1111-4111-8111-111111111111"), desktop: desktop),
                     "not in Desktop's list: no link")
        let bad = FakeDesktop(sessions: [cli: DesktopSession(id: "local_x&y=z", title: nil)])
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "Claude", id: cli), desktop: bad), "an id the link would not accept")
        let elsewhere = FakeDesktop(sessions: [cli: DesktopSession(id: desktopID, title: "Other", cwd: "/Users/me/code/other")])
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "Claude", id: cli), desktop: elsewhere),
                     "a transcript matched to the wrong process: the folders disagree")
    }

    /// A session Desktop brought back has no transcript match: its folder decides, when only one fits.
    func testResumedDesktopSessionMatchesByFolder() {
        let cwd = "/Users/me/code/demo-app"
        var row = session(heldBy: "Claude", id: nil)
        row.identity = ProcessIdentity(pid: 1, start: Date(timeIntervalSince1970: 1_000))
        let active = DesktopSession(id: desktopID, title: "Fix the login form", cwd: cwd, lastActivity: Date(timeIntervalSince1970: 5_000))
        let stale = DesktopSession(id: "local_old", title: "Old", cwd: cwd, lastActivity: Date(timeIntervalSince1970: 10))
        let one = SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": active, "b": stale]))
        XCTAssertEqual(one[0].openLink?.url, "claude://code/continue?session=" + desktopID)
        XCTAssertEqual(one[0].sessionName, "Fix the login form")

        var other = active
        other.id = "local_two"
        XCTAssertNil(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": active, "c": other]))[0].openLink,
                     "two Desktop sessions could be it: no link")
        var row2 = row
        row2.id = "2@1"
        row2.identity = ProcessIdentity(pid: 2, start: Date(timeIntervalSince1970: 1_000))
        XCTAssertTrue(SessionLinks.annotate([row, row2], desktop: FakeDesktop(sessions: ["a": active])).allSatisfy { $0.openLink == nil },
                      "two processes in the folder: no link")
    }

    /// A transcript matched but Desktop does not list it (archived): no link, not a guess by folder.
    func testMatchedTranscriptNotListedGetsNoFolderGuess() {
        let cwd = "/Users/me/code/demo-app"
        var row = session(heldBy: "Claude", id: "11111111-1111-4111-8111-111111111111")
        row.identity = ProcessIdentity(pid: 1, start: Date(timeIntervalSince1970: 1_000))
        row.transcriptMatched = true
        let active = DesktopSession(id: desktopID, title: "Another session", cwd: cwd, lastActivity: Date(timeIntervalSince1970: 5_000))
        XCTAssertNil(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": active]))[0].openLink)
        row.transcriptMatched = false
        XCTAssertNotNil(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": active]))[0].openLink,
                        "an id from --resume only: the folder still decides")
    }

    func testFolderSpellingsCompareEqual() {
        XCTAssertEqual(SessionLinks.folderKey("/private/tmp/demo-app/"), "/tmp/demo-app")
        XCTAssertEqual(SessionLinks.folderKey("/private/var/folders/x"), "/var/folders/x")
        XCTAssertEqual(SessionLinks.folderKey("/private/tmpx"), "/private/tmpx")
        XCTAssertEqual(SessionLinks.folderKey("/"), "/")
        let desktop = FakeDesktop(sessions: [cli: DesktopSession(id: desktopID, title: "Fix", cwd: "/private/tmp/demo-app")])
        var row = session(heldBy: "Claude", id: cli)
        row.cwd = "/tmp/demo-app"
        XCTAssertNotNil(SessionLinks.resolve(row, desktop: desktop), "the same folder through /private")
    }

    /// Desktop reopened the session later (not at its own launch): its file was written then, while
    /// `lastActivityAt` stayed days old.
    func testSessionReopenedLaterMatchesByItsFileWrite() {
        let cwd = "/Users/me/code/demo-app"
        var row = session(heldBy: "Claude", id: nil)
        row.identity = ProcessIdentity(pid: 1, start: Date(timeIntervalSince1970: 500_000))
        row.heldBySince = Date(timeIntervalSince1970: 100)
        var s = DesktopSession(id: desktopID, title: "Fix the login form", cwd: cwd, lastActivity: Date(timeIntervalSince1970: 1_000))
        XCTAssertNil(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": s]))[0].openLink, "nothing recent: no guess")
        s.written = Date(timeIntervalSince1970: 500_010)
        XCTAssertEqual(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": s]))[0].sessionName, "Fix the login form")
        s.written = Date(timeIntervalSince1970: 590_000)
        XCTAssertNil(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": s]))[0].openLink,
                     "written long after the process started (a rename): not a sign of this process")
    }

    /// Desktop reopens its sessions at launch: none was active since the process started.
    func testReopenedDesktopSessionMatchesByFolder() {
        let cwd = "/Users/me/code/demo-app"
        var row = session(heldBy: "Claude", id: nil)
        row.identity = ProcessIdentity(pid: 1, start: Date(timeIntervalSince1970: 100_000))
        row.heldBySince = Date(timeIntervalSince1970: 99_950)
        let last = DesktopSession(id: desktopID, title: "Fix the login form", cwd: cwd, lastActivity: Date(timeIntervalSince1970: 90_000))
        let older = DesktopSession(id: "local_old", title: "Old", cwd: cwd, lastActivity: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": last]))[0].openLink?.url,
                       "claude://code/continue?session=" + desktopID, "the folder's only Desktop session")
        XCTAssertEqual(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": last, "b": older]))[0].sessionName,
                       "Fix the login form", "the most recently active one")
        var tie = last
        tie.id = "local_two"
        XCTAssertNil(SessionLinks.annotate([row], desktop: FakeDesktop(sessions: ["a": last, "c": tie]))[0].openLink,
                     "two equally recent: no link")
        var later = row
        later.heldBySince = Date(timeIntervalSince1970: 50_000)
        XCTAssertNil(SessionLinks.annotate([later], desktop: FakeDesktop(sessions: ["a": last]))[0].openLink,
                     "started long after Desktop: not a reopened session, so no guess")
    }

    func testEditorAndTerminalSessions() throws {
        let cursor = try XCTUnwrap(SessionLinks.resolve(session(heldBy: "Cursor", id: cli), desktop: nil))
        XCTAssertEqual(cursor.link, SessionLink(url: "cursor://anthropic.claude-code/open?session=" + cli, app: "Cursor"))
        XCTAssertNil(cursor.name)
        XCTAssertNil(SessionLinks.resolve(session(heldBy: nil, id: cli), desktop: nil), "a terminal session has no link")
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "Cursor", id: nil), desktop: nil))
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "Cursor", id: "../x"), desktop: nil))
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "VS Code", id: cli), desktop: nil), "not checked yet")
    }

    func testAnnotateNamesTheRow() {
        let desktop = FakeDesktop(sessions: [cli: DesktopSession(id: desktopID, title: "Fix the login form")])
        let rows = SessionLinks.annotate([session(heldBy: "Claude", id: cli)], desktop: desktop)
        XCTAssertEqual(rows[0].openLink?.app, "Claude")
        XCTAssertEqual(RunningScanner.item(rows[0], repoRoot: { _ in nil }).title, "Fix the login form")
    }

    func testIndexReadsDesktopSessionFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("desktop-sessions-" + UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let dir = root + "/acct/org"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func write(_ name: String, _ obj: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: obj).write(to: URL(fileURLWithPath: dir + "/" + name))
        }
        try write(desktopID + ".json", ["sessionId": desktopID, "cliSessionId": cli, "title": "  Fix the login form \n", "cwd": "/x",
                                        "lastActivityAt": 1_800_000_000_000.0])
        try write("local_secret.json", ["sessionId": "local_secret", "cliSessionId": "44444444-4444-4444-8444-444444444444",
                                        "title": "Use token=abc123 here"])
        try write("local_archived.json", ["sessionId": "local_archived", "cliSessionId": "22222222-2222-4222-8222-222222222222",
                                          "isArchived": true])
        // Desktop keeps the messages in the file too: a few hundred KB is common.
        try write("local_big.json", ["sessionId": "local_big", "cliSessionId": "55555555-5555-4555-8555-555555555555",
                                     "messages": String(repeating: "x", count: 600_000)])
        try write("local_stale.json", ["sessionId": "local_stale", "cliSessionId": "66666666-6666-4666-8666-666666666666"])
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-40 * 24 * 3600)],
                                              ofItemAtPath: dir + "/local_stale.json")
        try write("notes.json", ["sessionId": "local_other", "cliSessionId": "33333333-3333-4333-8333-333333333333"])
        let index = ClaudeDesktopSessionIndex(root: root)
        var read = index.session(cliSessionID: cli.uppercased())
        XCTAssertNotNil(read?.written, "the file's write time is kept")
        read?.written = nil
        XCTAssertEqual(read,
                       DesktopSession(id: desktopID, title: "Fix the login form", cwd: "/x", lastActivity: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(index.sessions(cwd: "/x").map(\.id), [desktopID])
        XCTAssertFalse(index.session(cliSessionID: "44444444-4444-4444-8444-444444444444")?.title?.contains("abc123") ?? true,
                       "titles are masked like command lines")
        XCTAssertNil(index.session(cliSessionID: "22222222-2222-4222-8222-222222222222"), "archived")
        XCTAssertEqual(index.session(cliSessionID: "55555555-5555-4555-8555-555555555555")?.id, "local_big")
        XCTAssertNil(index.session(cliSessionID: "66666666-6666-4666-8666-666666666666"), "not written for 30 days")
        XCTAssertNil(index.session(cliSessionID: "33333333-3333-4333-8333-333333333333"), "not a session file name")
        XCTAssertNil(ClaudeDesktopSessionIndex(root: root + "/missing").session(cliSessionID: cli))
    }

    func testClassifierKeepsTheTranscriptID() throws {
        struct OneTranscript: TranscriptActivityReading {
            var path: String
            func match(cwd: String, processStart: Date) -> TranscriptMatch? {
                TranscriptMatch(path: path, modified: processStart, delta: 2)
            }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = [
            RunningProcess(pid: 1, ppid: 0, pgid: 1, uid: 0, start: now.addingTimeInterval(-9000), stat: "S", cpuTime: 1, rssBytes: 1,
                           args: "/sbin/launchd", cwd: nil, tty: nil),
            RunningProcess(pid: 10, ppid: 1, pgid: 10, uid: 501, start: now.addingTimeInterval(-600), stat: "S", cpuTime: 1, rssBytes: 1,
                           args: "/Users/me/.local/bin/claude", cwd: "/Users/me/code/demo-app", tty: "ttys001"),
        ]
        let snap = ProcessSnapshot(takenAt: now, uid: 501, processes: rows, listeningPorts: [:], sleepAssertions: [])
        let items = RunningClassifier.classify(snap, transcripts: OneTranscript(path: "/p/-Users-me-code-demo-app/\(cli).jsonl"),
                                               context: RunningContext(selfPID: 99))
        XCTAssertEqual(try XCTUnwrap(items.first { $0.group == .session }).agentSessionID, cli)
    }
}
