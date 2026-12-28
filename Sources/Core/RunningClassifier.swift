import Foundation

// MARK: - Running processes: classification (SPEC §15.1, §15.2)
//
// A pure function from one snapshot (plus what earlier snapshots showed about CPU progress, and the
// transcripts' modification times) to the rows of the Running pages: agent sessions, stuck tasks, MCP
// servers, dev servers and sleep blockers. Docker stacks come from their own source (§15.2 e). Nothing
// here reads the machine or acts on a process. A process that is neither started by an agent nor an
// orphan that looks like agent work is not listed at all.

enum RunningGroup: String, Codable, CaseIterable {
    case session, task, mcpServer, devServer, sleepBlocker
}

/// Where a spinning orphan was started (its cwd, executable or an argument).
enum OrphanPlace: String, Codable {
    case temporaryFolder, projectFolder

    var text: String { self == .temporaryFolder ? L("started in a temporary folder") : L("started in a project folder") }
}

/// Why a row is listed, and so its safety. `text` is the English sentence; the UI localizes later.
enum RunningReason: Hashable, Codable {
    // Sessions
    case activeRecently(ago: TimeInterval)
    case startedRecently(age: TimeInterval)
    case noActivity(duration: TimeInterval, rssBytes: Int64, children: Int)
    case activityUnknown(age: TimeInterval)
    // Tasks
    case waitingForInput(command: String)
    case noProgress(duration: TimeInterval)
    case spinning(duration: TimeInterval)
    /// `viaShell`: its parent is a shell still waiting for it, not launchd.
    case spinningOrphan(duration: TimeInterval, place: OrphanPlace, viaShell: Bool = false)
    /// A test runner left behind (SPEC §15.1). `worker`: a worker whose run has ended (its own parent
    /// exited); otherwise the run itself, or a worker of it, which may still be going.
    case leftTestRunner(runner: String, worker: Bool, age: TimeInterval)
    // MCP servers
    case sessionEnded
    case followsSession
    case usedByLiveSession
    /// Copies of one server under several sessions, in one row (the MCP page).
    case usedByLiveSessions(count: Int)
    case followsSessions(count: Int)
    case heldByApp(app: String)
    case extraCopies(app: String, copies: Int)
    // Dev servers
    case folderGone(port: Int?)
    case leftRunning(agent: String?, port: Int, age: TimeInterval)
    // Sleep blockers
    case keepsAwake(owner: String, duration: TimeInterval?)

    /// The case without its values ("noActivity"): a stop needs the same kind of reason as the scan
    /// (SPEC §4 invariant 16), while durations and sizes may have moved.
    var kind: String {
        Mirror(reflecting: self).children.first?.label ?? String(describing: self)
    }

    var text: String {
        typealias F = RunningFormat
        switch self {
        case .activeRecently(let ago): return L("Active \(F.duration(ago)) ago")
        case .startedRecently(let age): return L("Started \(F.duration(age)) ago")
        case .noActivity(let d, let rss, let n):
            return n == 1 ? L("No activity for \(F.duration(d)) · \(F.bytes(rss)) · 1 child process")
                : L("No activity for \(F.duration(d)) · \(F.bytes(rss)) · \(String(n)) child processes")
        case .activityUnknown(let age): return L("Activity unknown · started \(F.duration(age)) ago")
        case .waitingForInput(let cmd): return L("Waiting for input · \(cmd)")
        case .noProgress(let d): return L("No progress for \(F.duration(d))")
        case .spinning(let d): return L("Using a full CPU core for \(F.duration(d))")
        case .spinningOrphan(let d, let place, let viaShell):
            return viaShell ? L("Using a full CPU core for \(F.duration(d)) · its agent has exited · \(place.text)")
                : L("Using a full CPU core for \(F.duration(d)) · its parent has exited · \(place.text)")
        case .leftTestRunner(let runner, let worker, let age):
            return worker ? L("Left over from a \(runner) run that has ended · started \(F.duration(age)) ago")
                : L("\(runner) left running after its parent exited · started \(F.duration(age)) ago")
        case .sessionEnded: return L("Its agent session has ended")
        case .followsSession: return L("Stops with its session")
        case .usedByLiveSession: return L("Used by a live session")
        case .usedByLiveSessions(let n): return L("Used by \(String(n)) live sessions")
        case .followsSessions(let n): return L("Stops with its \(String(n)) sessions")
        case .heldByApp(let app): return L("Started by \(app)")
        case .extraCopies(let app, let n): return L("\(String(n)) copies held by \(app)")
        case .folderGone(let port): return port.map { L("Its folder is gone · port \(String($0))") } ?? L("Its folder is gone")
        case .leftRunning(let agent, let port, let age):
            return agent.map { L("Left running by \($0) · port \(String(port)) · \(F.duration(age))") }
                ?? L("Left running by an agent · port \(String(port)) · \(F.duration(age))")
        case .keepsAwake(let owner, let d):
            return d.map { L("\(owner) has kept the Mac awake for \(F.duration($0))") } ?? L("\(owner) is keeping the Mac awake")
        }
    }
}

/// What stopping a row reaches (SPEC §4 invariant 17): the process alone, or the members of its
/// tree that share its process group. Descendants in another group are never signalled with it.
struct StopReach: Hashable, Codable {
    struct Part: Hashable, Codable {
        var count: Int
        var rssBytes: Int64
        var ports: [Int]
    }
    /// The process itself.
    var own: Part
    /// The process and its descendants in its process group.
    var group: Part
    /// Names of descendants that left the group: they keep running after a group stop.
    var outsideGroup: [String]
}

/// One row of the Running pages.
struct RunningItem: Hashable, Codable, Identifiable {
    var id: String
    var group: RunningGroup
    var safety: Safety
    var reason: RunningReason
    var identity: ProcessIdentity
    var pgid: Int32
    /// "Claude Code", "example-mcp", "node", "less"…
    var title: String
    /// Masked command line (SecretMasker).
    var command: String
    var cwd: String?
    var ports: [Int]
    /// RSS and CPU time of the process and everything under it.
    var rssBytes: Int64
    var cpuTime: TimeInterval
    /// The process and its descendants.
    var processCount: Int
    /// The agent that started it ("Claude Code", "Claude", "Cursor"…), nil for an orphan.
    var agent: String?
    /// Agent app that holds the session (Claude Desktop…): no stop offered, only a hint (SPEC §15.8).
    var heldBy: String?
    /// `id` of the session row this row belongs to.
    var sessionID: String?
    /// MCP servers: normalized command shared by every copy.
    var groupKey: String?
    /// MCP servers: copies with the same `groupKey` in the snapshot.
    var copies: Int
    /// Whether a stop can be offered for this row on its own.
    var canStop: Bool
    var hint: String?
    /// Sessions: stopping may signal the whole process group, which belongs to this session only
    /// (SPEC §4 invariant 17). Otherwise only the process itself.
    var groupScope: Bool = false
    /// Sleep blockers: the longest of the process's assertions.
    var duration: TimeInterval? = nil
    /// What a stop of this row reaches, for the confirmation sheet; nil when unknown (old data).
    var reach: StopReach? = nil
    /// CPU time of the process and everything under it over the last hour (SPEC §15.4); nil until
    /// the app has seen the process in two snapshots (or it is younger than an hour).
    var cpuLastHour: TimeInterval? = nil
    /// MCP servers under a session: the session's folder name, so the row says which session uses it.
    var sessionPlace: String? = nil
    /// Sessions: the agent's id of the session (its transcript's name, or the id it was resumed with).
    var agentSessionID: String? = nil
    /// Sessions: `agentSessionID` is the name of a transcript matched to the process (not only `--resume`).
    var transcriptMatched: Bool? = nil
    /// Sessions: the session's name in its app (Claude Desktop's title), when known.
    var sessionName: String? = nil
    /// Sessions: a link that opens the session in the app that holds it (SPEC §15.2 a).
    var openLink: SessionLink? = nil
    /// Sessions held by an app: when that app's process started (Desktop reopens its sessions at launch).
    var heldBySince: Date? = nil
    /// MCP servers: the config entries this server comes from; nil when no config was read for it.
    var mcpSources: [MCPSource]? = nil
    /// MCP servers under sessions: the apps that hold those sessions, "" for a terminal.
    var sessionHolders: [String]? = nil
    /// A row that stands for the copies of one server under several sessions: how many rows it holds
    /// and the folders of their sessions. It is only shown, never acted on.
    var mergedRows: Int? = nil
    var sessionPlaces: [String]? = nil
    /// Such a row: some of its copies match no config entry.
    var someUndeclared: Bool? = nil

