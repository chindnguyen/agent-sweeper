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
    var fileOps: FileOperating = SystemFileOps()
    var inUse: InUseChecking = ProcessInUseChecker()
    /// `SKILL.md` from the app: how a coding agent should use this command.
    var skill: () -> String? = { Bundle.main.url(forResource: "SKILL", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
    /// Where the command runs.
    var directory = FileManager.default.currentDirectoryPath
    /// Asks in a terminal and returns the answer; nil = nobody to ask, so `clean` only lists.
    var ask: ((String) -> String?)?
    /// Stop between two items on Ctrl-C or SIGTERM (not in tests).
    var handlesSignals = false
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
        // The command's output is a contract: English, whatever the app's language. Only the reasons in the
        // history stay as they were written, in the language of the app at that time.
        L10n.override = .en
        let cli = CLI(environment: .current, settings: AppSettings(), hasBundle: Bundle.main.bundleIdentifier != nil,
                      version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                      ask: isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 ? Self.askInTerminal : nil, handlesSignals: true,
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
            var code = CLIExit.ok
            switch try CLIParser.parse(args) {
            case .help: out(CLIText.help)
            case .version: out("agent-sweeper \(version)\(environment.isDev ? " (dev build)" : "")")
            case .skill:
                guard let text = skill() else { throw CLIError(exit: .failed, code: "no_skill", message: "the skill is missing from the app") }
                out(text.trimmingCharacters(in: .newlines))
            case .scan(let o): try scan(o)
            case .history(let o): try history(o)
            case .clean(let o): code = try clean(o)
            }
            return code.rawValue
        } catch let e as CLIError {
            if CLIParser.wantsJSON(args), let s = try? Self.json(CLIErrorOutput(error: .init(code: e.code, message: e.message))) {
                out(s)
            } else {
                err("agent-sweeper: \(CLIText.clean(e.message))")
                if e.exit == .usage { err("Run: agent-sweeper help") }
            }
            return e.exit.rawValue
        } catch {
            if CLIParser.wantsJSON(args), let s = try? Self.json(CLIErrorOutput(error: .init(code: "failed", message: error.localizedDescription))) {
                out(s)
            } else {
                err("agent-sweeper: \(CLIText.clean(error.localizedDescription))")
            }
            return CLIExit.failed.rawValue
        }
    }

    /// One line from the terminal; nil after 15 minutes, when the list is too old to act on.
    static func askInTerminal(_ question: String) -> String? {
        FileHandle.standardOutput.write(Data(question.utf8))
        tcflush(STDIN_FILENO, TCIFLUSH)   // keys typed while the list was made are not an answer
        var p = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, Int32(CLICleanList.lifetime * 1000)) > 0 else {
            FileHandle.standardOutput.write(Data("\n".utf8))
            return nil
        }
        return readLine()
    }

    func progress(_ s: String) { if showsProgress { err(s) } }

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

    var walkCache: WalkCache { WalkCache(fileURL: environment.dataDirectory.appendingPathComponent("cli-walks.json")) }

    /// The project folders chosen in Settings. With a fake HOME (development build) only those inside it,
    /// or its `Developer` folder: a demo or a test must not list real projects.
    var projectFolders: [String] {
        let chosen = settings.projectFolders.map(\.path)
        guard let fake = environment.fakeHome else { return chosen }
        let root = FS.resolvedOrSelf(fake) + "/"
        let inside = chosen.filter { $0.hasPrefix(fake + "/") || FS.resolvedOrSelf($0).hasPrefix(root) }
        return inside.isEmpty ? [fake + "/Developer"].filter(FS.isDirectory) : inside
    }

    /// What the scanners need, from Settings. Built where it is used: finding the repos runs git.
    func scanContext() -> @Sendable () -> ScanContext {
        let folders = projectFolders.filter(FS.isDirectory)
        let files = settings.userFileOptions
        let idle = settings.worktreeIdleDays, merged = settings.worktreeMergedIdleDays, stale = settings.staleDays
        let listsWorktrees = settings.enabledCategories.contains(.worktrees)
        return { [environment, runner, runningApps, inUse] in
            var ctx = ScanContext(home: environment.home, projectFolders: folders, idleDays: idle, staleDays: stale,
                                  runner: runner, runningApps: runningApps, files: files)
            ctx.mergedIdleDays = merged
            ctx.inUse = inUse
            ctx.listsWorktrees = listsWorktrees
            // As the app: the caller's shell has no say in what counts as a cache.
            ctx.environment = [:]
            return ctx
        }
    }

    func addFolderProblems(_ result: inout CLIScanResult, _ cats: [Category]) {
        let chosen = projectFolders
        let folders = chosen.filter(FS.isDirectory)
        if cats.contains(.worktrees), result.problems[.worktrees] == nil {
            let missing = chosen.filter { !folders.contains($0) }
            if chosen.isEmpty {
                result.problems[.worktrees] = "No project folder is set. Choose one in Agent Sweeper's settings."
            } else if !missing.isEmpty {
                result.problems[.worktrees] = "Not available right now: " + missing.joined(separator: ", ")
            }
        }
    }

    private func scan(_ o: CLICommand.Scan) throws {
        let deadline = timeLimit.map { Date().addingTimeInterval($0) }
        let cats = try categories(o.categories)
        // Its own files in the data folder: the app rewrites its own while it runs.
        let images = CLIDiskImages(HdiutilInspector(cache: DiskImageCache(url: environment.dataDirectory
            .appendingPathComponent("cli-installer-cache.json"))))
        var engine = ScanEngine(categories: Set(cats))
        engine.scanners = engine.scanners.map { $0 is InstallerScanner ? InstallerScanner(images: images) : $0 }
        engine.measureSizes = o.sizes
        engine.sizeQoS = .utility
        engine.walks = walkCache
        progress(o.sizes ? "Scanning and measuring folders. The first time can take a few minutes…" : "Scanning…")
        var result = CLIScanner.collect(scanContext(), engine: engine, deadline: deadline)
        images.stop()
        addFolderProblems(&result, cats)
        let output = CLIScanOutput(result, categories: cats, all: o.all, now: Date(), devBuild: environment.isDev)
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
