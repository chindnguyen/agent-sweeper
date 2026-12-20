import Foundation

/// Read-only command line mode: `<app>/Contents/MacOS/<binary> --scan-json [--folder <path>]…
/// [--idle-days N] [--stale-days N] [--categories a,b] [--no-sizes] [--no-docker] [--walk-cache <file>]`.
/// Prints every item as JSON and exits. Opens no UI, writes no settings, changes nothing on disk
/// (except the file named by `--walk-cache`, which keeps folder walks for the next run).
/// `--categories processes` adds what agents left running (SPEC §15.4): one snapshot, commands
/// masked, nothing stopped.
enum ScanJSON {
    static let flag = "--scan-json"

    struct Options: Equatable {
        var folders: [String] = []
        var idleDays: Int?
        var staleDays: Int?
        /// The user's files (installers, screenshots) only when named in `--categories` (SPEC §13).
        var categories: Set<Category> = Set(Category.agentCategories)
        var sizes = true
        /// `processes` only: skip Docker (`docker ps` may wake a Docker VM that is asleep).
        var docker = true
        /// Reuse folder walks from earlier runs (checked against FSEvents), kept in this file.
        var walkCache: String?
    }

    struct Output: Codable {
        struct Item: Codable {
            var category: Category
            var id: String
            var title: String
            var path: String
            var repo: String?
            var safety: Safety
            var reason: String
            var bytes: Int64?
            var lastUsed: Date?
            var action: CleanAction.Kind?
            var owners: [String]?
            var sensitive: Bool?
            /// Booted simulators: tools holding it and apps running on it.
            var simulator: SimulatorUsage?
            /// Installers and screenshots: what was read about the file.
            var file: UserFileInfo?
            /// Running processes: the process row (masked command).
            var process: ProcessRow?
            /// Running processes: a Docker stack.
            var docker: DockerStackInfo?
        }
        /// A process row (SPEC §15.2 a–d, f), flat. `command` is masked; the environment is never read.
        struct ProcessRow: Codable {
            var group: RunningGroup
            var pid: Int32
            var started: Date
            var pgid: Int32
            var command: String
            var cwd: String?
            var ports: [Int]?
            var rssBytes: Int64
            var cpuSeconds: Double
            var processCount: Int
            var agent: String?
            var heldBy: String?
            var session: String?
            var copies: Int?
            var canStop: Bool
            var hint: String?

