import Foundation

// MARK: - Who is using a running simulator (read-only)
//
// CoreSimulator does not record who created or booted a device. What can be seen is the process
// table: a booted device has a `launchd_sim` whose arguments hold the device folder (and so the
// UDID); apps running on it are children of that `launchd_sim`; and tools that talk to it (Claude's
// simulator panel, `xcodebuild test`, Appium…) usually run `simctl … <udid>` or pass the UDID on
// their own command line. This file reads `ps` once per scan and turns it into that picture.

/// One tool that holds a running simulator (has its UDID on a command line outside the simulator).
struct SimulatorClient: Codable, Hashable {
    /// Display name: "Claude", "xcodebuild test (Claude Code)", or the process name when unknown.
    var name: String
    /// True when the name comes from the known-tool list.
    var recognized: Bool
    /// pids of the processes that carry the UDID (for the confirm sheet and `--scan-json`).
    var pids: [Int32]
}

/// One app running inside a simulator.
struct SimulatorRunningApp: Codable, Hashable {
    var name: String
    var bundleID: String?
    /// Root of the repo whose bundle id matches (same rule as installed apps, SPEC §5.2).
    var repoPath: String? = nil
}

/// What the scan read about a simulator: its live state, runtime and installed apps. Never used to
/// decide safety (SPEC §5.2: Booted is always `keep`); it is shown to the user and gates the Shut down
/// and Erase confirmations.
struct SimulatorUsage: Codable, Hashable {
    var booted: Bool
    /// simctl's `state` ("Shutdown", "Booted", "Booting", "Shutting Down"…); nil when not read.
    var state: String? = nil
    var clients: [SimulatorClient] = []
    var apps: [SimulatorRunningApp] = []
    /// The runtime, as people read it ("iOS 26.1"); nil when not read (sample data).
    var runtime: String? = nil
    /// simctl's `isAvailable` (false: the runtime is missing or not mounted); nil when not read.
    var isAvailable: Bool? = nil
    /// Names of the apps installed in it (test runners left out); nil when not read.
    var installed: [String]? = nil

    /// Running, and no tool holds it: the case worth shutting down.
    var isUnheld: Bool { booted && clients.isEmpty }
}

// MARK: - Process table

struct ProcessEntry: Equatable {
    var pid: Int32
    var ppid: Int32
    var args: String
}

struct ProcessTable {
    let entries: [Int32: ProcessEntry]

    init(_ list: [ProcessEntry]) {
        var m: [Int32: ProcessEntry] = [:]
        for e in list { m[e.pid] = e }
        entries = m
    }

    /// `ps -axww -o pid=,ppid=,args=` (or `ps -axo …`): "  pid  ppid args…" per line.
    static func parse(_ text: String) -> ProcessTable {
        var out: [ProcessEntry] = []
        for raw in text.split(separator: "\n") {
            let line = raw.drop(while: { $0 == " " || $0 == "\t" })
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            let args = parts.count > 2 ? String(parts[2]).trimmingCharacters(in: .whitespaces) : ""
            out.append(ProcessEntry(pid: pid, ppid: ppid, args: args))
        }
        return ProcessTable(out)
    }

    /// Reads the live table through the runner (tests pass a fake). Empty on failure.
    static func read(runner: CommandRunning) -> ProcessTable {
        let r = runner.run("/bin/ps", ["-axww", "-o", "pid=,ppid=,args="], environment: ProcessInfo.processInfo.environment)
        return r.code == 0 ? parse(r.out) : ProcessTable([])
    }

    /// The process and its ancestors, nearest first (stops at pid 1, a missing parent or a loop).
    func chain(from pid: Int32) -> [ProcessEntry] {
        var out: [ProcessEntry] = []
        var seen = Set<Int32>()
        var cur = entries[pid]
        while let e = cur, !seen.contains(e.pid) {
            out.append(e)
            seen.insert(e.pid)
            if e.ppid <= 1 { break }
            cur = entries[e.ppid]
        }
        return out
    }

    func isDescendant(_ pid: Int32, of roots: Set<Int32>) -> Bool {
        chain(from: pid).contains { roots.contains($0.pid) }
    }

    // MARK: Simulators

    /// `launchd_sim …/Devices/<UDID>/data/var/run/launchd_bootstrap.plist` → UDID → pid.
    func launchdSims() -> [String: Int32] {
        var m: [String: Int32] = [:]
        for e in entries.values where Self.executableName(e.args) == "launchd_sim" {
            if let udid = Self.deviceUDID(in: e.args) { m[udid] = e.pid }
        }
        return m
    }

