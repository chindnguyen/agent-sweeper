import Foundation

// MARK: - Where an MCP server is declared (SPEC §15.2 c)
//
// A server declared for every project is started once by each session, so the MCP page also says which
// config file declares it. Read-only: the app never changes these files. From each entry only the name,
// the command and its arguments are looked at; the arguments are masked at once (`SecretMasker`), only
// serve to recognize the running process, and stay in memory. `env`, `headers`, `url` and every other
// key are never looked at.

/// How far a declaration reaches.
enum MCPScope: Hashable, Codable {
    /// `~/.claude.json`, top level: every project.
    case user
    /// `~/.claude.json`, under one project folder.
    case local(folder: String)
    /// `.mcp.json` in a project.
    case project(folder: String)
    /// `claude_desktop_config.json`.
    case desktop
    /// A Claude Code plugin.
    case plugin(name: String)
    /// `managed-mcp.json`, set by an organization.
    case managed
}

/// One config entry a running MCP server comes from.
struct MCPSource: Hashable, Codable {
    var name: String
    var scope: MCPScope
    /// The file that holds the entry.
    var path: String
}

/// One stdio server entry of a config file, reduced to what recognizes its process.
struct MCPDeclaration: Hashable {
    var source: MCPSource
    /// `MCPCommand.words` of the command (masked).
    var words: [String]
}

/// Command lines of MCP servers, reduced to words that two copies of one server share.
enum MCPCommand {
    static let scriptExtensions: Set<String> = RunningClassifier.scriptFileExtensions.union(["py"])

    static let folderOptions = ["--directory", "--project", "--prefix", "--dir", "--cwd"]

    private static func isScript(_ word: String) -> Bool {
        !word.contains("://") && !word.contains("/node_modules/")
            && scriptExtensions.contains((word as NSString).pathExtension.lowercased())
    }

    /// The words after the launchers and their flags, masked. The package or program goes by name; every
    /// other word stays whole: `/a/index.js` and `/b/index.js`, or two folders given to one package, are
    /// two servers.
    static func words(_ args: String) -> [String] {
        let (rest, afterFlag, startsWithFolder) = stripped(args)
        return rest.enumerated().map { i, w in
            if w.hasPrefix("-") || isScript(w) { return w }
            if w.contains("/node_modules/") { return RunningClassifier.displayName(w) }
            if i > 0 || startsWithFolder || (afterFlag && (w.hasPrefix("/") || w.hasPrefix("${"))) || (w.hasPrefix("${") && w.hasSuffix("}")) { return w }
            return RunningClassifier.displayName(w)
        }
    }

    /// Without launchers and their flags; `afterFlag`: the first word left follows a flag and may be its value.
    /// `startsWithFolder`: that word is the value of a folder option, whatever its name (`/a/python`).
    static func stripped(_ args: String) -> (words: [String], afterFlag: Bool, startsWithFolder: Bool) {
        // `--directory=/a` reads like `--directory /a`: the folder tells two servers apart.
        var words = RunningClassifier.commandWords(SecretMasker.mask(args)).flatMap { word -> [String] in
            guard let option = folderOptions.first(where: { word.hasPrefix($0 + "=") }) else { return [word] }
            return [option, String(word.dropFirst(option.count + 1))]
        }
        var afterFlag = false
        while let first = words.first,
              RunningClassifier.launchers.contains(RunningClassifier.displayName(first).lowercased()) || first.hasPrefix("-") {
            afterFlag = first.hasPrefix("-")
            words.removeFirst()
            if folderOptions.contains(first), let value = words.first, !value.hasPrefix("-") { return (words, true, true) }
        }
        return (words, afterFlag, false)
    }

    /// `key` shared by the copies of one server. A script given by a relative path, or run by a package
    /// manager from the project's package.json (`pnpm mcp`), belongs to `cwd`.
    static func key(_ args: String, cwd: String?) -> String {
        let w = words(args)
        guard let cwd else { return w.joined(separator: " ") }
        let startsWithFolder = stripped(args).startsWithFolder
        let key = w.enumerated().map { i, word -> String in
            let isPath = isScript(word) || (i == 0 && startsWithFolder)
            guard isPath, !word.hasPrefix("/"), !word.hasPrefix("-") else { return word }
            return ((cwd + "/" + word) as NSString).standardizingPath
        }.joined(separator: " ")
        return runsProjectScript(args) ? key + " in " + cwd : key
    }