            init(_ r: RunningItem) {
                group = r.group; pid = r.identity.pid; started = r.identity.start; pgid = r.pgid
                command = r.command; cwd = r.cwd; ports = r.ports.isEmpty ? nil : r.ports
                rssBytes = r.rssBytes; cpuSeconds = r.cpuTime; processCount = r.processCount
                agent = r.agent; heldBy = r.heldBy; session = r.sessionID
                copies = r.copies > 1 ? r.copies : nil; canStop = r.canStop; hint = r.hint
            }
        }
        struct Summary: Codable {
            var count = 0, safe = 0, review = 0, keep = 0
            var bytes: Int64 = 0, safeBytes: Int64 = 0, reviewBytes: Int64 = 0
        }
        var generatedAt: Date
        var home: String
        var projectFolders: [String]
        var projectFoldersSource: String
        var idleDays: Int
        var staleDays: Int
        var runningApps: [String]
        var repoCount: Int
        var summary: [String: Summary]
        var items: [Item]
        var folderSuggestions: FolderSuggester.Result?
        /// Why a category's list may be incomplete, by category ("Docker did not answer").
        var problems: [String: String]?
    }

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var i = 0
        func next() -> String? { i += 1; return i < args.count ? args[i] : nil }
        while i < args.count {
            switch args[i] {
            case "--folder": if let v = next() { o.folders.append(v) }
            case "--idle-days": if let v = next().flatMap(Int.init), v > 0 { o.idleDays = v }
            case "--stale-days": if let v = next().flatMap(Int.init), v > 0 { o.staleDays = v }
            case "--categories":
                if let v = next() { o.categories = Set(v.split(separator: ",").compactMap { Category(rawValue: String($0)) }) }
            case "--no-sizes": o.sizes = false
            case "--no-docker": o.docker = false
            case "--walk-cache": if let v = next() { o.walkCache = v }
            default: break
            }
            i += 1
        }
        return o
    }

    /// Settings as the app would see them, read without writing anything, from the
    /// persistent domain.
    static func readSettings(_ defaults: UserDefaults = .standard, domain: String? = AppEnvironment.current.defaultsDomain)
        -> (folders: [String], source: String, idleDays: Int, mergedIdleDays: Int, staleDays: Int) {
        let stored = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        var folders: [String] = []
        var source = "none"
        if let data = stored[SettingsKey.projectFolders] as? Data,
           let pf = try? JSONDecoder().decode([ProjectFolder].self, from: data), !pf.isEmpty {
            folders = pf.map(\.path); source = "settings"
        }
        let idle = (stored[SettingsKey.worktreeIdleDays] as? Int) ?? 7
        let stale = (stored[SettingsKey.staleDays] as? Int) ?? 30
        let merged = (stored[SettingsKey.worktreeMergedIdleDays] as? Int) ?? 3
        return (folders, source, max(1, idle), min(max(1, idle), max(1, merged)), max(1, stale))
    }

    /// "Your files" options as stored, read without writing anything.
    static func fileOptions(_ defaults: UserDefaults = .standard, domain: String? = AppEnvironment.current.defaultsDomain) -> UserFileOptions {
        let stored = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        var o = UserFileOptions()
        if let v = stored[SettingsKey.installersStaleDays] as? Int, v > 0 { o.installerStaleDays = v }
        if let v = stored[SettingsKey.installersIncludePkg] as? Bool { o.includePackages = v }
        if let v = stored[SettingsKey.screenshotsMinAgeDays] as? Int, v > 0 { o.screenshotMinAgeDays = v }
        if let v = stored[SettingsKey.screenshotsIncludeRecordings] as? Bool { o.includeRecordings = v }
        return o
    }

    /// Running processes options as stored (SPEC §15.7), clamped, read without writing anything.
    static func runningOptions(_ defaults: UserDefaults = .standard, domain: String? = AppEnvironment.current.defaultsDomain)
        -> (enabled: Bool, settings: RunningSettings) {
        let stored = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        var s = RunningSettings()
        if let v = stored[SettingsKey.processesIdleHours] as? Int { s.idleHours = AppSettings.clamp(v, AppSettings.processesIdleHoursRange) }
        if let v = stored[SettingsKey.processesStuckMinutes] as? Int { s.stuckMinutes = AppSettings.clamp(v, AppSettings.processesStuckMinutesRange) }
        return ((stored[SettingsKey.processesEnabled] as? Bool) ?? true, s)
    }

    static func run(arguments: [String] = CommandLine.arguments) -> Int32 {
        let opts = parse(arguments)
        let home = ScanContext.resolveHome(allowOverride: true)   // read-only: never acts
        let s = readSettings()
        var folders = opts.folders.isEmpty ? s.folders : opts.folders
        var source = opts.folders.isEmpty ? s.source : "arguments"
        let suggestions = FolderSuggester(home: home).suggest()
        if folders.isEmpty, let rec = suggestions.suggestions.first(where: \.recommended) {
            folders = [rec.path]; source = "suggested"
        }
        var ctx = ScanContext(home: home, projectFolders: folders, idleDays: opts.idleDays ?? s.idleDays,
                              staleDays: opts.staleDays ?? s.staleDays,
                              files: fileOptions())
        ctx.mergedIdleDays = min(ctx.idleDays, s.mergedIdleDays)
        var engine = ScanEngine(categories: opts.categories)
        if let file = opts.walkCache { engine.walks = WalkCache(fileURL: URL(fileURLWithPath: file)) }
        var output = scan(ctx, engine: engine, sizes: opts.sizes,
                          foldersSource: source, suggestions: suggestions)
        if opts.categories.contains(.processes) {
            // Processes and the system Docker socket belong to the machine, not to HOME: with a fake
            // HOME (dev builds) only transcripts and per-user Docker sockets follow it. Read-only.
            let running = runningOptions()
            if running.enabled {
                let scanner = RunningScanner.live(home: home, projectFolders: folders, repos: ctx.repoIndex.repos.map(\.path),
                                                  settings: running.settings, readDocker: opts.docker)
                let r = scanner.scan()
                output = merge(output, running: r)
            } else {
                output = merge(output, running: nil)
            }
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(output) else { return 1 }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
        return 0
    }

    static func scan(_ ctx: ScanContext, engine: ScanEngine, sizes: Bool, foldersSource: String,
                     suggestions: FolderSuggester.Result?) -> Output {
        final class Box: @unchecked Sendable { var items: [CleanItem] = [] }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            if sizes {
                box.items = await engine.scanAll(ctx)
            } else {
                var all: [CleanItem] = []
                for await e in engine.events(ctx) { if case .items(_, let i) = e { all += i } }
                box.items = all
            }
            sem.signal()
        }
        sem.wait()
        return output(box.items, ctx, foldersSource: foldersSource, suggestions: suggestions)
    }

    /// Adds the running processes to an output: their items, their summary line and why the list may
    /// be incomplete. nil = `processes.enabled` is off, so nothing was read.
    static func merge(_ output: Output, running: RunningScanner.Result?) -> Output {
        var o = output
        var problems = o.problems ?? [:]
        if let running {
            var s = Output.Summary()
            // A session's memory already holds the rows under it (MCP servers, dev servers, tasks):
            // add only the rows that are not inside a listed session, so nothing counts twice.
            let sessions = Set(running.items.compactMap { $0.process?.group == .session ? $0.process?.id : nil })
            for i in running.items {
                let nested = i.process?.sessionID.map(sessions.contains) ?? false
                let b = nested ? 0 : (i.bytes ?? 0)
                s.count += 1; s.bytes += b
                switch i.safety {
                case .safe: s.safe += 1; s.safeBytes += b
                case .review: s.review += 1; s.reviewBytes += b
                case .keep: s.keep += 1
                }
            }
            o.summary[Category.processes.rawValue] = s
            o.items += running.items.map(item)
            if let p = running.problem { problems[Category.processes.rawValue] = p }
        } else {
            problems[Category.processes.rawValue] = "Not read: processes.enabled is off"
        }
        o.problems = problems.isEmpty ? nil : problems
        return o
    }

    static func item(_ i: CleanItem) -> Output.Item {
        Output.Item(category: i.category, id: i.id, title: i.title, path: i.path, repo: i.repoPath,
                    safety: i.safety, reason: i.reason, bytes: i.bytes, lastUsed: i.lastUsed,
                    action: i.action?.kind, owners: i.ownerBundleIDs.isEmpty ? nil : i.ownerBundleIDs,
                    sensitive: i.sensitive ? true : nil,
                    simulator: i.simulator?.booted == true ? i.simulator : nil,
                    file: i.file, process: i.process.map(Output.ProcessRow.init), docker: i.docker)
    }

    static func output(_ items: [CleanItem], _ ctx: ScanContext, foldersSource: String,
                       suggestions: FolderSuggester.Result?) -> Output {
        var summary: [String: Output.Summary] = [:]
        // Running processes get a line only when they were read (`merge`).
        for c in Category.diskCategories { summary[c.rawValue] = Output.Summary() }
        for i in items {
            var s = summary[i.category.rawValue]!
            let b = i.bytes ?? 0
            s.count += 1; s.bytes += b
            switch i.safety {
            case .safe: s.safe += 1; s.safeBytes += b
            case .review: s.review += 1; s.reviewBytes += b
            case .keep: s.keep += 1
            }
            summary[i.category.rawValue] = s
        }
        let running = KnownApp.allCases.filter { ctx.runningApps.isRunning($0.bundleID) }.map(\.displayName)
        return Output(generatedAt: ctx.now, home: ctx.home, projectFolders: ctx.projectFolders,
                      projectFoldersSource: foldersSource, idleDays: ctx.idleDays, staleDays: ctx.staleDays,
                      runningApps: running, repoCount: ctx.repoIndex.repos.count, summary: summary,
                      items: items.map(item),
                      folderSuggestions: suggestions, problems: nil)
    }
}