    /// Usage of the simulator `udid` (upper-case UUID). `booted` comes from simctl, not from here.
    func usage(udid: String, booted: Bool, appInfo: (String) -> SimulatorRunningApp? = { _ in nil }) -> SimulatorUsage {
        guard booted else { return SimulatorUsage(booted: false) }
        let key = udid.uppercased()
        let sims = launchdSims()
        let allRoots = Set(sims.values)
        var clients: [String: SimulatorClient] = [:]
        var order: [String] = []
        // The simulator itself and everything it runs are not clients.
        let carriers = entries.values.filter {
            $0.args.uppercased().contains(key) && !allRoots.contains($0.pid) && !isDescendant($0.pid, of: allRoots)
        }
        // A wrapper (`zsh -c "xcodebuild … id=<udid>"`, `disclaimer -- xcrun simctl …`) whose child also
        // carries the UDID is named through that child, which is more specific.
        let carrierPIDs = Set(carriers.map(\.pid))
        let wrappers = Set(carriers.flatMap { chain(from: $0.pid).dropFirst().map(\.pid) }).intersection(carrierPIDs)
        for e in carriers.sorted(by: { $0.pid < $1.pid }) where !wrappers.contains(e.pid) {
            let id = ToolRecognizer.identify(chain(from: e.pid))
            if clients[id.name] == nil { order.append(id.name); clients[id.name] = SimulatorClient(name: id.name, recognized: id.recognized, pids: []) }
            clients[id.name]!.pids.append(e.pid)
        }

        var apps: [SimulatorRunningApp] = []
        if let root = sims[key] {
            var seen = Set<String>()
            for e in entries.values.sorted(by: { $0.pid < $1.pid }) where e.pid != root && isDescendant(e.pid, of: [root]) {
                guard let appPath = Self.appBundlePath(e.args) else { continue }
                let info = appInfo(appPath) ?? SimulatorRunningApp(name: Self.appName(appPath), bundleID: nil)
                if let id = info.bundleID, id.hasPrefix("com.apple.") { continue }
                let k = info.bundleID ?? info.name
                if seen.insert(k).inserted { apps.append(info) }
            }
        }
        return SimulatorUsage(booted: true, clients: order.map { clients[$0]! }, apps: apps)
    }

    // MARK: Parsing helpers

    /// Basename of the executable. The path may contain spaces (`/Applications/Visual Studio Code.app/…`),
    /// so an argument list that holds `.app/Contents/MacOS/` is cut there.
    /// python.org and Homebrew run `python3` from a bundle inside the framework
    /// (`…/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python`): a command-line
    /// interpreter, not an app. Not a Python inside another bundle (an app's own embedded Python),
    /// and not IDLE, the user's own editor.
    static func isPythonInterpreter(_ args: String) -> Bool {
        let head = args.range(of: " -").map { String(args[..<$0.lowerBound]) } ?? args
        let path = head.split(separator: " ").first.map(String.init) ?? head
        guard let r = path.range(of: "/Python\\.framework/Versions/[^/]+/Resources/Python\\.app/Contents/MacOS/Python[0-9.]*$",
                                 options: .regularExpression) else { return false }
        let before = path[..<r.lowerBound]
        if before.contains(".app/") || before.contains(".appex/") || before.contains(".framework/") { return false }
        return !args.contains("idlelib")
    }

    static func executableName(_ args: String) -> String {
        if isPythonInterpreter(args) { return "python3" }
        // Only a bundle path of the command itself: in `…/disclaimer --pgroup -- …/claude.app/Contents/MacOS/claude`
        // the bundle comes after an option, in the arguments (`Code - Insiders.app` is not an option).
        if let r = args.range(of: ".app/Contents/MacOS/"), args[..<r.lowerBound].range(of: " -[^ ]", options: .regularExpression) == nil {
            let rest = args[r.upperBound...]
            return String(rest.split(separator: " ").first ?? "")
        }
        let first = args.split(separator: " ").first.map(String.init) ?? ""
        return (first as NSString).lastPathComponent
    }

    static let uuidPattern = try! NSRegularExpression(
        pattern: "/Devices/([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})(/|$| )")

