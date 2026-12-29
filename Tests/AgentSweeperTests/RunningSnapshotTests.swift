import XCTest

// SPEC §15.1: reading a snapshot (ps, lsof, pmset, proc_pidinfo) and masking secrets. Every input is
// made-up text; no test reads the machine's processes.

/// Answers every command from a table and never starts a process.
final class CannedRunner: CommandRunning {
    struct Call { let executable: String; let args: [String]; let environment: [String: String] }
    private(set) var calls: [Call] = []
    var answers: [String: ShellResult]
    init(_ answers: [String: ShellResult]) { self.answers = answers }
    func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
        calls.append(Call(executable: executable, args: args, environment: environment))
        return answers[executable] ?? ShellResult(out: "", err: "not canned", code: 127)
    }
}

struct FakeProcessDetails: ProcessDetailsReading {
    var starts: [Int32: Date] = [:]
    var cwds: [Int32: String] = [:]
    func startTime(_ pid: Int32) -> Date? { starts[pid] }
    func workingDirectory(_ pid: Int32) -> String? { cwds[pid] }
}

final class ProcessSnapshotParserTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        return cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    /// Shaped like `ps -axww -o pid=,ppid=,pgid=,uid=,lstart=,stat=,time=,rss=,tty=,args=` with LC_ALL=C.
    let psText = """
            1     0     1     0 Sun Dec 20 08:00:00 2026     Ss     1:02.50  12000 ??       /sbin/launchd
          812     1   812   501 Sun Dec 20 09:05:01 2026     S      0:12.34  40960 ??       /Applications/Claude.app/Contents/MacOS/Claude
          900   812   900   501 Sun Dec 20 09:06:00 2026     S    123:45.67 307200 ??       /Users/me/Library/Application Support/Claude/claude-code/2.0.0/claude --output-format stream-json
          901   900   900   501 Sun Dec 20 09:06:01 2026     T+     0:00.01   2048 ttys003  less README.md
          902     1   902   501 Mon Dec  7 23:59:59 2026     S   1-02:03:04   1024 ??       node   server.js  --port 3000
          903     1   903   502 Sun Dec 20 09:00:00 2026     S      0:00.00    100 ??       /usr/bin/other-user
        garbage line
        """

    func testParsesRowsOfTheCurrentUserOnly() throws {
        let rows = ProcessSnapshotParser.parsePS(psText, uid: 501, timeZone: utc)
        XCTAssertEqual(rows.map(\.pid), [812, 900, 901, 902])
        let claude = try XCTUnwrap(rows.first { $0.pid == 900 })
        XCTAssertEqual(claude.ppid, 812)
        XCTAssertEqual(claude.pgid, 900)
        XCTAssertEqual(claude.start, date(2026, 12, 20, 9, 6, 0))
        XCTAssertEqual(claude.cpuTime, 7425.67, accuracy: 0.001)   // 123 min 45.67 s
        XCTAssertEqual(claude.rssBytes, 307_200 * 1024)
        XCTAssertEqual(claude.args, "/Users/me/Library/Application Support/Claude/claude-code/2.0.0/claude --output-format stream-json")
        XCTAssertNil(claude.cwd)
        XCTAssertNil(claude.tty)
        XCTAssertEqual(rows.first { $0.pid == 901 }?.stat, "T+")
        XCTAssertEqual(rows.first { $0.pid == 901 }?.tty, "ttys003")
        let node = try XCTUnwrap(rows.first { $0.pid == 902 })
        XCTAssertEqual(node.start, date(2026, 12, 7, 23, 59, 59))
        let expectedCPU: TimeInterval = 93_784   // 1 day, 2 h, 3 min, 4 s
        XCTAssertEqual(node.cpuTime, expectedCPU, accuracy: 0.001)
        XCTAssertEqual(node.args, "node   server.js  --port 3000")
    }

    func testCPUTimeFormats() {
        let table: [(String, TimeInterval?)] = [
            ("0:00.00", 0), ("0:12.34", 12.34), ("59:59.99", 3599.99), ("123:45.67", 7425.67),
            ("1:02:03", 3723), ("2-00:00:01", 172_801), ("", nil), ("x:10", nil), ("1:2:3:4", nil), ("-1:00", nil),
        ]
        for (text, expected) in table {
            let got = ProcessSnapshotParser.parseCPUTime(text)
            if let expected {
                XCTAssertEqual(got ?? -1, expected, accuracy: 0.001, text)
            } else {
                XCTAssertNil(got, text)
            }
        }
    }

    func testListeningPorts() {
        let text = """
            p3010
            f23
            n*:5173
            p4000
            f20
            n127.0.0.1:3000
            f21
            n[::1]:3000
            f22
            n[::1]:3001
            p4001
            n*:8080
            nbad
            """
        XCTAssertEqual(ProcessSnapshotParser.parseLsof(text), [3010: [5173], 4000: [3000, 3001], 4001: [8080]])
        XCTAssertEqual(ProcessSnapshotParser.parseLsof(""), [:])
    }

    func testLaunchdJobs() {
        let text = "PID\tStatus\tLabel\n-\t0\tcom.example.idle\n812\t0\tapplication.com.example.App.1\n4100\t-9\tcom.example.agent\n"
        XCTAssertEqual(ProcessSnapshotParser.parseLaunchctlPIDs(text), [812, 4100])
    }

    func testSleepAssertions() {
        let text = """
            Assertion status system-wide:
               BackgroundTask                 0
               PreventUserIdleSystemSleep     1
            Listed by owning process:
               pid 812(Claude): [0x0001a2b3000c4d5e] 22:10:05 PreventUserIdleSystemSleep named: "Electron"
               pid 90(coreaudiod): [0x0001a2b3000c4d5f] 01:00:00 PreventUserIdleSleep named: "com.example.audio.context"
            \tCreated for PID: 7001.\u{20}
               pid 77(powerd): [0x00000000000c4d60] NoIdleSleepAssertion named: "Something (with parens)"
            Kernel Assertions: 0x4=USB
               id=500  level=255 0x4=USB description=com.example.usb owner=Hub
            """
        let a = ProcessSnapshotParser.parseAssertions(text)
        XCTAssertEqual(a.count, 3)
        XCTAssertEqual(a[0], SleepAssertion(pid: 812, processName: "Claude", type: "PreventUserIdleSystemSleep",
                                            name: "Electron", age: 22 * 3600 + 10 * 60 + 5, createdFor: nil))
        XCTAssertEqual(a[1].createdFor, 7001)
        XCTAssertEqual(a[1].ownerPID, 7001)
        XCTAssertEqual(a[1].age, 3600)
        XCTAssertEqual(a[2].type, "NoIdleSleepAssertion")
        XCTAssertNil(a[2].age)
        XCTAssertEqual(a[2].name, "Something (with parens)")
        XCTAssertEqual(ProcessSnapshotParser.parseAssertions("Listed by owning process:\n"), [])
        // "Created for" after a line that could not be read is not given to the assertion above it.
        let odd = """
            Listed by owning process:
               pid 812(Claude): [0x01] 01:00:00 PreventUserIdleSystemSleep named: "x"
               pid 813(Other): [0x02] in an unknown format
            \tCreated for PID: 1100.
            """
        XCTAssertNil(ProcessSnapshotParser.parseAssertions(odd).first?.createdFor)
    }

    func testReaderUsesExactStartAndCwdAndCLocale() throws {
        let lsof = "p900\nn*:3000\n"
        let pmset = "Listed by owning process:\n   pid 812(Claude): [0x01] 01:00:00 PreventUserIdleSystemSleep named: \"x\"\n"
        let runner = CannedRunner([
            ProcessSnapshotReader.psPath: ShellResult(out: psText, err: "", code: 0),
            ProcessSnapshotReader.lsofPath: ShellResult(out: lsof, err: "", code: 0),
            ProcessSnapshotReader.pmsetPath: ShellResult(out: pmset, err: "", code: 0),
            ProcessSnapshotReader.launchctlPath: ShellResult(out: "PID\tStatus\tLabel\n812\t0\tapplication.x\n", err: "", code: 0),
        ])
        let lstart = date(2026, 12, 20, 9, 6, 0)
        let details = FakeProcessDetails(starts: [900: lstart.addingTimeInterval(0.25), 812: lstart.addingTimeInterval(-3600)],
                                         cwds: [900: "/Users/me/code/demo-app"])
        let now = date(2026, 12, 20, 12, 0, 0)
        let reader = ProcessSnapshotReader(runner: runner, details: details, uid: 501, timeZone: utc, now: { now })
        let snap = reader.read()

        XCTAssertEqual(snap.takenAt, now)
        XCTAssertEqual(snap.uid, 501)
        XCTAssertEqual(snap.processes[900]?.start, lstart.addingTimeInterval(0.25), "exact start from proc_pidinfo")
        XCTAssertEqual(snap.processes[812]?.start, date(2026, 12, 20, 9, 5, 1), "a start far from lstart is not trusted")
        XCTAssertEqual(snap.processes[900]?.cwd, "/Users/me/code/demo-app")
        XCTAssertEqual(snap.listeningPorts, [900: [3000]])
        XCTAssertEqual(snap.sleepAssertions.map(\.pid), [812])
        XCTAssertEqual(snap.launchdJobPIDs, [812])
        XCTAssertEqual(snap.children[812], [900])
        XCTAssertEqual(snap.descendants(of: 812).map(\.pid), [900, 901])
        XCTAssertEqual(snap.chain(from: 901).map(\.pid), [901, 900, 812])

        XCTAssertEqual(runner.calls.map(\.executable), ["/bin/ps", "/usr/sbin/lsof", "/usr/bin/pmset", "/bin/launchctl"])
        XCTAssertEqual(runner.calls[0].args, ["-axww", "-o", "pid=,ppid=,pgid=,uid=,lstart=,stat=,time=,rss=,tty=,args="])
        XCTAssertEqual(runner.calls[1].args, ["-nP", "-a", "-u", "501", "-iTCP", "-sTCP:LISTEN", "-F", "pn"])
        XCTAssertEqual(runner.calls[2].args, ["-g", "assertions"])
        XCTAssertEqual(runner.calls[3].args, ["list"])
        for call in runner.calls {
            XCTAssertEqual(call.environment["LC_ALL"], "C")
            XCTAssertEqual(call.environment["TZ"], "UTC0")
        }
    }

    func testReaderSurvivesFailures() {
        let runner = CannedRunner([ProcessSnapshotReader.lsofPath: ShellResult(out: "", err: "", code: 1)])
        let snap = ProcessSnapshotReader(runner: runner, details: NoProcessDetails(), uid: 501).read()
        XCTAssertTrue(snap.processes.isEmpty)
        XCTAssertTrue(snap.listeningPorts.isEmpty)
        XCTAssertTrue(snap.sleepAssertions.isEmpty)
        XCTAssertTrue(snap.launchdJobPIDs.isEmpty)
    }

    /// The real reader on this machine's own test process only: the start time matches `ps` and the cwd
    /// is the test's working directory. Read-only.
    func testDarwinDetailsOfOwnProcess() throws {
        let pid = getpid()
        let start = try XCTUnwrap(DarwinProcessDetails().startTime(pid))
        XCTAssertLessThan(start.timeIntervalSinceNow, 0)
        XCTAssertGreaterThan(start.timeIntervalSinceNow, -24 * 3600)
        let cwd = try XCTUnwrap(DarwinProcessDetails().workingDirectory(pid))
        XCTAssertEqual(FS.realpath(cwd), FS.realpath(FileManager.default.currentDirectoryPath))
        XCTAssertNil(DarwinProcessDetails().startTime(-1))
    }
}

