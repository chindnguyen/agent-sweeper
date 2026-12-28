import Foundation

/// SPEC §5.6. Folders that agents leave in `$HOME`, and Claude Code's temporary files (`ClaudeTempFiles`). Every listed item is `review` (or `keep` while in
/// use) and uses `trash`; never `safe`, never auto-cleaned.
struct AgentDataScanner: Scanner {
    let category = Category.agentData

    /// Exact folder names in `$HOME`. `.agent-browser*` is matched by prefix.
    static let folderNames = [".codeium", ".windsurf", ".ollama", ".hermes", ".openclaw", ".antigravity", ".augment",
                              ".kiro", ".trae", ".trae-cn", ".qwen", ".roo", ".continue", ".factory", ".kilocode",
                              ".openhands", ".supermaven", ".zencoder", ".junie", ".iflow", ".qoder", ".codebuddy",
                              ".commandcode", ".kode", ".neovate", ".pochi", ".vibe", ".mux", ".pi"]
    static let browserPrefix = ".agent-browser"
    /// Never listed, whatever a future edit to the list above says.
    static let neverList: Set<String> = [".claude", ".cursor", ".codex", ".gemini", ".config", ".ssh", ".gnupg", ".aws",
                                         ".npm", ".cache", ".local", ".Trash"]
    static let emptyGroupID = "agentData:empty"
    static let nearlyEmptyBytes: Int64 = 64 * 1024

    static func isAgentFolder(_ name: String) -> Bool {
        guard !neverList.contains(name) else { return false }
        return folderNames.contains(name) || name.hasPrefix(browserPrefix)
    }

    func scan(_ ctx: ScanContext) async -> [CleanItem] {
        await offMain {
            var items: [CleanItem] = []
            var empty: [CleanItem] = []
            for name in ScanUtil.list(ctx.home) where Self.isAgentFolder(name) {
                guard let item = Self.item(ctx.path(name), ctx) else { continue }
                if item.id == Self.emptyGroupID { empty.append(item) } else { items.append(item) }
            }
            if let group = Self.emptyGroup(empty, ctx) { items.append(group) }
            return items + ClaudeTempFiles.scan(ctx)
        }
    }

    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        if item.id == Self.emptyGroupID {
            guard case .trash(let paths)? = item.action else { return .gone }
            let still = paths.compactMap { Self.item($0, ctx) }
            // Any folder that is no longer nearly empty (or in use) changes the group → skip it.
            if still.contains(where: { $0.id != Self.emptyGroupID }) {
                var cur = item; cur.safety = .keep; cur.reason = L("Folders changed")
                return .current(cur)
            }
            guard let g = Self.emptyGroup(still, ctx) else { return .gone }
            return .current(g)
        }
        if ClaudeTempFiles.folder(item.path) != nil { return ClaudeTempFiles.recheck(item, ctx) }
        return ScanUtil.recheckPath(item) { Self.item($0, ctx) }
    }

    /// A folder whose name is a browser profile, or which holds Chromium profile files.
    static func isBrowserProfile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name.hasPrefix(browserPrefix) { return true }
        for p in ["Local State", "Default/Cookies", "Default/Login Data", "cookies.sqlite"] where FS.exists(path + "/" + p) {
            return true
        }
        return false
    }

    /// `.agent-browser-pixel-lab` → the repo named `pixel-lab`, or whose remote repo is `pixel-lab`
    /// (`acme/storefront` → `.agent-browser-storefront`).
    static func repo(forFolder name: String, index: RepoIndex) -> RepoInfo? {
        guard name.hasPrefix(browserPrefix + "-") else { return nil }
        let suffix = String(name.dropFirst(browserPrefix.count + 1)).lowercased()
        guard !suffix.isEmpty else { return nil }
        if let r = index.repos.first(where: { $0.name.lowercased() == suffix }) { return r }
        return index.repos.first { r in
            (r.remoteDisplay.map { ($0 as NSString).lastPathComponent.lowercased() }) == suffix
        }
    }

    /// Files that change without the agent being used: SQLite's shared-memory index (touched by any
    /// reader), locks, and what other tools write into an agent's folder (config edits and their
    /// backups, plugins and hooks they install, e.g. Orca's status plugin in ~/.hermes).
    static func isNoise(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasSuffix("-shm") || n.hasSuffix(".lock") || n.hasSuffix(".bak") || n == ".ds_store"
            || n.hasPrefix("config.") || n.hasPrefix("settings.")
            || ["backups", "backup", "plugins", "hooks"].contains(n)
    }

    /// One item per folder; nearly empty folders come back with `id == emptyGroupID` to be merged.
    static func item(_ path: String, _ ctx: ScanContext) -> CleanItem? {
        guard FS.isDirectory(path) else { return nil }   // symlinks and files are left alone
        let name = (path as NSString).lastPathComponent
        let lastUsed = FS.newestMtime(path, maxDepth: 3, skip: isNoise)
        let sensitive = isBrowserProfile(path)
        let repo = repo(forFolder: name, index: ctx.repoIndex)?.path
        let warn = sensitive ? L(" · may hold cookies, logins, saved passwords") : ""
        var item = CleanItem(id: path, category: .agentData, title: name, path: path, repoPath: repo, safety: .review,
                             reason: "", bytes: nil, lastUsed: lastUsed, action: .trash([path]))
        item.sensitive = sensitive
        if !ctx.isStale(lastUsed, days: ctx.staleDays) {
            item.safety = .keep; item.action = nil; item.reason = L("Used in the last \(ctx.staleDays) days")
        } else if ScanUtil.isNearlyEmpty(path, limit: nearlyEmptyBytes) {
            item.id = emptyGroupID
            item.reason = L("Nearly empty")
        } else {
            item.reason = L("Not used for \(ctx.staleDays)+ days") + warn
        }
        return item
    }

    /// Nearly empty folders merged into one `review` item ("Empty agent folders").
    static func emptyGroup(_ items: [CleanItem], _ ctx: ScanContext) -> CleanItem? {
        guard !items.isEmpty else { return nil }
        let paths = items.map(\.path).sorted()
        let names = paths.map { ($0 as NSString).lastPathComponent }
        let bytes = paths.reduce(Int64(0)) { $0 + FS.allocatedSize($1) }
        var g = CleanItem(id: emptyGroupID, category: .agentData,
                          title: L("Empty agent folders") + " (\(paths.count))",
                          path: ctx.home, repoPath: nil, safety: .review,
                          reason: L("Nearly empty (< 64 KB): ") + names.joined(separator: ", "),
                          bytes: bytes, lastUsed: items.compactMap(\.lastUsed).max(), action: .trash(paths))
        g.sensitive = items.contains(where: \.sensitive)
        return g
    }
}
