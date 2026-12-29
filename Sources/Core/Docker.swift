import Foundation
import Darwin

// MARK: - Docker source (SPEC §15.1, §15.2 e)
//
// Read-only: the app lists running containers grouped by project and never starts Docker Desktop,
// a VM or the daemon. Docker is asked only when one of the known sockets exists, and every command
// has a 5-second timeout. The only subcommands `Shell.docker` runs are `ps`, `inspect` and `stop`
// (`stop` is used by the Executor in a later step, never here).

/// Where the Docker CLI and socket are looked for. Injected so tests never depend on the machine.
struct DockerLocator {
    var home: String
    /// True when `path` is a Unix socket (symlinks followed: `/var/run/docker.sock` is usually one).
    var isSocket: (String) -> Bool = DockerLocator.systemIsSocket
    var isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }

    /// Docker Desktop first, then OrbStack and Colima (the same sockets `tools/probe-running.sh` reads).
    var socketCandidates: [String] {
        [home + "/.docker/run/docker.sock",
         "/var/run/docker.sock",
         home + "/.orbstack/run/docker.sock",
         home + "/.colima/default/docker.sock",
         home + "/.colima/docker.sock"]
    }

    var binaryCandidates: [String] {
        ["/usr/local/bin/docker",
         "/opt/homebrew/bin/docker",
         "/Applications/Docker.app/Contents/Resources/bin/docker",
         home + "/.docker/bin/docker",
         home + "/.orbstack/bin/docker"]
    }

    /// Every candidate that is a socket, in order. A runtime that crashed can leave its socket file
    /// behind, so the source tries the next one when a socket refuses the connection.
    var sockets: [String] { socketCandidates.filter(isSocket) }
    var socket: String? { sockets.first }
    var binary: String? { binaryCandidates.first(where: isExecutable) }

    static func systemIsSocket(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return st.st_mode & S_IFMT == S_IFSOCK
    }
}

extension Shell {
    /// How long any Docker command may take (SPEC §15.1): past it Docker counts as not answering.
    static let dockerTimeout: TimeInterval = 5

    /// Read-only subcommands, plus `stop` for the Executor's `dockerStop`.
    static let allowedDockerSubcommands: Set<String> = ["ps", "inspect", "stop"]

    /// SPEC §4 invariant 19: `rm`, `rmi`, `down`, `kill`, `prune`, `volume`, `system` and
    /// `compose down` are refused by name, and anything else outside `ps`/`inspect`/`stop` is refused
    /// too. `stop` takes container ids only (no names, no options: the default grace period).
    static func forbiddenDockerReason(_ args: [String]) -> String? {
        guard let sub = args.first else { return "docker needs a subcommand" }
        if sub.hasPrefix("-") { return "docker global options are never passed" }
        let rest = args.dropFirst()
        switch sub.lowercased() {
        case "rm", "rmi", "down", "kill", "prune", "volume", "system":
            return "docker \(sub) is never run by Agent Sweeper"
        case "compose":
            if rest.contains(where: { $0.lowercased() == "down" }) { return "docker compose down is never run by Agent Sweeper" }
            return "docker compose is never run by Agent Sweeper"
        case "ps", "inspect":
            return nil
        case "stop":
            if rest.isEmpty { return "docker stop needs container ids" }
            if rest.contains(where: { $0.hasPrefix("-") }) { return "docker stop runs with the default grace period only" }
            if !rest.allSatisfy(isContainerID) { return "docker stop takes full container ids only" }
            return nil
        default:
            return "docker \(sub) is not run by Agent Sweeper"
        }
    }

    /// A full container id: 64 lowercase hex digits (`--no-trunc`).
    static func isContainerID(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Runs `docker -H unix://<socket> args…`: the socket found is always named, so a remote
    /// `DOCKER_HOST` or context is never used (both are removed from the environment too). The runner
    /// should have the 5-second timeout.
    @discardableResult
    static func docker(_ args: [String], binary: String, socket: String,
                       runner: CommandRunning = ProcessRunner(timeout: dockerTimeout)) -> ShellResult {
        if let why = forbiddenDockerReason(args) { return ShellResult(out: "", err: why, code: refusedCode) }
        return runner.run(binary, ["-H", "unix://" + socket] + args, environment: dockerEnvironment())
    }

    static func dockerEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env.removeValue(forKey: "DOCKER_HOST")
        env.removeValue(forKey: "DOCKER_CONTEXT")
        env["DOCKER_CLI_HINTS"] = "false"
        return env
    }
}