    /// MCP servers: the name its config gives it, when every copy comes from entries of that one name.
    var configName: String? {
        guard group == .mcpServer, someUndeclared != true else { return nil }
        let names = Set((mcpSources ?? []).map(\.name))
        return names.count == 1 ? names.first.flatMap { $0.isEmpty ? nil : $0 } : nil
    }

    var isSelectable: Bool { safety.isSelectable && canStop }

    static func id(_ identity: ProcessIdentity) -> String {
        "\(identity.pid)@\(Int64((identity.start.timeIntervalSince1970 * 1000).rounded()))"
    }
}

/// The two thresholds of SPEC §15.7 that classification needs.
struct RunningSettings: Equatable {
    var idleHours: Int = 6
    var stuckMinutes: Int = 30
}

/// What classification needs to know about the Mac besides the snapshot.
struct RunningContext {
    /// Agent Sweeper itself: it and its ancestors are never listed.
    var selfPID: Int32 = getpid()
    /// Project folders and worktrees: an orphan dev server is listed only when its cwd is under one.
    var agentFolders: [String] = []
    /// Temporary folders (besides `/tmp`, `/private/tmp` and `/private/var/folders/*/*/T`): `$TMPDIR`.
    var temporaryFolders: [String] = [NSTemporaryDirectory()]
    /// False only when the folder is known to be gone: a folder the app may not read (a protected
    /// folder, a volume not mounted) counts as present, so it never makes a row `safe`.
    var folderExists: (String) -> Bool = { path in !RunningContext.isGone(path) }

    static func isGone(_ path: String) -> Bool {
        var st = stat()
        if lstat(path, &st) == 0 { return false }
        return errno == ENOENT || errno == ENOTDIR
    }
}

// MARK: - CPU progress between snapshots

/// CPU time of each process across snapshots, kept in memory only (SPEC §15.1). Progress means at
/// least half a percent of one core on average (and 0.2 s) since the previous snapshot, so the timers
/// of an idle process do not count as activity.
struct ActivityLedger: Equatable {
    struct Sample: Equatable { var at: Date; var cpu: TimeInterval }
    struct Entry: Equatable {
        var firstSeen: Date
        /// When CPU time last grew enough to count as progress (nil: not since first seen).
        var lastProgress: Date?
        /// The previous recording (every snapshot, not thinned).
        var previous: Sample
        /// Recent samples, at least a minute apart: the newest one older than the longest window, and
        /// everything after it.
        var samples: [Sample]
    }

    static let minProgressCPU: TimeInterval = 0.2
    static let minProgressShare = 0.005
    /// SPEC §15.2 b: spinning is ≥ 80 % of one core over ≥ 10 minutes.
    static let spinWindow: TimeInterval = 600
    static let spinShare = 0.8
    /// SPEC §15.1: a spinning orphan needs ≥ 80 % of a core over ≥ 30 minutes, measured across snapshots.
    static let orphanSpinWindow: TimeInterval = 1800
    /// SPEC §15.4: the Overview card and the CPU column show CPU over the last hour.
    static let hourWindow: TimeInterval = 3600
    /// Samples closer together than this are not kept (the 10-second refresh would keep hundreds).
    static let sampleSpacing: TimeInterval = 60

    private(set) var entries: [ProcessIdentity: Entry] = [:]

    /// The ledger after `snapshot`. Processes that are gone are dropped.
    func recording(_ snapshot: ProcessSnapshot) -> ActivityLedger {
        var next = ActivityLedger()
        let t = snapshot.takenAt
        for p in snapshot.processes.values {
            let sample = Sample(at: t, cpu: p.cpuTime)
            guard var e = entries[p.identity] else {
                next.entries[p.identity] = Entry(firstSeen: t, lastProgress: nil, previous: sample, samples: [sample])
                continue
            }
            // Compared with the previous snapshot only, so a long idle time never raises the bar.
            let grown = p.cpuTime - e.previous.cpu
            let span = t.timeIntervalSince(e.previous.at)
            if grown >= max(Self.minProgressCPU, span * Self.minProgressShare) { e.lastProgress = t }
            e.previous = sample
            if let last = e.samples.last, t.timeIntervalSince(last.at) < Self.sampleSpacing {
                // Too close to the previous sample: not kept.
            } else {
                e.samples.append(sample)
            }
            let longest = max(Self.spinWindow, Self.orphanSpinWindow, Self.hourWindow)
            while e.samples.count >= 2, e.samples[1].at <= t.addingTimeInterval(-longest) { e.samples.removeFirst() }
            next.entries[p.identity] = e
        }
        return next
    }

    func entry(_ id: ProcessIdentity) -> Entry? { entries[id] }

    /// Since when CPU time has not grown, when known (the process was seen in an earlier snapshot).
    func quietSince(_ id: ProcessIdentity, now: Date) -> Date? {
        guard let e = entries[id], e.firstSeen < now else { return nil }
        return e.lastProgress ?? e.firstSeen
    }

    /// CPU time used over the last hour: the whole life of a process younger than an hour; otherwise
    /// from the newest sample at least an hour old, scaled to one hour (background reads are 15 min
    /// apart, so that sample can be older). nil while the app has watched an older process for less
    /// than `minHourCoverage`: a shorter span would understate it.
    func cpuLastHour(_ p: RunningProcess, now: Date) -> TimeInterval? {
        let start = now.addingTimeInterval(-Self.hourWindow)
        if p.start >= start { return p.cpuTime }
        guard let e = entries[p.identity] else { return nil }
        let base = e.samples.last(where: { $0.at <= start }) ?? e.samples.first
        guard let b = base, now.timeIntervalSince(b.at) >= Self.minHourCoverage else { return nil }
        let span = now.timeIntervalSince(b.at)
        return max(0, p.cpuTime - b.cpu) * min(1, Self.hourWindow / span)
    }

    /// How long a process must have been watched before its CPU over the last hour is shown.
    static let minHourCoverage: TimeInterval = 50 * 60

    /// Average share of one core over at least `window`, and over how long: from the samples, or (only
    /// when `lifetime` allows it) from the whole life of the process when no sample is old enough.
    func cpuShare(_ p: RunningProcess, now: Date, window: TimeInterval = ActivityLedger.spinWindow,
                  lifetime: Bool = true) -> (share: Double, over: TimeInterval)? {
        if let old = entries[p.identity]?.samples.last(where: { $0.at <= now.addingTimeInterval(-window) }) {
            let span = now.timeIntervalSince(old.at)
            return span > 0 ? ((p.cpuTime - old.cpu) / span, span) : nil
        }
        guard lifetime else { return nil }
        let age = now.timeIntervalSince(p.start)
        guard age >= window else { return nil }
        return (p.cpuTime / age, age)
    }
}

// MARK: - Transcripts

/// The transcript a session was matched to: which file, its last write, and how long after the
/// process start it was created.
struct TranscriptMatch: Equatable {
    var path: String
    var modified: Date
    var delta: TimeInterval
}

/// The transcript of an agent session, when the session can be matched to one.
protocol TranscriptActivityReading {
    func match(cwd: String, processStart: Date) -> TranscriptMatch?
}

struct NoTranscriptActivity: TranscriptActivityReading {
    func match(cwd: String, processStart: Date) -> TranscriptMatch? { nil }
}

/// SPEC §15.8: a Claude Code process is matched to the transcript in `~/.claude/projects/<encoded
/// cwd>/` that was created closest after the process started, within a few minutes. Two candidates
/// about as close, or none → no match ("activity unknown"). The classifier also gives a transcript
/// that several sessions of one folder would match to the closest of them only.
struct ClaudeTranscriptMatcher: TranscriptActivityReading {
    var projectsDir: String
    /// How long after the start a transcript may begin and still count.
    var window: TimeInterval = 300
    /// Clock slack: a transcript created this much before the process still counts.
    var slack: TimeInterval = 5
    /// Two candidates closer than this to each other are ambiguous.
    var tie: TimeInterval = 1