    /// `npm run mcp`, `pnpm mcp`, `yarn mcp`, `bun run mcp`; not a package they fetch (`npm exec`, `pnpm dlx`).
    static func runsProjectScript(_ args: String) -> Bool {
        let words = RunningClassifier.commandWords(args)
        guard let first = words.first,
              ["npm", "pnpm", "yarn", "bun"].contains(RunningClassifier.displayName(first).lowercased()) else { return false }
        guard let verb = words.dropFirst().first(where: { !$0.hasPrefix("-") }), !["exec", "dlx", "x"].contains(verb) else { return false }
        // A script file names itself, and a folder given by its whole path (`npm --prefix /a run mcp`) comes first.
        guard let target = stripped(args).words.first else { return false }
        return !target.hasPrefix("/") && !isScript(target)
    }

    /// The same command, where `${VAR}` in a config stands for any text.
    static func matches(_ config: [String], _ process: [String]) -> Bool {
        config.count == process.count && zip(config, process).allSatisfy(matchesWord)
    }

    private static func matchesWord(_ config: String, _ process: String) -> Bool {
        if config == process { return true }
        guard config.contains("${") else { return false }
        // Literal parts in order, around the variables.
        var parts: [String] = []
        var rest = Substring(config)
        while let open = rest.range(of: "${") {
            parts.append(String(rest[..<open.lowerBound]))
            guard let close = rest[open.upperBound...].firstIndex(of: "}") else { return false }
            rest = rest[rest.index(after: close)...]
        }
        parts.append(String(rest))
        guard process.hasPrefix(parts[0]), process.hasSuffix(parts[parts.count - 1]),
              process.count >= parts[0].count + parts[parts.count - 1].count else { return false }
        var at = process.index(process.startIndex, offsetBy: parts[0].count)
        for part in parts.dropFirst().dropLast() where !part.isEmpty {
            guard let r = process.range(of: part, range: at..<process.endIndex) else { return false }
            at = r.upperBound
        }
        return true
    }

    /// The same command but for some options one side leaves out. Any other word that differs (a folder, a
    /// URL, a script) makes it another server.
    static func nearlyMatches(_ config: [String], _ process: [String]) -> Bool {
        func isFlag(_ w: String) -> Bool { w.hasPrefix("-") }
        let a = Set(config.filter(isFlag)), b = Set(process.filter(isFlag))
        return config.filter { !isFlag($0) } == process.filter { !isFlag($0) } && (a.isSubset(of: b) || b.isSubset(of: a))
    }
}

protocol MCPConfigReading {
    /// Every stdio server declared in the known config files, and in `.mcp.json` of `folders`.
    func declarations(folders: [String]) -> [MCPDeclaration]
}

/// Reads the config files of Claude Code and Claude Desktop. A file is parsed again only when it changed;
/// only the reduced entries are kept. Links and files over 32 MB are skipped.
final class MCPConfigReader: MCPConfigReading {
    let home: String
    let managedPath: String
    private let lock = NSLock()
    private var cache: [String: (modified: Date, size: Int, found: [MCPDeclaration])] = [:]

    static let maxFileSize = 32 * 1024 * 1024
    static let managedFile = "/Library/Application Support/ClaudeCode/managed-mcp.json"

    init(home: String, managedPath: String = MCPConfigReader.managedFile) {
        self.home = home
        self.managedPath = managedPath
    }

    private static var shared: [String: MCPConfigReader] = [:]
    private static let sharedLock = NSLock()

    /// One reader per home for the life of the app, so unchanged files are not parsed again.
    static func shared(home: String) -> MCPConfigReader {
        sharedLock.lock(); defer { sharedLock.unlock() }
        if let r = shared[home] { return r }
        let r = MCPConfigReader(home: home)
        shared[home] = r
        return r
    }

    var claudePath: String { home + "/.claude.json" }
    var desktopPath: String { home + "/Library/Application Support/Claude/claude_desktop_config.json" }
    private var pluginsPath: String { home + "/.claude/plugins/installed_plugins.json" }