// MARK: - Model

struct DockerContainer: Equatable {
    var id: String
    /// Without the leading "/" that `docker inspect` adds.
    var name: String
    var image: String
    var running: Bool
    var startedAt: Date?
    var labels: [String: String]
}

enum DockerProject: Hashable {
    /// `com.docker.compose.project`.
    case compose(String)
    /// The Supabase CLI's project id (`com.supabase.cli.project`, or `supabase_<service>_<id>` names).
    case supabase(String)

    var name: String {
        switch self {
        case .compose(let n), .supabase(let n): return n
        }
    }

    /// Stable id for a future `CleanItem`.
    var id: String {
        switch self {
        case .compose(let n): return "docker:compose:" + n
        case .supabase(let n): return "docker:supabase:" + n
        }
    }
}

struct DockerStack: Equatable {
    enum Reason: Equatable {
        /// The compose working directory no longer exists (safe).
        case folderGone(containers: Int)
        /// The working directory is on a drive that is not connected, or cannot be read.
        case folderUnknown(containers: Int)
        /// Still running, tied to a repo, folder or project name.
        case running(since: Date?, tiedTo: String, now: Date)

        var text: String {
            switch self {
            case .folderGone(let n):
                return n == 1 ? L("Project folder is gone · 1 container") : L("Project folder is gone · \(n) containers")
            case .folderUnknown(let n):
                return n == 1 ? L("Project folder can't be checked (drive not connected?) · 1 container")
                              : L("Project folder can't be checked (drive not connected?) · \(n) containers")
            case .running(let since, let tiedTo, let now):
                guard let since else { return L("Running · tied to \(tiedTo)") }
                return L("\(DockerStack.runningFor(since: since, now: now)) · tied to \(tiedTo)")
            }
        }
    }

    var project: DockerProject
    var containers: [DockerContainer]
    /// `com.docker.compose.project.working_dir`, when the containers carry it.
    var workingDir: String?
    /// The repo the stack belongs to (by working dir, or by Supabase `project_id`).
    var repoPath: String?
    /// Earliest container start.
    var startedAt: Date?
    var safety: Safety
    var reason: Reason
    /// The socket that listed the stack; the re-check before a stop asks the same one.
    var socket: String?

    var containerIDs: [String] { containers.map(\.id) }

    /// "Running 25 min" / "Running 46 h" / "Running 3 days".
    static func runningFor(since: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
        if minutes < 60 { return L("Running \(minutes) min") }
        let hours = minutes / 60
        if hours < 72 { return L("Running \(hours) h") }
        return L("Running \(hours / 24) days")
    }
}

/// What a `.processes` item keeps of a Docker stack (SPEC §15.2 e): enough to show it, to re-check it
/// and to stop exactly these containers through the socket that listed them. Never the containers'
/// environment or mounts.
struct DockerStackInfo: Codable, Hashable {
    enum Kind: String, Codable { case compose, supabase }
    var kind: Kind
    var project: String
    var containerIDs: [String]
    var containerNames: [String]
    var workingDir: String?
    var startedAt: Date?
    var socket: String?

    init(_ s: DockerStack) {
        switch s.project {
        case .compose(let n): kind = .compose; project = n
        case .supabase(let n): kind = .supabase; project = n
        }
        containerIDs = s.containerIDs
        containerNames = s.containers.map(\.name)
        workingDir = s.workingDir
        startedAt = s.startedAt
        socket = s.socket
    }
}

enum DockerState: Equatable {
    /// No socket, no CLI, or the daemon refused the connection: "Docker is not running" (good news).
    case notRunning
    /// Docker did not answer within 5 s, or answered with something unreadable.
    case noAnswer
    case running([DockerStack])
}

// MARK: - Parsing

enum DockerParse {
    /// Ids from `docker ps --no-trunc --format '{{json .}}'` (one JSON object per line).
    static func psIDs(_ text: String) -> [String] {
        Shell.lines(text).compactMap { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = obj["ID"] as? String, Shell.isContainerID(id) else { return nil }
            if let state = obj["State"] as? String, state != "running" { return nil }
            return id
        }
    }

