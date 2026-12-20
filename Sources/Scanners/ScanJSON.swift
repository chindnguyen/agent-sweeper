import Foundation

/// Read-only command line mode: `<app>/Contents/MacOS/<binary> --scan-json [--folder <path>]…
/// [--idle-days N] [--stale-days N] [--categories a,b] [--no-sizes] [--walk-cache <file>]`.
/// Prints every item as JSON and exits. Opens no UI, writes no settings, changes nothing on disk
/// (except the file named by `--walk-cache`, which keeps folder walks for the next run).
enum ScanJSON {
    static let flag = "--scan-json"

    struct Options: Equatable {
        var folders: [String] = []
        var idleDays: Int?
        var staleDays: Int?
        /// The user's files (installers, screenshots) only when named in `--categories` (SPEC §13).
        var categories: Set<Category> = Set(Category.agentCategories)
        var sizes = true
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
        let output = scan(ctx, engine: engine, sizes: opts.sizes,
                          foldersSource: source, suggestions: suggestions)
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

    static func output(_ items: [CleanItem], _ ctx: ScanContext, foldersSource: String,
                       suggestions: FolderSuggester.Result?) -> Output {
        var summary: [String: Output.Summary] = [:]
        for c in Category.allCases { summary[c.rawValue] = Output.Summary() }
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
                      items: items.map {
                          Output.Item(category: $0.category, id: $0.id, title: $0.title, path: $0.path, repo: $0.repoPath,
                                      safety: $0.safety, reason: $0.reason, bytes: $0.bytes, lastUsed: $0.lastUsed,
                                      action: $0.action?.kind, owners: $0.ownerBundleIDs.isEmpty ? nil : $0.ownerBundleIDs,
                                      sensitive: $0.sensitive ? true : nil,
                                      simulator: $0.simulator?.booted == true ? $0.simulator : nil,
                                      file: $0.file)
                      },
                      folderSuggestions: suggestions)
    }
}