    func declarations(folders: [String]) -> [MCPDeclaration] {
        lock.lock(); defer { lock.unlock() }
        var out = read(claudePath) { path, json in
            var found = Self.entries(json["mcpServers"], scope: .user, path: path)
            for (folder, project) in json["projects"] as? [String: Any] ?? [:] {
                found += Self.entries((project as? [String: Any])?["mcpServers"], scope: .local(folder: folder), path: path)
            }
            return found
        }
        out += read(desktopPath) { path, json in Self.entries(json["mcpServers"], scope: .desktop, path: path) }
        out += read(managedPath) { path, json in Self.entries(json["mcpServers"], scope: .managed, path: path) }
        for folder in folders {
            out += read(folder + "/.mcp.json") { path, json in
                Self.entries(json["mcpServers"], scope: .project(folder: folder), path: path)
            }
        }
        for (name, root) in plugins() { out += plugin(name, root: root) }
        return out
    }

    // MARK: Plugins

    /// Installed plugins by name, with their folder. Only folders under `~/.claude` are looked into.
    private func plugins() -> [(name: String, root: String)] {
        guard let json = Self.json(pluginsPath), let all = json["plugins"] as? [String: Any] else { return [] }
        var out: [(name: String, root: String)] = []
        for (key, value) in all.sorted(by: { $0.key < $1.key }) {
            let installs = value as? [[String: Any]] ?? (value as? [String: Any]).map { [$0] } ?? []
            let name = key.split(separator: "@").first.map(String.init) ?? key
            for case let root as String in installs.map({ $0["installPath"] }) {
                let clean = (root as NSString).standardizingPath
                if clean.hasPrefix(home + "/.claude/"), !out.contains(where: { $0.root == clean }) { out.append((name, clean)) }
            }
        }
        return out
    }

    /// `.mcp.json` of the plugin (with or without `mcpServers` around the entries), and `mcpServers` of
    /// its `plugin.json`: entries, or the path of a file in the plugin that holds them.
    private func plugin(_ name: String, root: String) -> [MCPDeclaration] {
        let scope = MCPScope.plugin(name: String(SecretMasker.mask(name).prefix(80)))
        func file(_ path: String) -> [MCPDeclaration] {
            read(path) { path, json in Self.entries(json["mcpServers"] ?? json, scope: scope, path: path, pluginRoot: root) }
        }
        var out = file(root + "/.mcp.json")
        let manifest = root + "/.claude-plugin/plugin.json"
        let servers = Self.json(manifest)?["mcpServers"]
        if servers is [String: Any] {
            out += Self.entries(servers, scope: scope, path: manifest, pluginRoot: root)
        } else {
            for relative in servers as? [String] ?? (servers as? String).map({ [$0] }) ?? [] {
                let path = (root + "/" + relative as NSString).standardizingPath
                if path.hasPrefix(root + "/"), path != root + "/.mcp.json" { out += file(path) }
            }
        }
        return out
    }

    // MARK: Files

    private func read(_ path: String, _ parse: (String, [String: Any]) -> [MCPDeclaration]) -> [MCPDeclaration] {
        guard let info = Self.info(path) else { cache[path] = nil; return [] }
        if let old = cache[path], old.modified == info.modified, old.size == info.size { return old.found }
        // Not whole JSON (its app may be writing it): what it held last time, and try again next time.
        guard let found = autoreleasepool(invoking: { Self.json(path).map { parse(path, $0) } }) else { return cache[path]?.found ?? [] }
        cache[path] = (info.modified, info.size, found)
        return found
    }

    private static func info(_ path: String) -> (modified: Date, size: Int)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), (a[.type] as? FileAttributeType) == .typeRegular,
              let size = a[.size] as? Int, size <= maxFileSize, let modified = a[.modificationDate] as? Date else { return nil }
        return (modified, size)
    }

    private static func json(_ path: String) -> [String: Any]? {
        guard info(path) != nil, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The stdio servers of an `mcpServers` object. A remote server (no `command`) has no process.
    static func entries(_ servers: Any?, scope: MCPScope, path: String, pluginRoot: String? = nil) -> [MCPDeclaration] {
        guard let servers = servers as? [String: Any] else { return [] }
        return servers.sorted { $0.key < $1.key }.compactMap { name, value in
            guard let entry = value as? [String: Any], let command = entry["command"] as? String, !command.isEmpty else { return nil }
            var line = ([command] + (entry["args"] as? [Any] ?? []).compactMap { $0 as? String }).joined(separator: " ")
            if let pluginRoot { line = line.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: pluginRoot) }
            let words = MCPCommand.words(line)
            // Nothing but variables and flags would match any server.
            guard words.contains(where: { word in
                !word.hasPrefix("-") && word.replacingOccurrences(of: #"\$\{[^}]*\}"#, with: "", options: .regularExpression)
                    .contains { $0.isLetter || $0.isNumber }
            }) else { return nil }
            return MCPDeclaration(source: MCPSource(name: String(SecretMasker.mask(name).prefix(80)), scope: scope, path: path),
                                  words: words)
        }
    }
}