    /// One JSON object per line, from `inspectFormat`. Only these fields are read: no environment,
    /// no mounts, no command line.
    static let inspectFormat = #"{"Id":{{json .Id}},"Name":{{json .Name}},"Image":{{json .Config.Image}},"Running":{{json .State.Running}},"StartedAt":{{json .State.StartedAt}},"Labels":{{json .Config.Labels}}}"#

    static func inspect(_ text: String) -> [DockerContainer] {
        Shell.lines(text).compactMap { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = obj["Id"] as? String, Shell.isContainerID(id) else { return nil }
            var name = obj["Name"] as? String ?? ""
            if name.hasPrefix("/") { name.removeFirst() }
            return DockerContainer(id: id, name: name, image: obj["Image"] as? String ?? "",
                                   running: obj["Running"] as? Bool ?? false,
                                   startedAt: (obj["StartedAt"] as? String).flatMap(date),
                                   labels: obj["Labels"] as? [String: String] ?? [:])
        }
    }

    /// RFC 3339 with up to nanoseconds ("2026-01-02T03:04:05.123456789Z"); Docker's zero time → nil.
    static func date(_ s: String) -> Date? {
        guard !s.hasPrefix("0001-") else { return nil }
        let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: trimmed)
    }

    /// The project id as the Supabase CLI uses it in labels and container names: runs of characters
    /// other than letters, digits and `_.-` become `_`, leading `_.-` are dropped, at most 40 characters.
    static func sanitizeSupabaseProjectID(_ raw: String) -> String {
        let replaced = raw.replacingOccurrences(of: "[^a-zA-Z0-9_.-]+", with: "_", options: .regularExpression)
        let trimmed = replaced.drop(while: { $0 == "_" || $0 == "." || $0 == "-" })
        return String(trimmed.prefix(40))
    }

    /// A repo file read for matching (`supabase/config.toml`): a regular file only (no symlink, FIFO or
    /// device, which an agent could put in a repo to hang a snapshot), at most 64 KB.
    static func readSmallFile(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 64 * 1024 else { return nil }
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        // `readData(ofLength:)` would raise an exception Swift cannot catch when the read fails.
        guard let data = try? h.read(upToCount: 64 * 1024) ?? Data() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Top-level `project_id = "…"` of a `supabase/config.toml` (before the first `[section]`).
    static func supabaseProjectID(_ toml: String) -> String? {
        for raw in toml.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { return nil }
            guard line.hasPrefix("project_id") else { continue }
            let rest = line.dropFirst("project_id".count).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("=") else { continue }
            var value = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            if let hash = value.range(of: " #") { value = String(value[..<hash.lowerBound]) }
            for q in ["\"", "'"] where value.hasPrefix(q) && value.hasSuffix(q) && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty ? nil : value
        }
        return nil
    }
}

// MARK: - Grouping & classification (SPEC §15.2 e)

enum DockerStacks {
    static let composeProjectLabel = "com.docker.compose.project"
    static let composeWorkingDirLabel = "com.docker.compose.project.working_dir"
    static let supabaseProjectLabel = "com.supabase.cli.project"

    /// `project_id` → repos, from `supabase/config.toml` at the root of each repo.
    static func supabaseProjects(repos: [String], read: (String) -> String? = DockerParse.readSmallFile)
        -> [String: [String]] {
        var out: [String: [String]] = [:]
        for repo in repos {
            guard let text = read(repo + "/supabase/config.toml"), let raw = DockerParse.supabaseProjectID(text) else { continue }
            let id = DockerParse.sanitizeSupabaseProjectID(raw)
            guard !id.isEmpty else { continue }
            out[id, default: []].append(repo)
        }
        return out
    }

    static func project(of c: DockerContainer, supabaseIDs: Set<String>) -> DockerProject? {
        if let id = c.labels[supabaseProjectLabel], !id.isEmpty { return .supabase(id) }
        if let p = c.labels[composeProjectLabel], !p.isEmpty { return .compose(p) }
        // Older Supabase CLI containers without the label: supabase_<service>_<project_id>.
        if c.name.hasPrefix("supabase_"),
           let id = supabaseIDs.sorted(by: { $0.count > $1.count }).first(where: { c.name.hasSuffix("_" + $0) }) {
            return .supabase(id)
        }
        return nil
    }