    func match(cwd: String, processStart: Date) -> TranscriptMatch? {
        let fm = FileManager.default
        var candidates: [TranscriptMatch] = []
        for folder in Self.folderNames(cwd) {
            let dir = projectsDir + "/" + folder
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names where name.hasSuffix(".jsonl") {
                guard let attrs = try? fm.attributesOfItem(atPath: dir + "/" + name),
                      (attrs[.type] as? FileAttributeType) == .typeRegular,
                      let created = attrs[.creationDate] as? Date, let modified = attrs[.modificationDate] as? Date else { continue }
                let delta = created.timeIntervalSince(processStart)
                if delta >= -slack, delta <= window {
                    candidates.append(TranscriptMatch(path: dir + "/" + name, modified: modified, delta: delta))
                }
            }
        }
        let sorted = candidates.sorted { abs($0.delta) < abs($1.delta) }
        guard let best = sorted.first else { return nil }
        if sorted.count > 1, abs(sorted[1].delta) - abs(best.delta) < tie { return nil }
        return best
    }

    /// Claude Code names the folder after the cwd with `/` and `.` (newer versions: every UTF-16 code
    /// unit that is not an ASCII letter or digit, as JavaScript's `replace(/[^a-zA-Z0-9]/g, "-")`)
    /// turned into `-`.
    static func folderNames(_ cwd: String) -> [String] {
        let dots = String(cwd.map { $0 == "/" || $0 == "." ? "-" : $0 })
        let all = String(cwd.utf16.map { u -> Character in
            let alnum = (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122)
            return alnum ? Character(UnicodeScalar(UInt8(u))) : "-"
        })
        return dots == all ? [dots] : [dots, all]
    }
}

// MARK: - Classifier

enum RunningClassifier {
    static func classify(_ snap: ProcessSnapshot,
                         ledger: ActivityLedger = ActivityLedger(),
                         transcripts: TranscriptActivityReading = NoTranscriptActivity(),
                         settings: RunningSettings = RunningSettings(),
                         context: RunningContext = RunningContext(),
                         now: Date? = nil) -> [RunningItem] {
        Pass(snap: snap, ledger: ledger, transcripts: transcripts, settings: settings, context: context,
             now: now ?? snap.takenAt).run()
    }

    // MARK: Recognizers

    /// The agent app a process belongs to (its main process or a helper inside its bundle).
    /// Claude Code's own CLI can ship as a bundle (`…/Application Support/Claude/claude-code…/claude.app/
    /// Contents/MacOS/claude`): that process is a session, not an app.
    static func agentApp(_ args: String) -> String? {
        guard args.contains(".app/"), let (name, kind) = ToolRecognizer.match(args), kind == .agent else { return nil }
        if agentCLI(args) == "Claude Code" { return nil }
        return name
    }

    static let interpreters: Set<String> = ["node", "bun", "deno"]

    /// An agent CLI session: `claude`, `codex`, or node running their package. Stricter than
    /// `ToolRecognizer`, which also names a process by a later word on its command line.
    static func agentCLI(_ args: String) -> String? {
        let words = commandWords(args)
        guard let first = words.first else { return nil }
        let exe = (first as NSString).lastPathComponent
        let script = words.count > 1 ? words[1] : ""
        let lowerScript = script.lowercased()
        if exe == "claude" { return "Claude Code" }
        if exe == "codex" { return "Codex" }
        if interpreters.contains(exe) {
            let base = (script as NSString).lastPathComponent
            if base == "claude" || lowerScript.contains("@anthropic-ai/claude-code/") || lowerScript.contains("/claude-code/cli") {
                return "Claude Code"
            }
            if base == "codex" || lowerScript.contains("@openai/codex/") { return "Codex" }
        }
        return nil
    }

    /// The session id an agent CLI was started with: `--resume=<uuid>`, `--resume <uuid>`, `--session-id …`.
    /// Only a UUID counts.
    static func resumeID(_ args: String) -> String? {
        let words = commandWords(args)
        for (i, w) in words.enumerated() {
            for flag in ["--resume", "--session-id", "-r"] {
                var value: String?
                if w == flag, i + 1 < words.count { value = words[i + 1] }
                else if w.hasPrefix(flag + "=") { value = String(w.dropFirst(flag.count + 1)) }
                if let v = value, UUID(uuidString: v) != nil { return v.lowercased() }
            }
        }
        return nil
    }

    /// The command line split into words, keeping `Application Support` in one word
    /// (`/Users/me/Library/Application Support/Claude/claude-code/2.0.0/claude --flag`).
    static func commandWords(_ args: String) -> [String] {
        let joiner: Character = "\u{1}"
        let protected = args.replacingOccurrences(of: "Application Support/", with: "Application\(joiner)Support/")
        return protected.split(separator: " ").map { String($0).replacingOccurrences(of: String(joiner), with: " ") }
    }

    /// Executables of the system: never spinning orphans.
    static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"]

    /// Inside an app, app extension or framework bundle: apps and their helpers have ppid 1 too.
    static func isBundled(_ executable: String) -> Bool {
        return executable.contains(".app/") || executable.contains(".appex/") || executable.contains(".framework/")
    }

    /// Pagers and editors: always waiting for someone.
    static let waitingCommands: Set<String> = ["less", "more", "most", "man", "vim", "vi", "nvim", "nano", "emacs", "pico"]
    /// Commands that may be waiting for a password, or may just be working.
    static let promptCommands: Set<String> = ["ssh", "sudo", "su", "gpg", "gpg2", "pinentry", "pinentry-mac", "passwd"]

    /// What an agent starts a stdio MCP server with.
    static let stdioRunners: Set<String> = ["node", "npx", "uvx", "uv", "python", "python3", "bun", "bunx", "deno", "docker", "pnpm"]

    /// `npx` itself, or `npm exec`, which is how npm 7+ shows an `npx` run in `ps`.
    static func isNpx(_ args: String) -> Bool {
        let words = commandWords(args)
        guard let first = words.first else { return false }
        let exe = (first as NSString).lastPathComponent
        return exe == "npx" || (exe == "npm" && words.count > 1 && words[1] == "exec")
    }

    /// Editors count as agents only through their agent processes (SPEC §15.1): what runs below their
    /// terminal, and their own helpers, has no agent ancestry.
    static let editors: Set<String> = ["Cursor", "VS Code", "Windsurf"]

    /// A shell started with `-c` (alone or in a cluster such as `-lc`) and without `-i`.
    static func runsCommand(_ args: String) -> Bool {
        let flags = commandWords(args).dropFirst().prefix { $0.hasPrefix("-") && !$0.hasPrefix("--") }
        return flags.contains { $0.contains("c") } && !flags.contains { $0.contains("i") }
    }

    static let shells: Set<String> = ["sh", "zsh", "bash", "fish", "dash", "tcsh", "csh", "ksh", "nu", "-sh", "-zsh", "-bash", "-fish"]

    /// Executables of an orphan's first word that are inside a bundle: everything before the first
    /// option, so a path with spaces (`/Applications/Some Editor.app/…/Some Editor Helper --type=x`)
    /// is still seen whole. An argument that is a bundle path also counts (conservative).
    static func isBundledCommand(_ args: String) -> Bool {
        guard args.hasPrefix("/") else { return false }
        if ProcessTable.isPythonInterpreter(args) { return false }
        let head = args.range(of: " -").map { String(args[..<$0.lowerBound]) } ?? args
        return isBundled(head)
    }

    /// Programs that sit between a left-over dev server and launchd (`npm run dev` → `sh -c vite` → `node`).
    /// `node` counts only when it runs one of these (a package manager's own script); any other node
    /// script could be the user's process manager (`forever`).
    static let devRunners: Set<String> = ["npm", "npx", "pnpm", "yarn", "bun", "bunx", "deno", "turbo",
                                          "concurrently", "nodemon", "env", "uv", "uvx", "go", "cargo"]