// MARK: - Rows

enum MCPSources {
    /// Adds to each MCP row an agent holds the config entries it comes from, and the app that holds its
    /// session. `projectFolders`: only below these is `.mcp.json` looked for (the app may read them).
    static func annotate(_ rows: [RunningItem], config: MCPConfigReading?, projectFolders: [String]) -> [RunningItem] {
        guard rows.contains(where: { $0.group == .mcpServer && $0.agent != nil }) else { return rows }
        let sessions = Dictionary(rows.filter { $0.group == .session }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var folders: [String: [String]] = [:]   // by session folder
        for s in sessions.values {
            if let cwd = s.cwd, folders[cwd] == nil { folders[cwd] = parents(of: cwd, under: projectFolders) }
        }
        let all = config?.declarations(folders: Array(Set(folders.values.joined())).sorted())
        return rows.map { row in
            guard row.group == .mcpServer, let agent = row.agent else { return row }
            let session = row.sessionID.flatMap { sessions[$0] }
            var row = row
            if row.sessionID != nil { row.sessionHolders = [session?.heldBy ?? ""] }
            // Only the config files of these two are known.
            guard let all, agent == "Claude Code" || agent == "Claude" else { return row }
            let cwd = session?.cwd
            let inReach = all.filter { d in
                switch d.source.scope {
                case .desktop: return session == nil || session?.heldBy == "Claude"
                case .user, .plugin, .managed: return session != nil
                case .local(let f): return session != nil && (cwd.map { $0 == f || $0.hasPrefix(f + "/") } ?? false)
                case .project(let f): return cwd.map { folders[$0]?.contains(f) ?? false } ?? false
                }
            }
            row.mcpSources = sources(of: row.command, in: inReach)
            return row
        }
    }

    /// The entries that start `command`: those with the same command, else those that differ
    /// only by options left out, when they all have one name.
    static func sources(of command: String, in declarations: [MCPDeclaration]) -> [MCPSource] {
        let words = MCPCommand.words(command)
        guard !words.isEmpty else { return [] }
        var found = declarations.filter { MCPCommand.matches($0.words, words) }
        // An entry with this very command beats one of another name that only fits through a `${VAR}`.
        let exact = Set(found.filter { $0.words == words }.map(\.source.name))
        if !exact.isEmpty { found.removeAll { !exact.contains($0.source.name) } }
        if found.isEmpty {
            let near = declarations.filter { MCPCommand.nearlyMatches($0.words, words) }
            if Set(near.map(\.source.name)).count == 1 { found = near }
        }
        var out: [MCPSource] = []
        var projects = Set<String>()
        for s in found.map(\.source) {
            // `.mcp.json` of a repo and of the worktrees below it: the repo's is named, once.
            if case .project(let f) = s.scope {
                let outer = found.contains { d in
                    if case .project(let g) = d.source.scope { return d.source.name == s.name && f.hasPrefix(g + "/") }
                    return false
                }
                if outer || !projects.insert(s.name + "\u{0}" + f).inserted { continue }
            }
            if !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// `path` and the folders above it, down from the project folder that holds it; none outside them.
    static func parents(of path: String, under roots: [String]) -> [String] {
        let roots = roots.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        guard let root = roots.filter({ path == $0 || path.hasPrefix($0 + "/") }).min(by: { $0.count < $1.count }) else { return [] }
        var out: [String] = []
        var p = path
        while p.count > root.count { out.append(p); p = (p as NSString).deletingLastPathComponent }
        return out + [root]
    }
}