    /// Running containers that belong to a recognizable project tied to the user's projects, one
    /// stack per project (§15.2 e). `projectRoots` are the project folders (§7) and worktree paths: a
    /// compose stack is listed only when a working dir is inside one (present or gone), a Supabase
    /// stack only when its `project_id` is in a repo's `supabase/config.toml`. Containers of no
    /// project, stacks run from anywhere else, and stopped containers are not listed.
    static func group(_ containers: [DockerContainer],
                      supabaseProjects: [String: [String]] = [:],
                      now: Date = Date(),
                      projectRoots: [String],
                      presence: (String) -> FS.Presence = FS.presence,
                      repoRoot: (String) -> String? = RepoIndex.repoRoot) -> [DockerStack] {
        let ids = Set(supabaseProjects.keys)
        var byProject: [DockerProject: [DockerContainer]] = [:]
        var order: [DockerProject] = []
        for c in containers where c.running {
            guard let p = project(of: c, supabaseIDs: ids) else { continue }
            if byProject[p] == nil { order.append(p) }
            byProject[p, default: []].append(c)
        }
        let stacks = order.compactMap { p -> DockerStack? in
            let members = byProject[p]!.sorted { $0.name < $1.name }
            let started = members.compactMap(\.startedAt).min()
            var stack = DockerStack(project: p, containers: members, workingDir: nil, repoPath: nil,
                                    startedAt: started, safety: .review,
                                    reason: .running(since: started, tiedTo: p.name, now: now))
            // Containers of one project can come from several folders (two worktrees with the same
            // compose project name): only folders inside the user's projects count, and the stack is
            // gone only when every one of them is gone.
            var dirs: [String] = []
            for c in members {
                if let d = c.labels[composeWorkingDirLabel], isInside(d, projectRoots), !dirs.contains(d) { dirs.append(d) }
            }
            if !dirs.isEmpty {
                let states = dirs.map(presence)
                // Safe only when every container comes from a folder inside the user's projects and
                // every one of those folders is gone: a container with no folder, or one from a folder
                // elsewhere, may be live, and a stop would take the whole stack.
                let everyMemberInside = members.allSatisfy { c in
                    c.labels[composeWorkingDirLabel].map { isInside($0, projectRoots) } ?? false
                }
                if let i = states.firstIndex(of: .present) {
                    stack.workingDir = dirs[i]
                    stack.repoPath = repoRoot(dirs[i])
                    let name = ((stack.repoPath ?? dirs[i]) as NSString).lastPathComponent
                    stack.reason = .running(since: started, tiedTo: name, now: now)
                } else if let i = states.firstIndex(of: .unknown) {
                    stack.workingDir = dirs[i]
                    stack.reason = .folderUnknown(containers: members.count)
                } else if everyMemberInside {
                    stack.workingDir = dirs[0]
                    stack.repoPath = repoRoot(dirs[0])
                    stack.safety = .safe
                    stack.reason = .folderGone(containers: members.count)
                } else {
                    stack.workingDir = dirs[0]
                    stack.repoPath = repoRoot(dirs[0])
                    let name = ((stack.repoPath ?? dirs[0]) as NSString).lastPathComponent
                    stack.reason = .running(since: started, tiedTo: name, now: now)
                }
                return stack
            }
            if case .supabase(let id) = p, let repos = supabaseProjects[id], !repos.isEmpty {
                if repos.count == 1 {   // two repos with the same project_id: listed, tied to neither
                    stack.repoPath = repos[0]
                    stack.reason = .running(since: started, tiedTo: (repos[0] as NSString).lastPathComponent, now: now)
                }
                return stack
            }
            return nil
        }
        // Safe first, then the longest running.
        return stacks.sorted {
            if ($0.safety == .safe) != ($1.safety == .safe) { return $0.safety == .safe }
            return ($0.startedAt ?? .distantFuture, $0.project.id) < ($1.startedAt ?? .distantFuture, $1.project.id)
        }
    }

    /// `path` is `root` or below it, for one of `roots` (by path, so it works for a folder that is gone).
    static func isInside(_ path: String, _ roots: [String]) -> Bool {
        let p = (path as NSString).standardizingPath
        return roots.contains { r in
            let root = (r as NSString).standardizingPath
            return !root.isEmpty && root != "/" && (p == root || p.hasPrefix(root + "/"))
        }
    }
}

