import XCTest

/// Docker source (SPEC §15.1, §15.2 e, §4 invariant 19). Every test uses a fake runner: no test ever
/// runs the real `docker` command, and nothing here can stop a container.
final class DockerTests: XCTestCase {
    override func setUp() { L10n.override = .en }
    override func tearDown() { L10n.override = nil }

    // Made-up ids, names and paths only.
    static let idA = String(repeating: "a1", count: 32)
    static let idB = String(repeating: "b2", count: 32)
    static let idC = String(repeating: "c3", count: 32)
    static let idD = String(repeating: "d4", count: 32)
    static let idE = String(repeating: "e5", count: 32)
    static let idF = String(repeating: "f6", count: 32)
    static let idG = String(repeating: "0a", count: 32)
    static let idH = String(repeating: "1b", count: 32)

    static let home = "/Users/tester"
    static let socket = home + "/.docker/run/docker.sock"
    static let binary = "/usr/local/bin/docker"
    static let now = ISO8601DateFormatter().date(from: "2026-03-10T12:00:00Z")!

    /// Answers `ps` and `inspect` from fixtures, records every call, never runs anything. Sockets in
    /// `refused` answer like a stale socket file.
    final class FakeDocker: CommandRunning {
        var ps = ShellResult(out: "", err: "", code: 0)
        var inspect = ShellResult(out: "", err: "", code: 0)
        var refused: Set<String> = []
        private(set) var calls: [(executable: String, args: [String], env: [String: String])] = []
        func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
            calls.append((executable, args, environment))
            guard args.count >= 3, args[0] == "-H" else { return ShellResult(out: "", err: "fake: no -H", code: 98) }
            if refused.contains(String(args[1].dropFirst("unix://".count))) {
                return ShellResult(out: "", err: "Cannot connect to the Docker daemon at \(args[1]). Is the docker daemon running?", code: 1)
            }
            switch args[2] {
            case "ps": return ps
            case "inspect": return inspect
            default: return ShellResult(out: "", err: "fake: unexpected", code: 99)
            }
        }
        /// Subcommands, after the `-H unix://<socket>` every call must start with.
        var subcommands: [String] { calls.map { $0.args.count > 2 ? $0.args[2] : "?" } }
        var hosts: [String] { calls.map { $0.args.count > 1 ? $0.args[1] : "?" } }
    }

    static let orbSocket = home + "/.orbstack/run/docker.sock"

    static func locator(socket: Bool = true, binary: Bool = true, sockets: Set<String> = [DockerTests.socket]) -> DockerLocator {
        DockerLocator(home: home, isSocket: { socket && sockets.contains($0) },
                      isExecutable: { binary && $0 == DockerTests.binary })
    }

    static func psLine(_ id: String, state: String = "running") -> String {
        #"{"ID":"\#(id)","Names":"x","Image":"img","State":"\#(state)","Status":"Up","Labels":"a=b,c=d"}"#
    }

    static func inspectLine(_ id: String, name: String, running: Bool = true, started: String = "2026-03-08T10:00:00.123456789Z",
                            labels: [String: String]?) -> String {
        let labelJSON: String
        if let labels {
            let data = try! JSONSerialization.data(withJSONObject: labels, options: [.sortedKeys])
            labelJSON = String(decoding: data, as: UTF8.self)
        } else {
            labelJSON = "null"
        }
        return #"{"Id":"\#(id)","Name":"/\#(name)","Image":"example/img:1","Running":\#(running),"StartedAt":"\#(started)","Labels":\#(labelJSON)}"#
    }

    static func compose(_ project: String, dir: String?) -> [String: String] {
        var l = ["com.docker.compose.project": project, "com.docker.compose.service": "web"]
        if let dir { l["com.docker.compose.project.working_dir"] = dir }
        return l
    }

    // MARK: Shell.docker allow / refuse list

    func testForbiddenDockerCommandsAreRefusedWithoutRunning() {
        let runner = FakeDocker()
        let refused: [[String]] = [
            ["rm", Self.idA], ["rm", "-f", Self.idA], ["rmi", "example/img"], ["down"], ["kill", Self.idA],
            ["prune"], ["volume", "rm", "data"], ["volume", "prune"], ["system", "prune", "-af"],
            ["compose", "down"], ["compose", "-p", "demo", "down", "-v"], ["compose", "up"], ["compose", "stop"],
            ["container", "stop", Self.idA], ["container", "prune"], ["image", "prune"], ["network", "prune"],
            ["run", "busybox"], ["start", Self.idA], ["restart", Self.idA], ["exec", Self.idA, "sh"], ["pause", Self.idA],
            ["-H", "tcp://example.invalid", "ps"], ["--context", "other", "ps"],
            ["stop"], ["stop", "-t", "0", Self.idA], ["stop", "--time=0", Self.idA], ["stop", "--signal", "KILL", Self.idA],
            ["stop", "web-1"], ["stop", String(Self.idA.prefix(12))], [],
        ]
        for args in refused {
            let r = Shell.docker(args, binary: Self.binary, socket: Self.socket, runner: runner)
            XCTAssertEqual(r.code, Shell.refusedCode, "\(args) must be refused")
            XCTAssertNotNil(Shell.forbiddenDockerReason(args), "\(args)")
        }
        XCTAssertTrue(runner.calls.isEmpty, "a refused command never reaches the runner")
        XCTAssertEqual(Shell.forbiddenDockerReason(["compose", "down"]), "docker compose down is never run by Agent Sweeper")
        XCTAssertEqual(Shell.forbiddenDockerReason(["prune"]), "docker prune is never run by Agent Sweeper")
    }

    func testAllowedDockerCommandsRunAgainstTheFoundSocket() {
        XCTAssertNil(Shell.forbiddenDockerReason(["ps", "--no-trunc", "--format", "{{json .}}"]))
        XCTAssertNil(Shell.forbiddenDockerReason(["inspect", "--type", "container", Self.idA]))
        XCTAssertNil(Shell.forbiddenDockerReason(["stop", Self.idA, Self.idB]))
        let runner = FakeDocker()
        Shell.docker(["ps"], binary: Self.binary, socket: Self.socket, runner: runner)
        XCTAssertEqual(runner.calls.first?.executable, Self.binary)
        XCTAssertEqual(runner.calls.first?.args, ["-H", "unix://" + Self.socket, "ps"], "the socket found is always named")
        XCTAssertNil(runner.calls.first?.env["DOCKER_HOST"])
        let env = Shell.dockerEnvironment(base: ["DOCKER_HOST": "tcp://remote.example.invalid:2376", "DOCKER_CONTEXT": "remote", "PATH": "/usr/bin"])
        XCTAssertNil(env["DOCKER_HOST"], "a remote host is never used")
        XCTAssertNil(env["DOCKER_CONTEXT"])
        XCTAssertEqual(env["PATH"], "/usr/bin")
    }

    func testDefaultRunnerHasTheFiveSecondTimeout() {
        XCTAssertEqual(Shell.dockerTimeout, 5)
        let source = DockerSource(locator: Self.locator())
        XCTAssertEqual((source.runner as? ProcessRunner)?.timeout, 5)
    }

    // MARK: Never start Docker

    func testNoSocketMeansNotRunningAndNothingIsRun() {
        let runner = FakeDocker()
        let source = DockerSource(locator: Self.locator(socket: false), runner: runner)
        XCTAssertEqual(source.snapshot(now: Self.now), .notRunning)
        XCTAssertNil(source.stillRunning([Self.idA], socket: Self.socket))
        XCTAssertTrue(runner.calls.isEmpty, "without a socket the app never runs docker (it could start a VM)")
    }

    func testNoCLIMeansNotRunning() {
        let runner = FakeDocker()
        XCTAssertEqual(DockerSource(locator: Self.locator(binary: false), runner: runner).snapshot(now: Self.now), .notRunning)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testLocatorPrefersDockerDesktopAndKnowsOtherRuntimes() {
        let l = DockerLocator(home: Self.home, isSocket: { _ in true }, isExecutable: { _ in false })
        XCTAssertEqual(l.socket, Self.home + "/.docker/run/docker.sock")
        XCTAssertTrue(l.socketCandidates.contains(Self.home + "/.orbstack/run/docker.sock"))
        XCTAssertTrue(l.socketCandidates.contains(Self.home + "/.colima/default/docker.sock"))
        XCTAssertNil(l.binary)
    }

    func testStaleSocketIsNotRunningAndTimeoutIsNoAnswer() {
        let runner = FakeDocker()
        let source = DockerSource(locator: Self.locator(), runner: runner)
        runner.ps = ShellResult(out: "", err: "Cannot connect to the Docker daemon at unix:///x. Is the docker daemon running?", code: 1)
        XCTAssertEqual(source.snapshot(now: Self.now), .notRunning)
        runner.ps = ShellResult(out: "", err: "timed out after 5 s", code: -2)
        XCTAssertEqual(source.snapshot(now: Self.now), .noAnswer)
        XCTAssertEqual(runner.subcommands, ["ps", "ps"], "no inspect after a failed ps")
    }

    func testNoRunningContainersIsAnEmptyList() {
        let runner = FakeDocker()
        XCTAssertEqual(DockerSource(locator: Self.locator(), runner: runner).snapshot(now: Self.now), .running([]))
        XCTAssertEqual(runner.subcommands, ["ps"])
    }

    // MARK: Snapshot, grouping and classification

    /// Four stacks and two containers that are not listed:
    /// - shop: compose, working dir present inside a repo → review, tied to the repo
    /// - old-preview: compose, working dir gone → safe
    /// - ext: compose, working dir on an unplugged drive → review, "can't be checked"
    /// - demo-app: Supabase by label, tied to a repo through supabase/config.toml
    /// - stray: no project label → not listed; a stopped container → not listed
    func fixture() -> FakeDocker {
        let runner = FakeDocker()
        let ids = [Self.idA, Self.idB, Self.idC, Self.idD, Self.idE, Self.idF, Self.idG, Self.idH]
        runner.ps = ShellResult(out: ids.map { Self.psLine($0) }.joined(separator: "\n"), err: "", code: 0)
        runner.inspect = ShellResult(out: [
            Self.inspectLine(Self.idA, name: "shop-web-1", labels: Self.compose("shop", dir: "/Users/tester/code/shop")),
            Self.inspectLine(Self.idB, name: "shop-db-1", started: "2026-03-08T09:00:00Z",
                             labels: Self.compose("shop", dir: "/Users/tester/code/shop")),
            Self.inspectLine(Self.idC, name: "old-preview-web-1", labels: Self.compose("old-preview", dir: "/Users/tester/code/shop/.claude/worktrees/gone")),
            Self.inspectLine(Self.idD, name: "old-preview-db-1", labels: Self.compose("old-preview", dir: "/Users/tester/code/shop/.claude/worktrees/gone")),
            Self.inspectLine(Self.idE, name: "supabase_db_demo-app", started: "2026-03-09T11:30:00Z",
                             labels: ["com.supabase.cli.project": "demo-app"]),
            Self.inspectLine(Self.idF, name: "stray", labels: nil),
            Self.inspectLine(Self.idG, name: "ext-web-1", labels: Self.compose("ext", dir: "/Volumes/Spare/code/ext")),
            Self.inspectLine(Self.idH, name: "shop-worker-1", running: false, labels: Self.compose("shop", dir: "/Users/tester/code/shop")),
        ].joined(separator: "\n"), err: "", code: 0)
        return runner
    }

    func presence(_ path: String) -> FS.Presence {
        if path.hasPrefix("/Volumes/Spare") { return .unknown }
        if path.contains("/gone") { return .gone }
        return .present
    }

    func repoRoot(_ path: String) -> String? {
        path.hasPrefix("/Users/tester/code/shop") ? "/Users/tester/code/shop" : nil
    }

    func readFile(_ path: String) -> String? {
        path == "/Users/tester/code/demo-app/supabase/config.toml" ? "# made up\nproject_id = \"demo-app\"\n\n[api]\nport = 1\n" : nil
    }

    func snapshot(_ runner: FakeDocker) -> [DockerStack] {
        let state = DockerSource(locator: Self.locator(), runner: runner)
            .snapshot(repos: ["/Users/tester/code/shop", "/Users/tester/code/demo-app"], now: Self.now,
                      projectRoots: ["/Users/tester/code", "/Volumes/Spare/code"], presence: presence, repoRoot: repoRoot, readFile: readFile)
        guard case .running(let stacks) = state else { XCTFail("expected running, got \(state)"); return [] }
        return stacks
    }

    func testSnapshotGroupsByProjectAndClassifies() throws {
        let runner = fixture()
        let stacks = snapshot(runner)
        XCTAssertEqual(stacks.map(\.project.id),
                       ["docker:compose:old-preview", "docker:compose:shop", "docker:compose:ext", "docker:supabase:demo-app"],
                       "safe first, then longest running")

        let gone = stacks[0]
        XCTAssertEqual(gone.safety, .safe)
        XCTAssertEqual(gone.reason, .folderGone(containers: 2))
        XCTAssertEqual(gone.reason.text, "Project folder is gone · 2 containers")
        XCTAssertEqual(gone.repoPath, "/Users/tester/code/shop")

        let shop = stacks[1]
        XCTAssertEqual(shop.safety, .review)
        XCTAssertEqual(shop.containerIDs, [Self.idB, Self.idA], "sorted by name; the stopped one is left out")
        XCTAssertEqual(shop.startedAt, ISO8601DateFormatter().date(from: "2026-03-08T09:00:00Z"), "earliest start")
        XCTAssertEqual(shop.reason.text, "Running 51 h · tied to shop")
        XCTAssertEqual(shop.repoPath, "/Users/tester/code/shop")

        let ext = stacks[2]
        XCTAssertEqual(ext.safety, .review, "an unplugged drive is never 'gone'")
        XCTAssertEqual(ext.reason, .folderUnknown(containers: 1))
        XCTAssertEqual(ext.reason.text, "Project folder can't be checked (drive not connected?) · 1 container")

        let supabase = stacks[3]
        XCTAssertEqual(supabase.safety, .review, "Supabase stacks have no working dir: never safe")
        XCTAssertEqual(supabase.repoPath, "/Users/tester/code/demo-app")
        XCTAssertEqual(supabase.reason.text, "Running 24 h · tied to demo-app")

        XCTAssertFalse(stacks.flatMap(\.containerIDs).contains(Self.idF), "no project label → not listed")
        XCTAssertFalse(stacks.flatMap(\.containerIDs).contains(Self.idH), "stopped → not listed")
        XCTAssertEqual(runner.subcommands, ["ps", "inspect"], "read-only: ps then inspect, nothing else")
        XCTAssertEqual(Set(runner.hosts), ["unix://" + Self.socket], "inspect goes to the same socket as ps")
        XCTAssertEqual(Set(stacks.compactMap(\.socket)), [Self.socket])
        let inspectArgs = try XCTUnwrap(runner.calls.last?.args)
        XCTAssertTrue(inspectArgs.contains(DockerParse.inspectFormat), "only labels, name and state are read")
        XCTAssertFalse(DockerParse.inspectFormat.contains(".Env"), "never the containers' environment")
    }

    func testSupabaseNameFallbackAndAmbiguousRepo() {
        let c = DockerContainer(id: Self.idA, name: "supabase_edge_runtime_demo-app", image: "", running: true,
                                startedAt: Self.now.addingTimeInterval(-30 * 60), labels: [:])
        let stacks = DockerStacks.group([c], supabaseProjects: ["demo-app": ["/r/one", "/r/two"], "app": ["/r/three"]],
                                        now: Self.now, projectRoots: [], presence: { _ in .present }, repoRoot: { _ in nil })
        XCTAssertEqual(stacks.map(\.project), [.supabase("demo-app")], "longest matching project id wins")
        XCTAssertNil(stacks[0].repoPath, "two repos share the project id: tied to none")
        XCTAssertEqual(stacks[0].reason.text, "Running 30 min · tied to demo-app")

        let unknown = DockerContainer(id: Self.idB, name: "supabase_db_other", image: "", running: true, startedAt: nil, labels: [:])
        XCTAssertTrue(DockerStacks.group([unknown], supabaseProjects: ["demo-app": ["/r"]], now: Self.now, projectRoots: []).isEmpty,
                      "a supabase_ name with no known project id is not listed")
    }

    func container(_ id: String, _ name: String, project: String, dir: String?, hoursAgo: Double = 96) -> DockerContainer {
        DockerContainer(id: id, name: name, image: "", running: true, startedAt: Self.now.addingTimeInterval(-hoursAgo * 3600),
                        labels: Self.compose(project, dir: dir))
    }

    func testOnlyStacksTiedToTheUsersProjectsAreListed() {
        let roots = ["/Users/tester/code"]
        let gone: (String) -> FS.Presence = { $0.contains("gone") || $0.hasPrefix("/workspaces") ? .gone : .present }
        let containers = [
            container(Self.idA, "api-1", project: "api", dir: nil),                                  // no working dir
            container(Self.idB, "elsewhere-1", project: "elsewhere", dir: "/Users/tester/other/svc"), // outside the project folders
            container(Self.idC, "devc-1", project: "devc", dir: "/workspaces/app"),                   // a dev container's path
            container(Self.idD, "oldgone-1", project: "oldgone", dir: "/Users/tester/other/gone"),     // gone, but never inside one
            container(Self.idE, "mine-1", project: "mine", dir: "/Users/tester/code/mine"),
        ]
        let stacks = DockerStacks.group(containers, now: Self.now, projectRoots: roots, presence: gone, repoRoot: { _ in nil })
        XCTAssertEqual(stacks.map(\.project), [.compose("mine")])
        XCTAssertEqual(stacks.first?.reason.text, "Running 4 days · tied to mine")
        XCTAssertFalse(DockerStacks.isInside("/Users/tester/codex/app", roots), "a sibling with the same prefix is outside")
        XCTAssertTrue(DockerStacks.isInside("/Users/tester/code/./a/../b", roots))
        XCTAssertFalse(DockerStacks.isInside("/etc", ["/"]), "the root folder is never a project folder")
    }

    func testMixedWorkingDirsAreGoneOnlyWhenAllAreGone() {
        let roots = ["/Users/tester/code"]
        let presence: (String) -> FS.Presence = { $0.hasSuffix("/wt-a") ? .gone : .present }
        let mixed = [container(Self.idA, "shop-db-1", project: "shop", dir: "/Users/tester/code/shop/.claude/worktrees/wt-a"),
                     container(Self.idB, "shop-web-1", project: "shop", dir: "/Users/tester/code/shop/.claude/worktrees/wt-b")]
        let s = DockerStacks.group(mixed, now: Self.now, projectRoots: roots, presence: presence,
                                   repoRoot: { _ in "/Users/tester/code/shop" })
        XCTAssertEqual(s.first?.safety, .review, "one container still comes from a live worktree")
        XCTAssertEqual(s.first?.workingDir, "/Users/tester/code/shop/.claude/worktrees/wt-b")
        XCTAssertEqual(s.first?.containerIDs.count, 2)

        let allGone = DockerStacks.group(mixed, now: Self.now, projectRoots: roots, presence: { _ in .gone }, repoRoot: { _ in nil })
        XCTAssertEqual(allGone.first?.safety, .safe)

        let outsideAndGone = [container(Self.idA, "x-1", project: "x", dir: "/Users/tester/code/x/gone"),
                              container(Self.idB, "x-2", project: "x", dir: "/workspaces/x")]
        let s2 = DockerStacks.group(outsideAndGone, now: Self.now, projectRoots: roots,
                                    presence: { $0.hasPrefix("/workspaces") ? .present : .gone }, repoRoot: { _ in nil })
        XCTAssertEqual(s2.first?.safety, .review, "a container from a folder elsewhere may be live: never safe")
        XCTAssertEqual(s2.first?.containerIDs.count, 2)

        let goneAndUnlabeled = [container(Self.idA, "y-1", project: "y", dir: "/Users/tester/code/y/gone"),
                                container(Self.idB, "y-2", project: "y", dir: nil)]
        let s3 = DockerStacks.group(goneAndUnlabeled, now: Self.now, projectRoots: roots, presence: { _ in .gone }, repoRoot: { _ in nil })
        XCTAssertEqual(s3.first?.safety, .review, "a container with no folder label may be live: never safe")
    }

    func testUnreadableAnswerIsNoAnswerNotAnEmptyList() {
        let runner = fixture()
        runner.ps = ShellResult(out: "WARNING: some plugin notice\n{\"Names\":\"x\"}", err: "", code: 0)
        XCTAssertEqual(DockerSource(locator: Self.locator(), runner: runner).snapshot(now: Self.now), .noAnswer)
        let r2 = fixture()
        r2.inspect = ShellResult(out: "not json", err: "", code: 0)
        XCTAssertEqual(DockerSource(locator: Self.locator(), runner: r2).snapshot(now: Self.now), .noAnswer)
    }

    func testSupabaseProjectIDIsSanitizedLikeTheCLI() {
        XCTAssertEqual(DockerParse.sanitizeSupabaseProjectID("My App!"), "My_App_")
        XCTAssertEqual(DockerParse.sanitizeSupabaseProjectID("--.demo.app"), "demo.app")
        XCTAssertEqual(DockerParse.sanitizeSupabaseProjectID(String(repeating: "a", count: 50)).count, 40)
        let projects = DockerStacks.supabaseProjects(repos: ["/r/demo"], read: { _ in "project_id = \"My App\"" })
        XCTAssertEqual(projects, ["My_App": ["/r/demo"]])
        let c = DockerContainer(id: Self.idA, name: "supabase_db_My_App", image: "", running: true, startedAt: nil,
                                labels: ["com.supabase.cli.project": "My_App"])
        XCTAssertEqual(DockerStacks.group([c], supabaseProjects: projects, now: Self.now, projectRoots: []).first?.repoPath, "/r/demo")
    }

    func testConfigIsReadOnlyFromASmallRegularFile() throws {
        let env = try TestEnv()
        defer { env.cleanup() }
        let ok = try env.write(env.home + "/a/supabase/config.toml", "project_id = \"a\"")
        XCTAssertEqual(DockerParse.readSmallFile(ok), "project_id = \"a\"")
        let link = env.home + "/b/supabase/config.toml"
        try env.mkdir((link as NSString).deletingLastPathComponent)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: ok)
        XCTAssertNil(DockerParse.readSmallFile(link), "symlinks are not followed")
        let big = try env.write(env.home + "/c/supabase/config.toml", String(repeating: "x", count: 70 * 1024))
        XCTAssertNil(DockerParse.readSmallFile(big), "over 64 KB")
        let fifo = env.home + "/d/config.toml"
        try env.mkdir(env.home + "/d")
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        XCTAssertNil(DockerParse.readSmallFile(fifo), "a FIFO would block the snapshot")
        XCTAssertNil(DockerParse.readSmallFile(env.home + "/missing"))
    }

    func testStaleSocketFallsBackToTheNextRuntime() {
        let runner = fixture()
        runner.refused = [Self.socket]
        let source = DockerSource(locator: Self.locator(sockets: [Self.socket, Self.orbSocket]), runner: runner)
        guard case .running(let stacks) = source.snapshot(now: Self.now, projectRoots: ["/Users/tester/code"],
                                                          presence: presence, repoRoot: repoRoot, readFile: readFile) else {
            return XCTFail("expected the second socket to answer")
        }
        XCTAssertFalse(stacks.isEmpty)
        XCTAssertEqual(Set(stacks.compactMap(\.socket)), [Self.orbSocket])
        XCTAssertEqual(runner.hosts, ["unix://" + Self.socket, "unix://" + Self.orbSocket, "unix://" + Self.orbSocket])

        runner.refused = [Self.socket, Self.orbSocket]
        XCTAssertEqual(source.snapshot(now: Self.now), .notRunning, "every socket refusing: not running")
    }

    func testDaemonGoneBetweenPsAndInspectIsNotAnEmptyList() {
        let runner = fixture()
        runner.inspect = ShellResult(out: "", err: "Cannot connect to the Docker daemon at unix:///x. Is the docker daemon running?", code: 1)
        XCTAssertEqual(DockerSource(locator: Self.locator(), runner: runner).snapshot(now: Self.now), .notRunning)
        runner.inspect = ShellResult(out: "", err: "timed out after 5 s", code: -2)
        XCTAssertEqual(DockerSource(locator: Self.locator(), runner: runner).snapshot(now: Self.now), .noAnswer)
    }

    func testStillRunningForTheRecheck() {
        let runner = FakeDocker()
        runner.inspect = ShellResult(out: [Self.inspectLine(Self.idA, name: "a", labels: [:]),
                                           Self.inspectLine(Self.idB, name: "b", running: false, labels: [:])].joined(separator: "\n"),
                                     err: "Error: No such object: \(Self.idC)", code: 1)
        let source = DockerSource(locator: Self.locator(), runner: runner)
        XCTAssertEqual(source.stillRunning([Self.idA, Self.idB, Self.idC, "not-an-id"], socket: Self.socket), [Self.idA])
        XCTAssertEqual(runner.calls.first?.args.contains("not-an-id"), false)
        XCTAssertEqual(runner.hosts, ["unix://" + Self.socket])
        runner.inspect = ShellResult(out: "", err: "timed out after 5 s", code: -2)
        XCTAssertNil(source.stillRunning([Self.idA], socket: Self.socket))
        runner.inspect = ShellResult(out: "", err: "Cannot connect to the Docker daemon at unix:///x. Is the docker daemon running?", code: 1)
        XCTAssertNil(source.stillRunning([Self.idA], socket: Self.socket), "a daemon that went away is not 'all stopped'")
        XCTAssertNil(source.stillRunning([Self.idA], socket: Self.orbSocket), "a socket that is not there is never asked")
    }

    // MARK: Parsing

    func testParsers() {
        XCTAssertEqual(DockerParse.psIDs([Self.psLine(Self.idA), "not json", Self.psLine("short"),
                                          Self.psLine(Self.idB, state: "exited")].joined(separator: "\n")), [Self.idA])
        let c = DockerParse.inspect(Self.inspectLine(Self.idA, name: "x", labels: nil))
        XCTAssertEqual(c.first?.name, "x")
        XCTAssertEqual(c.first?.labels, [:])
        XCTAssertEqual(DockerParse.date("2026-03-08T10:00:00.123456789Z"), ISO8601DateFormatter().date(from: "2026-03-08T10:00:00Z"))
        XCTAssertNil(DockerParse.date("0001-01-01T00:00:00Z"))

        XCTAssertEqual(DockerParse.supabaseProjectID("project_id = \"demo-app\""), "demo-app")
        XCTAssertEqual(DockerParse.supabaseProjectID("# c\n  project_id='x' # note\n"), "x")
        XCTAssertNil(DockerParse.supabaseProjectID("[api]\nproject_id = \"nested\""), "only the top-level key")
        XCTAssertNil(DockerParse.supabaseProjectID("project_ids = \"no\""))
    }

    func testRunningForAndVietnamese() {
        let t = Self.now
        XCTAssertEqual(DockerStack.runningFor(since: t.addingTimeInterval(-59), now: t), "Running 0 min")
        XCTAssertEqual(DockerStack.runningFor(since: t.addingTimeInterval(-71 * 3600), now: t), "Running 71 h")
        XCTAssertEqual(DockerStack.runningFor(since: t.addingTimeInterval(-72 * 3600), now: t), "Running 3 days")
        L10n.override = .vi
        XCTAssertEqual(DockerStack.Reason.folderGone(containers: 9).text, "Thư mục project đã mất · 9 container")
        XCTAssertEqual(DockerStack.Reason.running(since: t.addingTimeInterval(-46 * 3600), tiedTo: "my-app", now: t).text,
                       "Chạy 46 giờ · thuộc my-app")
    }
}