    static func deviceUDID(in args: String) -> String? {
        let ns = args as NSString
        guard let m = uuidPattern.firstMatch(in: args, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1)).uppercased()
    }

    /// `…/data/Containers/Bundle/Application/<id>/X.app/X` → `…/X.app`. Extensions
    /// (`X.app/PlugIns/W.appex/W`) are not the app running, so they return nil.
    static func appBundlePath(_ args: String) -> String? {
        guard let r = args.range(of: "/Containers/Bundle/Application/") else { return nil }
        guard let appEnd = args.range(of: ".app/", range: r.upperBound..<args.endIndex) else { return nil }
        let rest = args[appEnd.upperBound...]
        if rest.hasPrefix("PlugIns/") || rest.hasPrefix("Extensions/") || rest.hasPrefix("Frameworks/") { return nil }
        let start = args[..<r.lowerBound].lastIndex(of: " ").map { args.index(after: $0) } ?? args.startIndex
        return String(args[start..<args.index(appEnd.upperBound, offsetBy: -1)])
    }

    static func appName(_ appPath: String) -> String {
        let n = (appPath as NSString).lastPathComponent
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }
}

// MARK: - Known tools

enum ToolRecognizer {
    struct Identity: Equatable { var name: String; var recognized: Bool }

    enum Kind { case agent, tool }

    /// Name and kind of a known tool for one process, or nil.
    static func match(_ args: String) -> (String, Kind)? {
        let exe = ProcessTable.executableName(args)
        let lower = args.lowercased()
        let words = args.split(separator: " ").prefix(4).map { ($0 as NSString).lastPathComponent.lowercased() }
        func word(_ names: String...) -> Bool { words.contains { names.contains($0) } }

        if args.contains("/Claude.app/") { return ("Claude", .agent) }
        if args.contains("/Codex.app/") { return ("Codex", .agent) }
        if args.contains("/Cursor.app/") { return ("Cursor", .agent) }
        if args.contains("/Windsurf.app/") { return ("Windsurf", .agent) }
        if args.contains("/Visual Studio Code.app/") || args.contains("/Visual Studio Code - Insiders.app/") { return ("VS Code", .agent) }
        if args.contains("/Xcode.app/Contents/MacOS/Xcode") || args.contains("/Xcode-beta.app/Contents/MacOS/Xcode") { return ("Xcode", .tool) }
        if args.contains("/Simulator.app/Contents/MacOS/Simulator") { return ("Simulator", .tool) }
        if exe == "xcodebuild" {
            let tokens = Set(args.split(separator: " ").map(String.init))
            if !tokens.isDisjoint(with: ["test", "test-without-building"]) { return ("xcodebuild test", .tool) }
            if tokens.contains("build") || tokens.contains("build-for-testing") { return ("xcodebuild build", .tool) }
            return ("xcodebuild", .tool)
        }
        if word("claude") || lower.contains("@anthropic-ai/claude-code") || lower.contains("/claude-code/cli") { return ("Claude Code", .agent) }
        if word("codex") || lower.contains("@openai/codex") { return ("Codex", .agent) }
        if lower.contains("webdriveragent") { return ("WebDriverAgent", .tool) }
        if word("appium") || lower.contains("/appium/") { return ("Appium", .tool) }
        if word("maestro") || lower.contains("/maestro/") { return ("Maestro", .tool) }
        if word("detox") || lower.contains("/detox/") { return ("Detox", .tool) }
        if word("expo") || lower.contains("@expo/cli") { return ("Expo", .tool) }
        if word("flutter", "flutter_tools.snapshot") || lower.contains("/flutter_tools") { return ("Flutter", .tool) }
        if word("fastlane") || lower.contains("/fastlane/") { return ("fastlane", .tool) }
        return nil
    }

    /// Plumbing between the tool and the simulator: skipped when naming an unknown client.
    static let plumbing: Set<String> = ["simctl", "xcrun", "disclaimer", "sh", "zsh", "bash", "fish", "env", "login",
                                        "node", "python", "python3", "ruby", "java", "launchd", "timeout", "nohup"]

    /// Names the tool behind a process from its ancestor chain (nearest first). A build/test tool
    /// started by an agent reads "xcodebuild test (Claude Code)".
    static func identify(_ chain: [ProcessEntry]) -> Identity {
        for (i, e) in chain.enumerated() {
            guard let (name, kind) = match(e.args) else { continue }
            if kind == .tool, name != "Simulator" {
                for up in chain.dropFirst(i + 1) {
                    if let (agent, k) = match(up.args), k == .agent { return Identity(name: "\(name) (\(agent))", recognized: true) }
                }
            }
            return Identity(name: name, recognized: true)
        }
        let names = chain.map { ProcessTable.executableName($0.args) }.filter { !$0.isEmpty }
        let name = names.first { !plumbing.contains($0.lowercased()) } ?? names.first ?? "?"
        return Identity(name: name, recognized: false)
    }
}