// MARK: - Source

/// One read-only Docker pass: `docker ps`, then `docker inspect` of the running ids.
struct DockerSource {
    var locator: DockerLocator
    var runner: CommandRunning = ProcessRunner(timeout: Shell.dockerTimeout)

    func snapshot(repos: [String] = [], now: Date = Date(),
                  projectRoots: [String] = [],
                  presence: (String) -> FS.Presence = FS.presence,
                  repoRoot: (String) -> String? = RepoIndex.repoRoot,
                  readFile: (String) -> String? = DockerParse.readSmallFile) -> DockerState {
        switch runningContainers() {
        case .failure(let f): return f.state
        case .success(let (socket, containers)):
            let projects = DockerStacks.supabaseProjects(repos: repos, read: readFile)
            var stacks = DockerStacks.group(containers, supabaseProjects: projects, now: now, projectRoots: projectRoots,
                                            presence: presence, repoRoot: repoRoot)
            for i in stacks.indices { stacks[i].socket = socket }
            return .running(stacks)
        }
    }

    /// For the re-check before `dockerStop` (§4 invariant 14): the containers among `ids` that still
    /// run, asked through the socket that listed them. nil when Docker cannot be asked or its answer
    /// cannot be trusted (an id that is gone is fine; a daemon that went away is not).
    func stillRunning(_ ids: [String], socket: String) -> Set<String>? {
        guard locator.isSocket(socket), let binary = locator.binary else { return nil }
        let valid = ids.filter(Shell.isContainerID)
        guard !valid.isEmpty else { return [] }
        let r = Shell.docker(["inspect", "--type", "container", "--format", DockerParse.inspectFormat] + valid,
                             binary: binary, socket: socket, runner: runner)
        guard Self.usable(r) else { return nil }
        return Set(DockerParse.inspect(r.out).filter(\.running).map(\.id))
    }

    /// `inspect` exits 1 when one of the ids no longer exists but still prints the others; that is the
    /// only failure whose output is used.
    static func usable(_ r: ShellResult) -> Bool {
        if r.code == 0 { return true }
        guard r.code == 1 else { return false }
        let lines = Shell.lines(r.err.lowercased())
        return !lines.isEmpty && lines.allSatisfy { $0.contains("no such object") || $0.contains("no such container") }
    }

    private func runningContainers() -> Result<(String, [DockerContainer]), DockerFailure> {
        // Never start anything: no socket (Docker Desktop, OrbStack or Colima not running) → stop here.
        guard let binary = locator.binary else { return .failure(.init(.notRunning)) }
        for socket in locator.sockets {
            let ps = Shell.docker(["ps", "--no-trunc", "--format", "{{json .}}"], binary: binary, socket: socket, runner: runner)
            if ps.code != 0 {
                let state = Self.state(for: ps)
                if state == .notRunning { continue }   // a stale socket file: try the next runtime
                return .failure(.init(state))
            }
            let ids = DockerParse.psIDs(ps.out)
            // Output that is there but not one line of it readable: an answer we do not understand,
            // never "nothing is running".
            guard !ids.isEmpty else { return Shell.lines(ps.out).isEmpty ? .success((socket, [])) : .failure(.init(.noAnswer)) }
            let inspect = Shell.docker(["inspect", "--type", "container", "--format", DockerParse.inspectFormat] + ids,
                                       binary: binary, socket: socket, runner: runner)
            // A container that stopped between the two calls is fine; a daemon that went away is not.
            guard Self.usable(inspect) else { return .failure(.init(Self.state(for: inspect))) }
            let containers = DockerParse.inspect(inspect.out)
            if containers.isEmpty, inspect.code == 0 { return .failure(.init(.noAnswer)) }
            return .success((socket, containers))
        }
        return .failure(.init(.notRunning))
    }

    /// A daemon that refuses the connection (a stale socket file) is "not running"; a timeout or any
    /// other failure is "did not answer".
    static func state(for r: ShellResult) -> DockerState {
        let err = r.err.lowercased()
        if err.contains("cannot connect to the docker daemon") || err.contains("connection refused")
            || err.contains("no such file or directory") || err.contains("is the docker daemon running") {
            return .notRunning
        }
        return .noAnswer
    }
}

struct DockerFailure: Error {
    let state: DockerState
    init(_ state: DockerState) { self.state = state }
}