    static func isDevRunner(_ args: String) -> Bool {
        let words = commandWords(args)
        let name = ProcessTable.executableName(args).lowercased()
        if devRunners.contains(name) { return true }
        guard name == "node", let script = words.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return false }
        let base = ((script as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return nodeRunnerScripts.contains(base)
    }

    /// Scripts `node` runs that are package managers or dev tools, never process managers (`forever`,
    /// `pm2-runtime`, even from `node_modules/.bin`).
    static let nodeRunnerScripts: Set<String> = ["npm-cli", "npx-cli", "npm", "npx", "pnpm", "pnpx", "yarn", "yarnpkg",
                                                 "turbo", "concurrently", "nodemon", "bun", "bunx", "next", "vite",
                                                 "nuxt", "astro", "webpack", "tsx", "ts-node"]

    static let launchers: Set<String> = ["node", "npx", "npm", "exec", "uvx", "uv", "run", "tool", "python", "python3",
                                         "bun", "bunx", "deno", "pnpm", "dlx", "yarn", "pipx", "env"]

    /// Shown name of a command word: the package for `…/node_modules/<pkg>/…`, else the basename,
    /// without an npm version (`example-mcp@1.2.3` → `example-mcp`).
    static func displayName(_ word: String) -> String {
        var w = word
        if let r = w.range(of: "/node_modules/", options: .backwards) {
            var rest = String(w[r.upperBound...])
            if rest.hasPrefix(".bin/") { rest = String(rest.dropFirst(5)) }
            let parts = rest.split(separator: "/").map(String.init)
            if let head = parts.first {
                w = head.hasPrefix("@") && parts.count > 1 ? head + "/" + parts[1] : head
            }
        } else if w.contains("/"), !w.contains("://"), !w.hasPrefix("@") {
            w = (w as NSString).lastPathComponent
        }
        if let at = w.lastIndex(of: "@"), at != w.startIndex, !w.contains("://") {
            w = String(w[..<at])
        }
        return w
    }

    /// MCP server by command (SPEC §15.2 c).
    /// Only the executable and the package or script it runs are looked at, never other arguments
    /// (`uv run pytest tests/test_mcp.py` is not a server).
    static func looksLikeMCP(_ args: String) -> Bool {
        let words = commandWords(args)
        guard let first = words.first else { return false }
        let exe = displayName(first).lowercased()
        var checked = [exe]
        if let pkg = packageWord(words) { checked.append(displayName(pkg).lowercased()) }
        for w in checked {
            if w.hasPrefix("@modelcontextprotocol/") || w == "mcp" || w.hasSuffix("/mcp") || w.hasPrefix("mcp-") || w.hasSuffix("-mcp")
                || w.hasSuffix("_mcp") || w.contains("-mcp-") || w.contains("mcp-server") || w.contains("mcp-proxy") {
                return true
            }
        }
        // `uvx <pkg>` / `uv tool run <pkg>`: any package with "mcp" in its name.
        let isUVTool = exe == "uvx" || (exe == "uv" && words.count > 2 && words[1] == "tool" && words[2] == "run")
        if isUVTool, let pkg = packageWord(words), displayName(pkg).lowercased().contains("mcp") { return true }
        return false
    }

    /// Options of launchers that take a value (`uvx --from <spec> <tool>`).
    static let launcherOptionsWithValue: Set<String> = ["--from", "--with", "--python", "-p", "--package", "--prefix", "-c"]

    /// The first word after the launchers and their options: the package or script that runs.
    static func packageWord(_ words: [String]) -> String? {
        var i = 0
        while i < words.count {
            let w = words[i]
            if w.hasPrefix("-") {
                i += launcherOptionsWithValue.contains(w) ? 2 : 1
            } else if launchers.contains(displayName(w).lowercased()) {
                i += 1
            } else {
                return i == 0 ? nil : w
            }
        }
        return nil
    }

    /// Dev servers and the tools that run them, by command name. `tsx` and `ts-node` are not here: MCP
    /// servers in development are started with them too.
    static let devServerTools: Set<String> = ["next", "vite", "nuxt", "nuxi", "astro", "webpack", "webpack-dev-server", "turbo",
                                              "concurrently", "nodemon", "uvicorn", "gunicorn", "flask", "fastapi"]
    static let packageManagers: Set<String> = ["pnpm", "npm", "npm-cli", "yarn", "bun"]
    /// Options of package managers and `uv` followed by a value (`pnpm --filter web dev`).
    static let managerOptionsWithValue: Set<String> = ["--filter", "-F", "-C", "--dir", "--cwd", "--directory", "--project"]
    static let scriptFileExtensions: Set<String> = ["js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx"]

    /// A command that is a dev server once something below it listens on a port: a script of the
    /// project's package.json (`pnpm dev`, `bun run start`) or a known dev tool (`npx vite`). Packages
    /// and script files (`npx some-server`, `node index.js`) are not: an MCP server may open a port of
    /// its own in a child process.
    static func startsDevServer(_ args: String) -> Bool {
        let words = commandWords(args)
        var projectScript = false
        var i = 0
        while i < words.count {
            let w = words[i]
            // The package of a workspace whose script runs: an MCP server's own is not a dev server.
            if w == "--filter" || w == "-F" || w == "workspace", i + 1 < words.count {
                if words[i + 1].lowercased().contains("mcp") { return false }
                i += 2
                continue
            }
            if w.hasPrefix("-") {
                if w.hasPrefix("--filter="), w.lowercased().contains("mcp") { return false }
                i += launcherOptionsWithValue.contains(w) || managerOptionsWithValue.contains(w) ? 2 : 1
                continue
            }
            let name = (displayName(w) as NSString).deletingPathExtension.lowercased()
            if packageManagers.contains(name) { projectScript = true }
            else if name == "task", i > 0, displayName(words[i - 1]).lowercased() == "deno" { projectScript = true }
            else if name == "x", i > 0, displayName(words[i - 1]).lowercased() == "bun" { projectScript = false }
            else if name == "run" { /* `pnpm run dev`, `uv run flask`: as before it */ }
            else if launchers.contains(name) { projectScript = false }   // npx, node, exec, dlx…: a package or a file
            else {
                if devServerTools.contains(name) { return true }
                if name == "manage" { return words.contains("runserver") }
                return projectScript && !w.contains("/") && !w.lowercased().contains("mcp")
                    && !scriptFileExtensions.contains((w as NSString).pathExtension.lowercased())
            }
            i += 1
        }
        return false
    }

    /// The same server started several times gets the same key: launchers and flags dropped, paths
    /// and packages by name (a script file by its whole path, from `cwd` when relative), secrets masked.
    static func mcpKey(_ args: String, cwd: String? = nil) -> (key: String, title: String) {
        let names = MCPCommand.stripped(args).words.map { $0.hasPrefix("-") ? $0 : displayName($0) }
        var title = names.first { !$0.hasPrefix("-") } ?? ProcessTable.executableName(args)
        // A proxy to a remote server (`mcp-remote https://mcp.example.com/sse`) is named by its host too,
        // so two proxies to different servers can be told apart.
        if let host = names.lazy.compactMap({ URL(string: $0)?.host }).first(where: { !$0.isEmpty }) {
            title += " · " + host
        }
        return (MCPCommand.key(args, cwd: cwd), title)
    }

    /// A worker without its run is listed once it is this old (counted from its own start).
    static let leftWorkerAge: TimeInterval = 5 * 60
    /// A run without its agent may be one started on purpose in the background: only after this long.
    static let leftRunAge: TimeInterval = 30 * 60

    /// Options of node followed by a value of their own, which is not the script.
    static let nodeValueOptions: Set<String> = ["-r", "--require", "--import", "--loader", "--experimental-loader", "-C", "--conditions", "--env-file",
                                                "--env-file-if-exists", "--disable-warning", "--title", "--inspect-port"]

    /// Where the script node runs is on its command line; nil without one (`node -e …`).
    static func scriptIndex(_ words: [String]) -> Int? {
        var i = 1
        while i < words.count, words[i].hasPrefix("-") {
            if ["-e", "--eval", "-p", "--print"].contains(words[i]) { return nil }
            i += nodeValueOptions.contains(words[i]) ? 2 : 1
        }
        return i < words.count ? i : nil
    }

    static let nodeTestRunners: Set<String> = ["vitest", "jest", "mocha", "ava"]
    static let jestWorker = "jest-worker"

    /// The test runner a process belongs to, and whether it is one of its workers. Only the program
    /// and the script it runs are looked at, never other arguments.
    static func testRunner(_ args: String) -> (name: String, worker: Bool)? {
        // The name a node test process gives itself: `node (vitest)`, `node (vitest 3)`.
        if args.hasPrefix("node (") {
            let inner = args.dropFirst("node (".count).prefix { $0 != ")" }.split(separator: " ")
            guard let name = inner.first.map(String.init), nodeTestRunners.contains(name) else { return nil }
            return (name, inner.count > 1 && Int(inner[1]) != nil)
        }
        let words = commandWords(args)
        guard let first = words.first else { return nil }
        let exe = ProcessTable.executableName(args).lowercased()
        func base(_ w: String) -> String { ((w as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() }
        if exe.hasPrefix("python") {
            // `python -u -m pytest`, `python .venv/bin/pytest`.
            var rest = words.dropFirst()
            while let w = rest.first, w.hasPrefix("-"), w != "-m" { rest = rest.dropFirst(w == "-W" || w == "-X" ? 2 : 1) }
            if rest.first == "-m" { return rest.dropFirst().first == "pytest" ? ("pytest", false) : nil }
            guard let script = rest.first, ["pytest", "py.test"].contains((script as NSString).lastPathComponent) else { return nil }
            return ("pytest", false)
        }
        if exe == "pytest" || exe == "py.test" { return ("pytest", false) }
        let scriptAt = interpreters.contains(exe) ? scriptIndex(words) : 0
        guard let at = scriptAt else { return nil }
        let script = at == 0 ? first : words[at]
        if at > 0 {
            // Bundlers use this package too, so a worker alone does not say it was Jest; Next.js has its own copy.
            if script.contains("/node_modules/jest-worker/") { return (jestWorker, true) }
            if script.contains("/tinypool/") || script.contains("/vitest/dist/workers/") { return ("vitest", true) }
            if script.contains("/playwright/lib/worker/workerProcessEntry") || script.contains("/playwright/lib/common/process") { return ("playwright", true) }
        }
        let name = base(script)
        if nodeTestRunners.contains(name) { return (name, false) }
        // Playwright's command also opens browsers and reports: only `playwright test` is a run.
        let isPlaywright = name == "playwright" || (name == "cli" && (script.contains("/playwright/") || script.contains("/@playwright/test/")))
        if isPlaywright, words.dropFirst(at + 1).first == "test" { return ("playwright", false) }
        return nil
    }

    static func isLongRunner(_ args: String) -> Bool {
        let words = Set(args.split(separator: " ").map { $0.lowercased() })
        if !words.isDisjoint(with: ["--watch", "watch", "--watchall", "-w", "--follow"]) { return true }
        return ProcessTable.executableName(args) == "tail" && words.contains("-f")
    }

    // MARK: Pass

    private struct Pass {
        let snap: ProcessSnapshot
        let ledger: ActivityLedger
        let transcripts: TranscriptActivityReading
        let settings: RunningSettings
        let context: RunningContext
        let now: Date

        enum Owner { case session(Int32), app(String), orphan, unrelated }

        func run() -> [RunningItem] {
            let procs = snap.processes.filter { $0.value.uid == snap.uid && $0.key > 1 }
            var excluded: Set<Int32> = [1, context.selfPID]
            for p in snap.chain(from: context.selfPID) { excluded.insert(p.pid) }
            // Every process of an agent app or editor (never listed), and those that count as agents.
            let apps = procs.compactMapValues { RunningClassifier.agentApp($0.args) }
            let agentApps = apps.filter { !RunningClassifier.editors.contains($0.value) }

            // a) Sessions: agent CLI processes with no agent CLI above them.
            var sessionAgent: [Int32: String] = [:]
            for (pid, p) in procs where !excluded.contains(pid) && apps[pid] == nil {
                if let agent = RunningClassifier.agentCLI(p.args) { sessionAgent[pid] = agent }
            }
            let sessions = Set(sessionAgent.keys.filter { pid in
                !snap.chain(from: pid).dropFirst().contains { sessionAgent[$0.pid] != nil }
            })

            func owner(of pid: Int32) -> Owner {
                let chain = snap.chain(from: pid)
                for up in chain.dropFirst() {
                    if sessions.contains(up.pid) { return .session(up.pid) }
                    if let app = agentApps[up.pid] { return .app(app) }
                    if apps[up.pid] != nil { return .unrelated }   // an editor's terminal or helper
                }
                guard let p = procs[pid], isOrphan(p) else { return .unrelated }
                return .orphan
            }

            // A transcript belongs to the closest of the sessions that would match it, never to two.
            var matches: [Int32: TranscriptMatch] = [:]
            for pid in sessions where sessionAgent[pid] == "Claude Code" {
                if let p = procs[pid], let cwd = p.cwd, let m = transcripts.match(cwd: cwd, processStart: p.start) { matches[pid] = m }
            }
            var transcriptActivity: [Int32: Date] = [:]
            var transcriptPath: [Int32: String] = [:]
            for (_, group) in Dictionary(grouping: matches, by: { $0.value.path }) {
                let sorted = group.sorted { abs($0.value.delta) < abs($1.value.delta) }
                if sorted.count > 1, abs(sorted[1].value.delta) - abs(sorted[0].value.delta) < 1 { continue }
                transcriptActivity[sorted[0].key] = sorted[0].value.modified
                transcriptPath[sorted[0].key] = sorted[0].value.path
            }

            var items: [RunningItem] = []
            var sessionItems: [Int32: RunningItem] = [:]
            for pid in sessions.sorted() {
                guard let p = procs[pid] else { continue }
                let holder = heldBy(pid, apps: apps)
                var item = sessionItem(p, agent: sessionAgent[pid]!, heldBy: holder, transcript: transcriptActivity[pid])
                item.groupScope = ownsGroup(p, heldBy: holder, apps: apps)
                // The app's main process, the topmost app ancestor (not the per-session `disclaimer` helper).
                if holder != nil { item.heldBySince = snap.chain(from: pid).dropFirst().last { apps[$0.pid] != nil }?.start }
                // SPEC §15.2 a: the agent's own id of the session, for a link that opens it in its app.
                // The transcript first: after /clear the session writes to a new one, not the resumed id.
                item.agentSessionID = transcriptPath[pid].map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                    ?? RunningClassifier.resumeID(p.args)
                item.transcriptMatched = transcriptPath[pid] != nil
                sessionItems[pid] = item
                items.append(item)
            }

            // c) MCP servers: topmost MCP process of each chain.
            var mcpRoots: [Int32] = []
            var mcpTrees = Set<Int32>()
            // What runs a dev server without listening itself (`pnpm dev`), and everything below it.
            var devLauncherTrees = Set<Int32>()
            for (pid, p) in procs where !excluded.contains(pid) && apps[pid] == nil && sessionAgent[pid] == nil {
                let parentIsSession = sessions.contains(p.ppid)
                let runner = RunningClassifier.stdioRunners.contains(p.executableName) || RunningClassifier.isNpx(p.args)
                let stdioChild = parentIsSession && runner && snap.ports(of: pid).isEmpty
                let namedMCP = RunningClassifier.looksLikeMCP(p.args)
                guard namedMCP || stdioChild else { continue }
                if !namedMCP, runsDevServer(p, stopAt: sessions) {
                    for d in subtree(p, stopAt: sessions) { devLauncherTrees.insert(d.pid) }
                    continue
                }
                var aboveIsMCP = false
                for up in snap.chain(from: pid).dropFirst() {
                    if sessionAgent[up.pid] != nil || apps[up.pid] != nil { break }
                    if RunningClassifier.looksLikeMCP(up.args) { aboveIsMCP = true; break }
                }
                if !aboveIsMCP { mcpRoots.append(pid) }
            }
            for pid in mcpRoots {
                for d in subtree(procs[pid]!, stopAt: sessions) { mcpTrees.insert(d.pid) }
            }
            var mcpInfo: [Int32: (key: String, title: String, owner: Owner)] = [:]
            var keyCount: [String: Int] = [:]
            var appCopies: [String: [Int32]] = [:]
            for pid in mcpRoots {
                let o = owner(of: pid)
                if case .unrelated = o { continue }
                let k = RunningClassifier.mcpKey(procs[pid]!.args, cwd: procs[pid]!.cwd)
                mcpInfo[pid] = (k.key, k.title, o)
                keyCount[k.key, default: 0] += 1
                if case .app(let app) = o { appCopies[app + "\u{0}" + k.key, default: []].append(pid) }
            }
            for pid in mcpInfo.keys.sorted() {
                let info = mcpInfo[pid]!
                let p = procs[pid]!
                var item = baseItem(p, group: .mcpServer, title: info.title, stopAt: sessions)
                item.groupKey = info.key
                item.copies = keyCount[info.key] ?? 1
                switch info.owner {
                case .session(let s):
                    let session = sessionItems[s]!
                    item.sessionID = session.id
                    item.agent = session.title
                    item.sessionPlace = session.cwd.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }
                    item.canStop = false
                    // Nothing to do on this row: it goes when its session is stopped (Sessions & tasks).
                    // A session its app holds cannot be stopped here, so its servers do not "stop with" it.
                    if session.safety == .review && session.canStop { item.safety = .keep; item.reason = .followsSession }
                    else { item.safety = .keep; item.reason = .usedByLiveSession }
                case .app(let app):
                    item.agent = app
                    item.safety = .keep
                    item.canStop = false
                    let copies = appCopies[app + "\u{0}" + info.key] ?? [pid]
                    if copies.count > 1 {
                        // SPEC §15.2 c: one row for every copy the app holds, to review, with no stop:
                        // only quitting the app clears them. The row stands on the oldest copy (the
                        // newest is the likeliest to be in use).
                        let ordered = copies.sorted { (procs[$0]!.start, $0) < (procs[$1]!.start, $1) }
                        guard pid == ordered[0] else { continue }
                        let rows = ordered.map { baseItem(procs[$0]!, group: .mcpServer, title: info.title, stopAt: sessions) }
                        item.rssBytes = rows.reduce(0) { $0 + $1.rssBytes }
                        item.cpuTime = rows.reduce(0) { $0 + $1.cpuTime }
                        item.processCount = rows.reduce(0) { $0 + $1.processCount }
                        item.ports = Array(Set(rows.flatMap(\.ports))).sorted()
                        let hours = rows.map(\.cpuLastHour)
                        item.cpuLastHour = hours.contains { $0 == nil } ? nil : hours.reduce(0) { $0 + ($1 ?? 0) }
                        item.copies = ordered.count
                        item.safety = .review
                        item.reason = .extraCopies(app: app, copies: ordered.count)
                        item.hint = L("Quit and reopen \(app) to clear the extra copies")
                    } else {
                        item.reason = .heldByApp(app: app)
                    }
                case .orphan:
                    item.safety = .safe
                    item.reason = .sessionEnded
                case .unrelated:
                    continue
                }
                items.append(item)
            }

            // b) Test runners left behind, found before the dev servers: a test may listen on a port.
            let leftTests = leftTestRunners(procs, excluded: excluded, apps: apps, sessionAgent: sessionAgent, mcpTrees: mcpTrees)
            let testPIDs = Set(leftTests.map(\.process.pid))
            // A test may start an agent: that session and what it runs are its own, not the test run's.
            let sessionPIDs = Set(sessionAgent.keys)
            for t in leftTests {
                // Each process has its own row (a stop reaches one process only), without the rows below it.
                var item = baseItem(t.process, group: .task, title: t.runner, stopAt: testPIDs.subtracting([t.process.pid]).union(sessionPIDs))
                item.safety = .review
                item.reason = .leftTestRunner(runner: t.runner, worker: t.worker, age: max(0, now.timeIntervalSince(t.process.start)))
                items.append(item)
            }
            let testTrees = Set(leftTests.flatMap { subtree($0.process, stopAt: sessionPIDs) }.map(\.pid))

            // d) Dev servers: the topmost listening process of each chain, outside MCP trees.
            let listening = Set(procs.keys.filter { pid in
                !excluded.contains(pid) && apps[pid] == nil && sessionAgent[pid] == nil && !mcpTrees.contains(pid) && !testTrees.contains(pid)
                    && !snap.ports(of: pid).isEmpty
            })
            var devTrees = Set<Int32>()
            for (pid, listener) in procs.sorted(by: { $0.key < $1.key }) where listening.contains(pid) {
                guard let port = snap.ports(of: pid).first, !devTrees.contains(pid),
                      !snap.chain(from: pid).dropFirst().contains(where: { listening.contains($0.pid) }) else { continue }
                var o = owner(of: pid)
                var p = listener
                if case .unrelated = o, let top = orphanedLaunchers(above: listener)?.last, let topProc = procs[top.pid],
                   !excluded.contains(top.pid) {
                    // `npm run dev` left behind: npm (or its shell) is the orphan, its child listens. The
                    // row is the orphan, with the listener in its tree. Only through launchers and command
                    // shells: a tmux or screen server, a process manager or a login shell is never the row.
                    o = .orphan
                    p = topProc
                }
                if case .orphan = o, devTrees.contains(p.pid) { continue }
                var item = baseItem(p, group: .devServer, title: devTitle(p), stopAt: sessions)
                let cwd = listener.cwd ?? p.cwd
                let gone = cwd.map { !context.folderExists($0) } ?? false
                switch o {
                case .session(let s):
                    let session = sessionItems[s]!
                    item.sessionID = session.id
                    item.agent = session.title
                    if gone { item.safety = .safe; item.reason = .folderGone(port: port) }
                    else if session.safety == .review {
                        item.safety = .review
                        item.reason = .leftRunning(agent: session.title, port: port, age: now.timeIntervalSince(p.start))
                    } else { item.safety = .keep; item.reason = .usedByLiveSession }
                case .app(let app):
                    item.agent = app
                    if gone { item.safety = .safe; item.reason = .folderGone(port: port) }
                    else { item.safety = .keep; item.reason = .heldByApp(app: app) }
                case .orphan:
                    guard let cwd, inAgentFolder(cwd) else { continue }
                    if gone { item.safety = .safe; item.reason = .folderGone(port: port) }
                    else { item.safety = .review; item.reason = .leftRunning(agent: nil, port: port, age: now.timeIntervalSince(p.start)) }
                case .unrelated:
                    continue
                }
                for d in subtree(p, stopAt: sessions) { devTrees.insert(d.pid) }
                items.append(item)
            }

            // b) Stuck tasks under sessions.
            for s in sessions.sorted() {
                let session = sessionItems[s]!
                for d in snap.descendants(of: s).sorted(by: { $0.pid < $1.pid })
                where !mcpTrees.contains(d.pid) && !devTrees.contains(d.pid) && !devLauncherTrees.contains(d.pid) && !excluded.contains(d.pid) && apps[d.pid] == nil {
                    guard let reason = taskReason(d) else { continue }
                    var item = baseItem(d, group: .task, title: d.executableName)
                    item.sessionID = session.id
                    item.agent = session.title
                    item.safety = .review
                    item.reason = reason
                    items.append(item)
                }
            }

            // b) Spinning orphans (SPEC §15.1): a command-line tool left running after its parent exited.
            for (pid, p) in procs.sorted(by: { $0.key < $1.key })
            where !excluded.contains(pid) && apps[pid] == nil && sessionAgent[pid] == nil
                && !mcpTrees.contains(pid) && !devTrees.contains(pid) && !testTrees.contains(pid) {
                guard let (spin, place) = spinningOrphan(p) else { continue }
                var item = baseItem(p, group: .task, title: p.executableName)
                item.safety = .review
                item.reason = .spinningOrphan(duration: spin, place: place, viaShell: !isOrphan(p))
                if !isOrphan(p) { item.hint = L("Started through a shell that is still waiting for it") }
                // The Executor never stops a shell: do not offer a stop it would refuse.
                if RunningClassifier.shells.contains(p.executableName) {
                    item.canStop = false
                    item.hint = L("A shell is never stopped from here")
                }
                items.append(item)
            }

            // f) Sleep blockers held by agents and their children, or by a simulator.
            var seenBlockers = Set<String>()
            for a in snap.sleepAssertions where SleepAssertion.preventsSleep.contains(a.type) {
                guard let p = procs[a.ownerPID] ?? procs[a.pid] else { continue }
                let chain = snap.chain(from: p.pid)
                var ownerName: String?
                if chain.contains(where: { $0.executableName == "launchd_sim" || $0.args.contains("/Simulator.app/") }) {
                    ownerName = "Simulator"
                } else if let s = chain.first(where: { sessions.contains($0.pid) }) {
                    ownerName = sessionAgent[s.pid]
                } else if let app = chain.lazy.compactMap({ agentApps[$0.pid] }).first {
                    ownerName = app
                }
                guard let name = ownerName, seenBlockers.insert("\(p.pid)").inserted else { continue }
                var item = baseItem(p, group: .sleepBlocker, title: name)
                // The same process may also have a row of its own: the id must differ.
                item.id = "sleep:" + item.id
                item.duration = snap.sleepAssertions.filter { $0.ownerPID == p.pid && SleepAssertion.preventsSleep.contains($0.type) }
                    .compactMap(\.age).max()
                item.agent = name
                item.safety = .keep
                item.canStop = false
                item.reason = .keepsAwake(owner: name, duration: item.duration)
                item.hint = name == "Simulator" ? L("Shut down the simulator to release it") : L("Quit \(name) to release it")
                items.append(item)
            }
            return items
        }

        // MARK: Rows

        /// The process and its descendants, without the subtree of any process in `stopAt` (a session
        /// started below an MCP server is not part of that server).
        func subtree(_ p: RunningProcess, stopAt: Set<Int32> = []) -> [RunningProcess] {
            var out = [p]
            var queue = snap.children[p.pid] ?? []
            var seen: Set<Int32> = [p.pid]
            while !queue.isEmpty {
                let next = queue.removeFirst()
                guard seen.insert(next).inserted, !stopAt.contains(next), let child = snap.processes[next] else { continue }
                out.append(child)
                queue.append(contentsOf: snap.children[next] ?? [])
            }
            return out
        }

        /// `pnpm dev` does not listen itself, the server it starts does (SPEC §15.2 c).
        func runsDevServer(_ p: RunningProcess, stopAt sessions: Set<Int32>) -> Bool {
            RunningClassifier.startsDevServer(p.args)
                && subtree(p, stopAt: sessions).dropFirst().contains { !snap.ports(of: $0.pid).isEmpty }
        }

        func baseItem(_ p: RunningProcess, group: RunningGroup, title: String, stopAt: Set<Int32> = []) -> RunningItem {
            let tree = subtree(p, stopAt: stopAt)
            let inGroup = tree.filter { $0.pgid == p.pgid }
            let reach = StopReach(own: StopReach.Part(count: 1, rssBytes: p.rssBytes, ports: snap.ports(of: p.pid).sorted()),
                                  group: StopReach.Part(count: inGroup.count, rssBytes: inGroup.reduce(0) { $0 + $1.rssBytes },
                                                        ports: Array(Set(inGroup.flatMap { snap.ports(of: $0.pid) })).sorted()),
                                  outsideGroup: tree.filter { $0.pgid != p.pgid }.map(\.executableName))
            let hour = tree.map { ledger.cpuLastHour($0, now: now) }
            var item = RunningItem(id: RunningItem.id(p.identity), group: group, safety: .review, reason: .sessionEnded,
                               identity: p.identity, pgid: p.pgid, title: title, command: p.maskedArgs, cwd: p.cwd,
                               ports: Array(Set(tree.flatMap { snap.ports(of: $0.pid) })).sorted(),
                               rssBytes: tree.reduce(0) { $0 + $1.rssBytes }, cpuTime: tree.reduce(0) { $0 + $1.cpuTime },
                               processCount: tree.count, agent: nil, heldBy: nil, sessionID: nil, groupKey: nil,
                               copies: 1, canStop: true, hint: nil)
            item.reach = reach
            // Members that just appeared count as nothing yet; the row is unknown only when its own
            // process is.
            item.cpuLastHour = hour.first.flatMap { $0 }.map { _ in hour.reduce(0) { $0 + ($1 ?? 0) } }
            return item
        }

        /// The app or editor that started the session itself; nil when a shell (a terminal, an editor's
        /// built-in terminal) is in between, or when there is no app.
        func heldBy(_ pid: Int32, apps: [Int32: String]) -> String? {
            for up in snap.chain(from: pid).dropFirst() {
                if let app = apps[up.pid] { return app }
                if RunningClassifier.shells.contains(up.executableName) { return nil }
            }
            return nil
        }

        /// SPEC §4 invariant 17: the session has its own process group, never shared with the app or
        /// the shell above it. A terminal session's group is led by the agent CLI itself; an app's may be
        /// led by the helper it starts for that session only (`disclaimer --pgroup`).
        func ownsGroup(_ p: RunningProcess, heldBy app: String?, apps: [Int32: String]) -> Bool {
            let sharing = snap.chain(from: p.pid).dropFirst().filter { $0.pgid == p.pgid }
            if app == nil { return p.pgid == p.pid && sharing.isEmpty }
            guard sharing.allSatisfy({ apps[$0.pid] != nil && $0.executableName == "disclaimer" }) else { return false }
            return p.pgid == p.pid || sharing.contains { $0.pid == p.pgid }
        }

        func sessionItem(_ p: RunningProcess, agent: String, heldBy app: String?, transcript: Date?) -> RunningItem {
            var item = baseItem(p, group: .session, title: agent)
            item.agent = agent
            item.heldBy = app
            item.canStop = app == nil
            // Quitting the app does not end them: it opens its sessions again. Only the app closes one.
            if let app { item.hint = L("Close it in \(app) to end it") }
            let idle = TimeInterval(settings.idleHours) * 3600
            let children = item.processCount - 1

            var last = ledger.entry(p.identity)?.lastProgress
            if let t = transcript { last = max(last ?? t, t) }
            if let last {
                let ago = max(0, now.timeIntervalSince(last))
                if ago < idle { item.safety = .keep; item.reason = .activeRecently(ago: ago) }
                else { item.safety = .review; item.reason = .noActivity(duration: ago, rssBytes: item.rssBytes, children: children) }
                return item
            }
            if let quiet = ledger.quietSince(p.identity, now: now), now.timeIntervalSince(quiet) >= idle {
                item.safety = .review
                item.reason = .noActivity(duration: now.timeIntervalSince(quiet), rssBytes: item.rssBytes, children: children)
                return item
            }
            let age = max(0, now.timeIntervalSince(p.start))
            if age < idle { item.safety = .keep; item.reason = .startedRecently(age: age) }
            else { item.safety = .review; item.reason = .activityUnknown(age: age) }
            return item
        }

        func taskReason(_ d: RunningProcess) -> RunningReason? {
            let exe = d.executableName
            if RunningClassifier.waitingCommands.contains(exe) || d.stat.hasPrefix("T") {
                return .waitingForInput(command: exe)
            }
            // ssh, sudo, gpg… also run briefly without asking anything: only after a quiet minute.
            if RunningClassifier.promptCommands.contains(exe) {
                guard let quiet = ledger.quietSince(d.identity, now: now), now.timeIntervalSince(quiet) >= 60 else { return nil }
                return .waitingForInput(command: exe)
            }
            // Only leaves: a shell or npm waiting for its child is not stuck itself.
            guard (snap.children[d.pid] ?? []).isEmpty else { return nil }
            if let spin = ledger.cpuShare(d, now: now), spin.share >= ActivityLedger.spinShare {
                return .spinning(duration: spin.over)
            }
            guard let quiet = ledger.quietSince(d.identity, now: now) else { return nil }
            let quietFor = now.timeIntervalSince(quiet)
            if RunningClassifier.isNpx(d.args), quietFor >= 60 { return .waitingForInput(command: "npx") }
            if quietFor >= TimeInterval(settings.stuckMinutes) * 60, !RunningClassifier.isLongRunner(d.args) {
                return .noProgress(duration: quietFor)
            }
            return nil
        }

        /// SPEC §15.1 "Test runner left behind": the workers of a run that has ended, and a run whose
        /// parent exited, with its workers. CPU use does not matter: on a busy Mac a stuck worker gets
        /// little of it while its memory grows.
        func leftTestRunners(_ procs: [Int32: RunningProcess], excluded: Set<Int32>, apps: [Int32: String],
                             sessionAgent: [Int32: String], mcpTrees: Set<Int32>)
            -> [(process: RunningProcess, runner: String, worker: Bool)] {
            func eligible(_ p: RunningProcess) -> Bool {
                p.uid == snap.uid && p.tty == nil && !excluded.contains(p.pid) && apps[p.pid] == nil
                    && sessionAgent[p.pid] == nil && !mcpTrees.contains(p.pid)
            }
            func inAgentPlace(_ p: RunningProcess) -> Bool { p.cwd.map { isTemporary($0) || inAgentFolder($0) } ?? false }
            var out: [(process: RunningProcess, runner: String, worker: Bool)] = []
            var seen = Set<Int32>()
            for (pid, p) in procs.sorted(by: { $0.key < $1.key }) {
                guard eligible(p), inAgentPlace(p), let t = RunningClassifier.testRunner(p.args) else { continue }
                let age = now.timeIntervalSince(p.start)
                if t.worker {
                    if isOrphan(p), age >= RunningClassifier.leftWorkerAge, seen.insert(pid).inserted { out.append((p, t.name, true)) }
                    continue
                }
                guard age >= RunningClassifier.leftRunAge, isOrphan(p) || orphanedLaunchers(above: p) != nil,
                      seen.insert(pid).inserted else { continue }
                out.append((p, t.name, false))
                for d in snap.descendants(of: pid, stopAt: Set(sessionAgent.keys)) where eligible(d) {
                    guard let w = RunningClassifier.testRunner(d.args), w.worker, seen.insert(d.pid).inserted else { continue }
                    out.append((d, w.name == RunningClassifier.jestWorker ? t.name : w.name, false))
                }
            }
            return out
        }

        /// Every condition of SPEC §15.1 "Spinning orphan", or nil.
        func spinningOrphan(_ p: RunningProcess) -> (TimeInterval, OrphanPlace)? {
            guard p.uid == snap.uid, p.tty == nil else { return nil }
            // Its own parent exited, or the shell it was started through (`sh -c "ffmpeg … && …"`) is
            // all that is left above it.
            let shells: [RunningProcess]
            if isOrphan(p) { shells = [] }
            else if let above = orphanedShells(above: p) { shells = above }
            else { return nil }
            func words(_ q: RunningProcess) -> [String] {
                let words = RunningClassifier.commandWords(q.args)
                return [q.cwd ?? "", words.first ?? ""] + words.dropFirst().map { word -> String in
                    // --flag=/path → /path
                    if word.hasPrefix("-"), let eq = word.firstIndex(of: "=") { return String(word[word.index(after: eq)...]) }
                    return word
                }
            }
            let paths = ([p] + shells).flatMap(words)
            let place: OrphanPlace
            if paths.contains(where: isTemporary) { place = .temporaryFolder }
            else if paths.contains(where: { $0.hasPrefix("/") && inAgentFolder($0) }) { place = .projectFolder }
            else { return nil }
            guard let spin = ledger.cpuShare(p, now: now, window: ActivityLedger.orphanSpinWindow, lifetime: false),
                  spin.share >= ActivityLedger.spinShare else { return nil }
            return (spin.over, place)
        }

        /// The processes between a listener and launchd, when every one of them is a package runner
        /// (`npm`, `pnpm`, `node`…) or a shell that runs a command, of the current user with no terminal, and
        /// the topmost is an orphan (SPEC §15.1); nil otherwise. A terminal multiplexer (tmux, screen), a
        /// process manager (pm2) or an interactive or login shell stops it: the user started those.
        func orphanedLaunchers(above p: RunningProcess) -> [RunningProcess]? {
            var out: [RunningProcess] = []
            var cur = snap.processes[p.ppid]
            while let q = cur, out.count < 6 {
                guard q.uid == snap.uid, q.tty == nil else { return nil }
                let name = q.executableName
                let commandShell = RunningClassifier.shells.contains(name) && !name.hasPrefix("-") && RunningClassifier.runsCommand(q.args)
                // A reloader runs the same command as its child (`python manage.py runserver`, `flask run`).
                let reloader = RunningClassifier.commandWords(q.args) == RunningClassifier.commandWords(p.args)
                guard commandShell || reloader || RunningClassifier.isDevRunner(q.args) else { return nil }
                out.append(q)
                if isOrphan(q) { return out }
                cur = snap.processes[q.ppid]
            }
            return nil
        }

        /// The shells between `p` and launchd, when every one of them is a shell of the current user with
        /// no terminal and the topmost is an orphan (SPEC §15.1); nil otherwise.
        func orphanedShells(above p: RunningProcess) -> [RunningProcess]? {
            var out: [RunningProcess] = []
            var cur = snap.processes[p.ppid]
            while let q = cur, out.count < 4 {
                // Only a shell that runs a command (`sh -c …`, as agents start them), never an interactive
                // or login shell (`-zsh`, `zsh -i`): those were started by the user.
                guard q.uid == snap.uid, q.tty == nil, RunningClassifier.shells.contains(q.executableName),
                      !q.executableName.hasPrefix("-"), RunningClassifier.runsCommand(q.args) else { return nil }
                out.append(q)
                if isOrphan(q) { return out }
                cur = snap.processes[q.ppid]
            }
            return nil
        }

        /// SPEC §15.1 "Orphan": its own parent is launchd, and it is not a launchd job, an app or
        /// bundle helper, or a system program (all of which have ppid 1 too).
        func isOrphan(_ p: RunningProcess) -> Bool {
            guard p.ppid == 1, !snap.launchdJobPIDs.contains(p.pid), !RunningClassifier.isBundledCommand(p.args) else { return false }
            return !RunningClassifier.systemPrefixes.contains { p.args.hasPrefix($0) }
        }

        func isTemporary(_ path: String) -> Bool {
            guard path.hasPrefix("/") else { return false }
            if path == "/tmp" || path.hasPrefix("/tmp/") || path == "/private/tmp" || path.hasPrefix("/private/tmp/") { return true }
            // /private/var/folders/<a>/<b>/T/… (and /var/folders/… without /private)
            let parts = path.split(separator: "/").map(String.init)
            let start = parts.first == "private" ? 1 : 0
            if parts.count > start + 4, parts[start] == "var", parts[start + 1] == "folders", parts[start + 4] == "T" { return true }
            return context.temporaryFolders.contains { t in
                let root = t.hasSuffix("/") ? String(t.dropLast()) : t
                return !root.isEmpty && (path == root || path.hasPrefix(root + "/"))
            }
        }

        /// From the masked command, skipping `VAR=value` words, so a title never shows a secret.
        func devTitle(_ p: RunningProcess) -> String {
            let words = RunningClassifier.commandWords(p.maskedArgs).filter { !$0.contains("=") || $0.hasPrefix("/") }
            return RunningClassifier.packageWord(words).map(RunningClassifier.displayName) ?? p.executableName
        }

        func inAgentFolder(_ cwd: String) -> Bool {
            if cwd.hasPrefix("/private/tmp/claude-") || cwd.hasPrefix("/tmp/claude-") { return true }
            return context.agentFolders.contains { f in
                let root = f.hasSuffix("/") ? String(f.dropLast()) : f
                return cwd == root || cwd.hasPrefix(root + "/")
            }
        }
    }
}

// MARK: - Formatting (English; the UI localizes in its own layer)

enum RunningFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 3600 { return "\(max(1, Int(s / 60))) min" }
        if s < 48 * 3600 { return "\(Int(s / 3600)) h" }
        return "\(Int(s / 86_400)) d"
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .memory)
    }
}
