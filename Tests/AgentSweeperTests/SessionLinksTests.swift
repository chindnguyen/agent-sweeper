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
    }

    func testEditorAndTerminalSessions() throws {
        let cursor = try XCTUnwrap(SessionLinks.resolve(session(heldBy: "Cursor", id: cli), desktop: nil))
        XCTAssertEqual(cursor.link, SessionLink(url: "cursor://anthropic.claude-code/open?session=" + cli, app: "Cursor"))
        XCTAssertNil(cursor.name)
        XCTAssertNil(SessionLinks.resolve(session(heldBy: nil, id: cli), desktop: nil), "a terminal session has no link")
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "Cursor", id: nil), desktop: nil))
        XCTAssertNil(SessionLinks.resolve(session(heldBy: "Cursor", id: "../x"), desktop: nil))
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
        try write(desktopID + ".json", ["sessionId": desktopID, "cliSessionId": cli, "title": "  Fix the login form \n", "cwd": "/x"])
        try write("local_archived.json", ["sessionId": "local_archived", "cliSessionId": "22222222-2222-4222-8222-222222222222",
                                          "isArchived": true])
        try write("notes.json", ["sessionId": "local_other", "cliSessionId": "33333333-3333-4333-8333-333333333333"])
        let index = ClaudeDesktopSessionIndex(root: root)
        XCTAssertEqual(index.session(cliSessionID: cli.uppercased()), DesktopSession(id: desktopID, title: "Fix the login form"))
        XCTAssertNil(index.session(cliSessionID: "22222222-2222-4222-8222-222222222222"), "archived")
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
