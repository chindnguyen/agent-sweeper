import XCTest

// SPEC §15.2 c: where an MCP server is declared, and one row for the copies sessions keep. Every name,
// path and config here is made up, and the config files are in a temporary home.

private let uid: UInt32 = 501
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let mb: Int64 = 1_000_000

private func proc(_ pid: Int32, _ ppid: Int32, _ args: String, cwd: String? = nil, tty: String? = nil) -> RunningProcess {
    RunningProcess(pid: pid, ppid: ppid, pgid: pid, uid: uid, start: now.addingTimeInterval(-3600), stat: "S",
                   cpuTime: 1, rssBytes: 100 * mb, args: args, cwd: cwd, tty: tty)
}

@MainActor
final class MCPConfigTests: XCTestCase {
    private var home = ""
    private let repo = "/Users/me/code/demo-app"
    private let cli = "/Users/me/Library/Application Support/Claude/claude-code/9.9.9/claude.app/Contents/MacOS/claude"

    override func setUpWithError() throws {
        L10n.override = .en
        home = NSTemporaryDirectory() + "mcp-config-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDown() {
        L10n.override = nil
        try? FileManager.default.removeItem(atPath: home)
    }

    private func write(_ path: String, _ json: Any) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }

    private func reader() -> MCPConfigReader { MCPConfigReader(home: home, managedPath: home + "/managed-mcp.json") }

    private func server(_ command: String, _ args: String...) -> [String: Any] { ["command": command, "args": args] }

    // MARK: Reading

    func testReadsEveryScopeAndKeepsNoSecret() throws {
        let r = reader()
        var remote = server("npx", "-y", "mcp-remote@latest", "https://mcp.example.com/sse", "--header", "Authorization: Bearer s3cr3t-arg")
        remote["env"] = ["API_KEY": "s3cr3t-env"]
        try write(r.claudePath, ["oauthAccount": ["token": "s3cr3t-account"],
                                 "mcpServers": ["docs": remote, "web": ["type": "http", "url": "https://x.example.com/?key=s3cr3t-url"]],
                                 "projects": [repo: ["mcpServers": ["local-one": server("uvx", "local-tool")], "history": ["s3cr3t-history"]]]])
        try write(r.desktopPath, ["mcpServers": ["docs": remote]])
        try write(r.managedPath, ["mcpServers": ["company": server("/opt/company-mcp")]])
        let project = home + "/project"
        try write(project + "/.mcp.json", ["mcpServers": ["shared": server("node", "tools/server.js")]])
        let plugin = home + "/.claude/plugins/cache/market/helper/1.0.0"
        try write(home + "/.claude/plugins/installed_plugins.json",
                  ["version": 2, "plugins": ["helper@market": [["installPath": plugin]],
                                             "outside@market": [["installPath": home + "/elsewhere"]]]])
        try write(plugin + "/.mcp.json", ["bare": server("node", "${CLAUDE_PLUGIN_ROOT}/server.js")])
        try write(plugin + "/.claude-plugin/plugin.json", ["mcpServers": ["inline": server("npx", "inline-tool")]])
        try write(home + "/elsewhere/.mcp.json", ["never": server("npx", "never-tool")])

        let found = r.declarations(folders: [project])
        XCTAssertEqual(found.map(\.source), [
            MCPSource(name: "docs", scope: .user, path: r.claudePath),
            MCPSource(name: "local-one", scope: .local(folder: repo), path: r.claudePath),
            MCPSource(name: "docs", scope: .desktop, path: r.desktopPath),
            MCPSource(name: "company", scope: .managed, path: r.managedPath),
            MCPSource(name: "shared", scope: .project(folder: project), path: project + "/.mcp.json"),
            MCPSource(name: "bare", scope: .plugin(name: "helper"), path: plugin + "/.mcp.json"),
            MCPSource(name: "inline", scope: .plugin(name: "helper"), path: plugin + "/.claude-plugin/plugin.json"),
        ])
        XCTAssertEqual(found.first?.words, ["mcp-remote", "https://mcp.example.com/sse", "--header", "***"])
        XCTAssertEqual(found.first { $0.source.name == "bare" }?.words, [plugin + "/server.js"])
        XCTAssertFalse("\(found)".contains("s3cr3t"), "no secret is kept")
    }

    func testAChangedFileIsReadAgainAndABrokenOneKeepsTheLastAnswer() throws {
        let r = reader()
        XCTAssertEqual(r.declarations(folders: []), [], "no file")
        try write(r.claudePath, ["mcpServers": ["one": server("npx", "one-tool")]])
        XCTAssertEqual(r.declarations(folders: []).map(\.source.name), ["one"])
        try Data("{\"mcpServers\": {".utf8).write(to: URL(fileURLWithPath: r.claudePath))
        XCTAssertEqual(r.declarations(folders: []).map(\.source.name), ["one"], "half written")
        try write(r.claudePath, ["mcpServers": [String: Any]()])
        XCTAssertEqual(r.declarations(folders: []), [], "removed from the config")
    }

    // MARK: Matching

    private func declaration(_ name: String, _ line: String, _ scope: MCPScope = .user) -> MCPDeclaration {
        let parts = line.split(separator: " ").map(String.init)
        return MCPConfigReader.entries([name: ["command": parts[0], "args": Array(parts.dropFirst())]], scope: scope, path: "/c.json")[0]
    }

    private func names(_ command: String, _ all: [MCPDeclaration]) -> [String] {
        MCPSources.sources(of: command, in: all).map(\.name)
    }

    func testMatchesTheCommandAsPsShowsIt() {
        let all = [declaration("docs", "npx -y docs-tool@latest --stdio"),
                   declaration("one", "npx mcp-remote https://one.example.com/sse --header Authorization:${TOKEN}"),
                   declaration("two", "npx mcp-remote https://two.example.com/sse"),
                   declaration("files", "node /Users/me/a/index.js"),
                   declaration("cloud", "uvx cloud-proxy@1.2.3 https://${REGION}.example.com/mcp --region ${REGION}"),
                   declaration("box", "docker run -i --rm example/box")]
        XCTAssertEqual(names("npm exec docs-tool@latest --stdio", all), ["docs"])
        XCTAssertEqual(names("node /Users/me/.npm/_npx/0a/node_modules/.bin/docs-tool --stdio", all), ["docs"])
        XCTAssertEqual(names("npm exec docs-tool", all), ["docs"], "same package, other arguments")
        XCTAssertEqual(names("npm exec mcp-remote https://one.example.com/sse --header Authorization: Bearer abc", all), ["one"])
        XCTAssertEqual(names("npm exec mcp-remote https://two.example.com/sse", all), ["two"])
        XCTAssertEqual(names("npm exec mcp-remote https://three.example.com/sse", all), [], "another host is another server")
        XCTAssertEqual(names("node /Users/me/a/index.js", all), ["files"])
        XCTAssertEqual(names("node /Users/me/b/index.js", all), [], "same file name, another server")
        XCTAssertEqual(names("npm exec mcp-remote https://two.example.com/other", all), [], "another path of one host")
        XCTAssertEqual(names("/opt/homebrew/bin/uv tool uvx cloud-proxy@1.2.3 https://eu.example.com/mcp --region eu", all), ["cloud"])
        XCTAssertEqual(names("docker run -i --rm example/box", all), ["box"])
        XCTAssertEqual(names("docker run -i --rm example/other", all), [], "docker alone names no server")
        XCTAssertEqual(names("npx other-tool", all), [])
    }

    func testAnotherFolderOrScriptIsNeverTakenForTheEntryLeft() {
        let all = [declaration("fs-a", "npx fs-tool /a"), declaration("dev", "npx tsx src/index.ts"),
                   declaration("img", "docker run -i --rm acme/time")]
        XCTAssertEqual(names("npm exec fs-tool /a", all), ["fs-a"])
        XCTAssertEqual(names("npm exec fs-tool /b", all), [])
        XCTAssertEqual(names("npm exec tsx other/server.ts", all), [])
        XCTAssertEqual(names("docker run -i --rm other/time", all), [])
    }

    func testVariablesInPaths() {
        let all = [declaration("srv", "uv --directory ${HOME}/srv run main.py"), declaration("data", "npx fs-tool ${HOME}/data"),
                   declaration("bin", "${HOME}/bin/foo-mcp"), declaration("js", "node ${ROOT}/x/index.js"),
                   declaration("def", "npx def-tool ${DIR:-/x/y}")]
        XCTAssertEqual(names("uv --directory /Users/me/srv run main.py", all), ["srv"])
        XCTAssertEqual(names("npm exec fs-tool /Users/me/data", all), ["data"])
        XCTAssertEqual(names("/Users/me/bin/foo-mcp", all), ["bin"])
        XCTAssertEqual(names("node /r/x/index.js", all), ["js"])
        XCTAssertEqual(names("npm exec def-tool /z", all), ["def"])
        XCTAssertEqual(names("npm exec fs-tool /Users/me/other", all), [])
    }

    func testAnEntryOfOnlyVariablesIsLeftOut() {
        for command in ["${CMD}", "${A}/${B}"] {
            XCTAssertEqual(MCPConfigReader.entries(["x": ["command": command, "args": ["--flag"]]], scope: .user, path: "/c.json"), [])
        }
    }

    func testTwoNamesForOnePackageAreNotGuessed() {
        let all = [declaration("a", "npx docs-tool --x"), declaration("b", "npx docs-tool --y")]
        XCTAssertEqual(names("npm exec docs-tool --y", all), ["b"])
        XCTAssertEqual(names("npm exec docs-tool --z", all), [])
    }

    func testTheVeryCommandBeatsAVariable() {
        let all = [declaration("a", "npx mcp-remote https://a.example.com"), declaration("b", "npx mcp-remote ${B_URL}"),
                   declaration("a", "npx mcp-remote ${A_URL}", .desktop)]
        XCTAssertEqual(names("npm exec mcp-remote https://a.example.com", all), ["a", "a"], "the same name in another file stays")
        XCTAssertEqual(names("npm exec mcp-remote https://b.example.com", all), ["b", "a"])
    }

    func testOnlyPlainNamesGoInACommand() {
        for name in ["docs", "docs_2", "a-b"] { XCTAssertTrue(MCPOrigin.isPlainName(name), name) }
        for name in ["", "-x", "a b", "docs\n", "a;b", "$(x)"] { XCTAssertFalse(MCPOrigin.isPlainName(name), name) }
    }

    func testARowIsNamedAfterItsConfigEntryOnlyWhenThereIsOneName() throws {
        func title(_ change: (inout RunningItem) -> Void) throws -> String {
            var s = state(snapshot(desktop: 1), config: nil)
            let i = try XCTUnwrap(s.items.firstIndex { $0.title == "docs-tool" })
            change(&s.items[i].process!)
            return s.items(on: .mcp)[try XCTUnwrap(s.items(on: .mcp).firstIndex { $0.process?.title == "docs-tool" })].title
        }
        let a = MCPSource(name: "a", scope: .user, path: "/a.json"), b = MCPSource(name: "b", scope: .desktop, path: "/b.json")
        XCTAssertEqual(try title { $0.mcpSources = [a, MCPSource(name: "a", scope: .desktop, path: "/b.json")] }, "a")
        XCTAssertEqual(try title { $0.mcpSources = [a, b] }, "docs-tool")
        XCTAssertEqual(try title { $0.mcpSources = [a]; $0.someUndeclared = true }, "docs-tool")
        XCTAssertEqual(try title { $0.mcpSources = [] }, "docs-tool")
        XCTAssertEqual(try title { $0.mcpSources = nil }, "docs-tool")
    }

    func testTheSummaryNamesTheServerWithMostCopies() throws {
        let rows = state(snapshot(desktop: 3), config: nil).items(on: .mcp).filter { $0.safety == .keep }
        var many = try XCTUnwrap(rows.first { $0.title == "docs-tool" }), large = try XCTUnwrap(rows.first { $0.title == "sample-mcp" })
        many.process?.mergedRows = 12
        many.bytes = 250 * mb
        large.process?.mergedRows = 8
        large.bytes = 2000 * mb
        guard case .ready(let summary) = PageSummaryBuilder.build(category: .processes, items: [large, many],
                                                                  scanning: false, now: now) else { return XCTFail("a summary") }
        XCTAssertTrue(summary.problem.detail?.hasPrefix("Most copies: docs-tool · 12 copies") ?? false)
    }

    func testScriptsOfTheSameNameAreDifferentServers() {
        func key(_ args: String, _ cwd: String? = nil) -> String { RunningClassifier.mcpKey(args, cwd: cwd).key }
        XCTAssertNotEqual(key("node /a/index.js"), key("node /b/index.js"))
        XCTAssertNotEqual(key("node server.js", "/a"), key("node server.js", "/b"))
        XCTAssertEqual(key("node server.js", "/a"), key("node /a/server.js"))
        for args in ["npx tsx src/index.ts", "node --import tsx server.ts", "uv run --with mcp server.py", "npm run mcp", "pnpm mcp"] {
            XCTAssertNotEqual(key(args, "/a"), key(args, "/b"), args)
        }
        for args in ["npx docs-tool", "npm exec docs-tool --stdio", "pnpm dlx docs-tool", "bun x docs-tool", "python3 -m docs_mcp",
                     "bun run /srv/index.ts", "npm --prefix /srv run mcp", "yarn --cwd /srv mcp", "bun run --cwd /srv start"] {
            XCTAssertEqual(key(args, "/a"), key(args, "/b"), args)
        }
        XCTAssertNotEqual(key("uv --directory=/a run main.py", "/x"), key("uv --directory=/b run main.py", "/x"))
        // The folder counts whatever it is called, and a relative one belongs to the working folder.
        XCTAssertNotEqual(key("uv --directory /a/python run main.py"), key("uv --directory /b/python run main.py"))
        XCTAssertNotEqual(key("uv --directory ./a/server run srv", "/x"), key("uv --directory ./b/server run srv", "/x"))
        XCTAssertNotEqual(key("uv --directory . run srv", "/x"), key("uv --directory . run srv", "/y"))
        XCTAssertNotEqual(MCPCommand.words("uv --directory /a/python run main.py"), MCPCommand.words("uv --directory /b/python run main.py"))
        XCTAssertNotEqual(key("npx ssh-mcp me@one"), key("npx ssh-mcp me@two"))
        XCTAssertNotEqual(key("docker run -i --rm a/time"), key("docker run -i --rm b/time"))
        XCTAssertNotEqual(key("uv --directory /a/server run main.py"), key("uv --directory /b/server run main.py"))
        XCTAssertEqual(RunningClassifier.mcpKey("node /a/index.js").title, "index.js")
    }

    // MARK: Rows

    /// `desktop` sessions Claude Desktop holds and `terminal` ones, each with a copy of two servers.
    private func snapshot(desktop: Int32, terminal: Int32 = 0) -> ProcessSnapshot {
        var rows = [proc(1, 0, "/sbin/launchd"), proc(10, 1, "/Applications/Claude.app/Contents/MacOS/Claude"),
                    proc(11, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")]
        for i in 0..<(desktop + terminal) {
            let held = i < desktop
            if !held { rows.append(proc(50 + i, 11, "-zsh", tty: "ttys00\(i)")) }
            rows.append(proc(100 + i, held ? 10 : 50 + i, cli, cwd: i % 2 == 0 ? repo : repo + "/.claude/worktrees/w\(i)"))
            rows.append(proc(200 + i, 100 + i, "npm exec docs-tool@latest --stdio", cwd: repo))
            rows.append(proc(300 + i, 100 + i, "uvx sample-mcp --region x", cwd: repo))
        }
        rows.append(proc(400, 1, "npx docs-mcp-orphan"))
        return ProcessSnapshot(takenAt: now, uid: uid, processes: rows, listeningPorts: [:], sleepAssertions: [])
    }

    private func state(_ snap: ProcessSnapshot, config: MCPConfigReading?) -> RunningState {
        let repo = self.repo
        let scanner = RunningScanner(snapshot: { snap }, docker: nil, mcpConfig: config,
                                     context: RunningContext(selfPID: 9999, agentFolders: ["/Users/me/code"]),
                                     repoRoot: { $0.hasPrefix(repo) ? repo : nil })
        return RunningState(items: scanner.scan(now: now).items, problem: nil, docker: nil, at: now)
    }

    func testCopiesOfEveryServerAreOneRow() throws {
        let r = reader()
        try write(r.claudePath, ["mcpServers": ["docs": server("npx", "-y", "docs-tool@latest", "--stdio"),
                                                "sample server": server("uvx", "sample-mcp", "--region", "x")]])
        try write(r.desktopPath, ["mcpServers": ["docs": server("npx", "-y", "docs-tool@latest", "--stdio")]])
        let s = state(snapshot(desktop: 5), config: r)
        XCTAssertEqual(s.items.filter { $0.process?.group == .mcpServer }.count, 11, "one item per process underneath")
        let rows = s.items(on: .mcp)
        XCTAssertEqual(rows.map(\.title).sorted(), ["docs", "docs-mcp-orphan", "sample server"])

        let docs = try XCTUnwrap(rows.first { $0.title == "docs" })
        XCTAssertEqual(docs.bytes, 500 * mb)
        XCTAssertEqual(docs.process?.processCount, 5)
        XCTAssertEqual(docs.safety, .keep)
        XCTAssertNil(docs.action)
        XCTAssertFalse(docs.isSelectable)
        XCTAssertEqual(RunningCopy.detail(docs), "docs-tool · Used by 5 live sessions · in 3 folders: demo-app, w1, w3")
        let origin = try XCTUnwrap(MCPOrigin.of(try XCTUnwrap(docs.process), home: home))
        XCTAssertEqual(origin.text, "Declared as “docs” in ~/.claude.json (every project), claude_desktop_config.json (Claude Desktop).")
        XCTAssertEqual(origin.advice, "Not using it? Remove it from each of them. Copies already running stay until you quit and reopen Claude. That interrupts tasks in progress.")
        XCTAssertEqual(origin.paths, [r.claudePath, r.desktopPath])
        XCTAssertEqual(origin.command, "claude mcp remove docs --scope user")

        let sample = try XCTUnwrap(rows.first { $0.title == "sample server" }?.process)
        let other = try XCTUnwrap(MCPOrigin.of(sample, home: home))
        XCTAssertTrue(other.advice.hasPrefix("Not using it? Remove it there."))
        XCTAssertNil(other.command, "a name with a space is never put in a command")

        let orphan = try XCTUnwrap(rows.first { $0.title == "docs-mcp-orphan" })
        XCTAssertTrue(orphan.isSelectable, "left with no agent: it can just be stopped")
        XCTAssertNil(MCPOrigin.of(try XCTUnwrap(orphan.process), home: home))
        XCTAssertTrue(RunningCopy.subtitle(.mcp, state: s, now: now).contains("11 processes"))

        guard case .ready(let summary) = PageSummaryBuilder.build(category: .processes, items: rows.filter { $0.safety == .keep },
                                                                  scanning: false, now: now) else { return XCTFail("a summary") }
        XCTAssertEqual(summary.problem.title, "10 processes running, all in use")
    }

    func testTerminalSessionsNeverReadTheDesktopConfig() throws {
        let r = reader()
        try write(r.desktopPath, ["mcpServers": ["docs": server("npx", "docs-tool", "--stdio")]])
        let p = try XCTUnwrap(state(snapshot(desktop: 0, terminal: 2), config: r).items(on: .mcp).first { $0.title == "docs-tool" }?.process)
        XCTAssertEqual(p.mcpSources, [])
        XCTAssertEqual(p.sessionHolders, [""])
        let origin = try XCTUnwrap(MCPOrigin.of(p, home: home))
        XCTAssertTrue(origin.text.hasPrefix("Not found in the config files"))
        XCTAssertTrue(origin.advice.hasSuffix("close and start those again."))
    }

    func testMixedSessionsAndNoConfig() throws {
        let p = try XCTUnwrap(state(snapshot(desktop: 1, terminal: 1), config: nil).items(on: .mcp).first { $0.title == "docs-tool" }?.process)
        XCTAssertEqual(Set(p.sessionHolders ?? []), ["Claude", ""])
        XCTAssertNil(MCPOrigin.of(p, home: home), "no config was read: nothing is claimed")
        var known = p
        known.mcpSources = [MCPSource(name: "docs", scope: .plugin(name: "helper"), path: home + "/p.json")]
        XCTAssertEqual(MCPOrigin.of(known, home: home)?.text, "Declared as “docs” in the plugin helper.")
        XCTAssertEqual(MCPOrigin.of(known, home: home)?.advice, "Not using it? Turn that plugin off or uninstall it. Copies already running stay until you quit and reopen Claude and restart the sessions in a terminal. That interrupts tasks in progress.")
        known.mcpSources = [MCPSource(name: "a", scope: .user, path: home + "/.claude.json"),
                            MCPSource(name: "b", scope: .user, path: home + "/.claude.json")]
        XCTAssertNil(MCPOrigin.of(known, home: home)?.command)
        known.mcpSources?[1].scope = .desktop
        XCTAssertNil(MCPOrigin.of(known, home: home)?.command, "the other name in another file")
        known.mcpSources?[1].name = "a"
        XCTAssertEqual(MCPOrigin.of(known, home: home)?.command, "claude mcp remove a --scope user")
        known.mcpSources?[1] = MCPSource(name: "b", scope: .user, path: home + "/.claude.json")
        known.someUndeclared = true
        XCTAssertNil(MCPOrigin.of(known, home: home)?.command, "two names may be two servers that differ by env")
        XCTAssertTrue(MCPOrigin.of(known, home: home)?.text.contains("Some copies match no config") ?? false)
        known.someUndeclared = nil
        known.mcpSources = [MCPSource(name: "docs", scope: .managed, path: "/managed-mcp.json")]
        XCTAssertEqual(MCPOrigin.of(known, home: home)?.advice, "Your organization set it: only your administrator can remove it.")
    }

    func testGroupedByRepoTheCopiesStayPerRepo() throws {
        var s = state(snapshot(desktop: 4), config: nil)
        let i = try XCTUnwrap(s.items.firstIndex { $0.title == "docs-tool" })
        s.items[i].repoPath = "/Users/me/code/other"
        XCTAssertEqual(s.items(on: .mcp).filter { $0.title == "docs-tool" }.count, 1)
        XCTAssertEqual(s.items(on: .mcp, groupBy: .repo).filter { $0.title == "docs-tool" }.count, 2)
    }

    func testAProjectFileIsOnlyLookedForInProjectFolders() {
        XCTAssertEqual(MCPSources.parents(of: "/Users/me/code/a/b", under: ["/Users/me/code/"]),
                       ["/Users/me/code/a/b", "/Users/me/code/a", "/Users/me/code"])
        XCTAssertEqual(MCPSources.parents(of: "/Users/me/Documents/x", under: ["/Users/me/code"]), [])
        XCTAssertEqual(MCPSources.parents(of: "/Users/me/codex", under: ["/Users/me/code"]), [])
    }
}