final class SecretMaskerTests: XCTestCase {
    func testTable() {
        let table: [(String, String)] = [
            ("npx -y mcp-remote https://mcp.example.com/sse --header Authorization: Bearer abc123",
             "npx -y mcp-remote https://mcp.example.com/sse --header ***"),
            ("npx mcp-remote https://mcp.example.com/sse --header X-API-Key: k-123 --transport sse",
             "npx mcp-remote https://mcp.example.com/sse --header *** --transport sse"),
            ("npx mcp-remote https://mcp.example.com/sse --header X-API-Key:k-123",
             "npx mcp-remote https://mcp.example.com/sse --header ***"),
            ("curl -H Authorization:Bearer zz https://example.com", "curl -H *** https://example.com"),
            ("node server.js --token abc --port 3000", "node server.js --token *** --port 3000"),
            ("node server.js --token=abc --max-tokens=100", "node server.js --token=*** --max-tokens=100"),
            ("tool --password hunter2 --api-key=k1", "tool --password *** --api-key=***"),
            ("env EXAMPLE_TOKEN=t0p OTHER=1 node x", "env EXAMPLE_TOKEN=*** OTHER=1 node x"),
            ("git clone https://user:hunter2@git.example.com/repo.git", "git clone https://user:***@git.example.com/repo.git"),
            ("open https://example.com/cb?code=1&access_token=xyz&state=2", "open https://example.com/cb?code=1&access_token=***&state=2"),
            ("python -m app sk-abcdefghijklmnopqrstuvwxyz", "python -m app ***"),
            ("x Authorization: secretvalue", "x Authorization: ***"),
            ("x Authorization: Basic dXNlcjpwYXNz", "x Authorization: Basic ***"),
            ("x Bearer abc.def.ghi", "x Bearer ***"),
            ("node api.js --db-password hunter2 --jwt-secret s3cr3t --max-tokens 100",
             "node api.js --db-password *** --jwt-secret *** --max-tokens 100"),
            ("node server.js --upstream https://maps.example.com/api/json?key=EXAMPLEKEY",
             "node server.js --upstream https://maps.example.com/api/json?key=***"),
            ("env EXAMPLE_KEY=rk_x node x", "env EXAMPLE_KEY=*** node x"),
            ("curl -H Cookie: theme=dark; session=eyJhbGci https://api.example.com", "curl -H *** https://api.example.com"),
            ("npx some-mcp --accessToken abcdef --api_key k2 --client_secret c3",
             "npx some-mcp --accessToken *** --api_key *** --client_secret ***"),
            ("curl -u admin:hunter2 https://example.com", "curl -u admin:*** https://example.com"),
            ("node x --config {\"apiKey\":\"abc\",\"port\":3}", "node x --config {\"apiKey\":\"***\",\"port\":3}"),
            ("git clone https://glpat-AbCdEf1234567890xyz@gitlab.example.com/team/repo.git",
             "git clone https://***@gitlab.example.com/team/repo.git"),
            ("git clone ssh://git@example.com/x", "git clone ssh://git@example.com/x"),
            ("mysql -uroot -phunter2 db", "mysql -uroot -p*** db"),
            // Nothing secret: unchanged.
            ("ls -la /Users/me/code --author=me --keep-alive --api-key-file /x", "ls -la /Users/me/code --author=me --keep-alive --api-key-file /x"),
            ("node /Users/me/.npm/_npx/0a1b/node_modules/.bin/example-mcp --port 3000",
             "node /Users/me/.npm/_npx/0a1b/node_modules/.bin/example-mcp --port 3000"),
            ("", ""),
        ]
        for (input, expected) in table {
            let masked = SecretMasker.mask(input)
            XCTAssertEqual(masked, expected, input)
            XCTAssertEqual(SecretMasker.mask(masked), masked, "idempotent: \(input)")
        }
    }

    /// One long word (a base64 argument) took time that grew with the square of its length: minutes for 40 KB.
    func testAVeryLongArgumentIsMaskedQuickly() {
        let word = String(repeating: "QUJDREVGR0hJSktM", count: 4000)
        let start = Date()
        XCTAssertEqual(SecretMasker.mask("node x \(word) my.API_KEY=abc https://me:pw@example.com"),
                       "node x \(word) my.API_KEY=*** https://me:***@example.com")
        XCTAssertEqual(SecretMasker.mask("\(word)-token=abc"), "\(word)-token=***")
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    func testSecretsNeverSurvive() {
        let secrets = ["abc123", "hunter2", "k-123", "t0p"]
        let lines = [
            "npx mcp-remote https://mcp.example.com/sse --header Authorization: Bearer abc123",
            "a --header=X-Key: k-123", "b --password=hunter2", "c EXAMPLE_SECRET=t0p",
        ]
        for line in lines {
            let masked = SecretMasker.mask(line)
            for s in secrets { XCTAssertFalse(masked.contains(s), "\(s) left in \(masked)") }
        }
    }
}
