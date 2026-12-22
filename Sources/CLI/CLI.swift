import Foundation

/// Runs the `agent-sweeper` command and exits, before any window can open.
struct CLI {
    /// First argument the wrapper script passes. A normal launch of the app never has it.
    static let marker = "--cli"

    var environment: AppEnvironment
    var settings: AppSettings
    /// False when the binary cannot tell which app it belongs to.
    var hasBundle: Bool
    var version: String
    var runner: CommandRunning = ProcessRunner()
    var runningApps: RunningAppsChecking = SystemRunningApps()
    /// Nobody is watching: stop measuring before the caller gives up.
    var timeLimit: TimeInterval?
    /// Someone is watching a terminal: say what is going on.
    var showsProgress = false
    var out: (String) -> Void
    var err: (String) -> Void

    /// What the user typed, or nil when the app was started normally.
    static func arguments(_ all: [String]) -> [String]? {
        all.count > 1 && all[1] == marker ? Array(all.dropFirst(2)) : nil
    }

    static func main(_ args: [String]) -> Int32 {
        // The command's output is a contract: always English, whatever the app's language.
        L10n.override = .en
        let cli = CLI(environment: .current, settings: AppSettings(), hasBundle: Bundle.main.bundleIdentifier != nil,
                      version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                      timeLimit: isatty(STDOUT_FILENO) == 1 ? nil : CLIScanner.timeLimit,
                      showsProgress: isatty(STDERR_FILENO) == 1,
                      out: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
                      err: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
        return cli.run(args)
    }

    func run(_ args: [String]) -> Int32 {
        do {
            // Without its bundle the app would read the wrong settings and take a dev build for the real one.
            guard hasBundle else {
                throw CLIError(exit: .failed, code: "no_bundle",
                               message: "cannot find the Agent Sweeper app; run the agent-sweeper command inside it, or a link to it")
            }
            switch try CLIParser.parse(args) {
            case .help: out(CLIText.help)
            case .version: out("agent-sweeper \(version)\(environment.isDev ? " (dev build)" : "")")
            case .scan(let o): try scan(o)
            case .history(let o): try history(o)
            }
            return CLIExit.ok.rawValue
        } catch let e as CLIError {
            if CLIParser.wantsJSON(args), let s = try? Self.json(CLIErrorOutput(error: .init(code: e.code, message: e.message))) {
                out(s)
            } else {
                err("agent-sweeper: \(CLIText.clean(e.message))")
                if e.exit == .usage { err("Run: agent-sweeper help") }
            }
            return e.exit.rawValue
        } catch {
            err("agent-sweeper: \(error.localizedDescription)")
            return CLIExit.failed.rawValue
        }
    }

    // MARK: Commands

    /// The categories to read: those named, all of them on in Settings, or every agent category that is on.
    func categories(_ named: [Category]) throws -> [Category] {
        let enabled = settings.enabledCategories
        if let off = named.first(where: { !enabled.contains($0) }) {
            throw CLIError(exit: .notAllowed, code: "category_off",
                           message: "\(CLIParser.name(off)) is turned off in Agent Sweeper's settings")
        }
        return Category.diskCategories.filter { named.isEmpty ? enabled.contains($0) && !$0.isUserFiles : named.contains($0) }
    }

    private func scan(_ o: CLICommand.Scan) throws {
        let deadline = timeLimit.map { Date().addingTimeInterval($0) }
        let cats = try categories(o.categories)
        let folders = settings.projectFolders.map(\.path).filter(FS.isDirectory)
        var ctx = ScanContext(home: environment.home, projectFolders: folders, idleDays: settings.worktreeIdleDays,
                              staleDays: settings.staleDays, runner: runner, runningApps: runningApps,
                              files: settings.userFileOptions)
        ctx.mergedIdleDays = settings.worktreeMergedIdleDays
        var engine = ScanEngine(categories: Set(cats))
        engine.measureSizes = o.sizes
        engine.sizeQoS = .utility
        // Its own file: the app rewrites `walks.json` while it runs.
        engine.walks = WalkCache(fileURL: environment.dataDirectory.appendingPathComponent("cli-walks.json"))
        if showsProgress { err(o.sizes ? "Scanning and measuring folders. The first time can take a few minutes…" : "Scanning…") }
        var result = CLIScanner.collect(ctx, engine: engine, deadline: deadline)
        if cats.contains(.worktrees), folders.isEmpty, result.problems[.worktrees] == nil {
            result.problems[.worktrees] = "No project folder is set. Choose one in Agent Sweeper's settings."
        }
        let output = CLIScanOutput(result, categories: cats, all: o.all, now: ctx.now, devBuild: environment.isDev)
        out(o.json ? try Self.json(output) : CLIText.scan(output, home: environment.home))
    }

    private func history(_ o: CLICommand.History) throws {
        let output = CLIHistoryOutput(environment.historyStore.load(), everything: o.all)
        out(o.json ? try Self.json(output) : CLIText.history(output))
    }

    static func json<T: Encodable>(_ value: T) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return String(decoding: try e.encode(value), as: UTF8.self)
    }
}
