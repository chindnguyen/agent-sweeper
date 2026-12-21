import Foundation

// MARK: - Category

/// What Agent Sweeper cleans (SPEC §5): six agent categories, then the user's own files
/// (SPEC §5.7–5.8). Raw values are stored in settings (`enabledCategories`, `autoClean.categories`)
/// and history, so never rename them.
enum Category: String, Codable, CaseIterable, Identifiable {
    case worktrees, simulators, caches, build, sessions, agentData
    /// "Your files": off by default, trash only; installers are never cleaned automatically,
    /// screenshots only with `screenshots.autoTrash`.
    case installers, screenshots
    /// Processes and Docker stacks agents left running (SPEC §15). Not a disk category: never in
    /// `enabledCategories`, onboarding or automatic cleaning, and not scanned by `ScanEngine` (its
    /// snapshots have their own rhythm, §15.6). Every action on it is manual.
    case processes
    var id: String { rawValue }

    /// The six categories of data left behind by coding agents (on by default).
    static let agentCategories: [Category] = [.worktrees, .simulators, .caches, .build, .sessions, .agentData]
    /// The user's own files (SPEC §5.7, §5.8): off until the user turns them on.
    static let fileCategories: [Category] = [.installers, .screenshots]
    /// Every category that cleans files on disk: the ones the scan engine, the settings and onboarding know.
    static let diskCategories: [Category] = agentCategories + fileCategories

    /// Running processes (SPEC §15): read by `RunningScanner`, never by the disk scan.
    var isRunning: Bool { self == .processes }

    /// Installers and screenshots: the user's files, not agent data.
    var isUserFiles: Bool { Self.fileCategories.contains(self) }

    var title: String {
        switch self {
        case .worktrees: return L("Git worktrees")
        case .simulators: return L("Simulators")
        case .caches: return L("Caches & downloads")
        case .build: return L("Xcode build cache")
        case .sessions: return L("Session history")
        case .agentData: return L("Unused agent data")
        case .installers: return L("Installers")
        case .screenshots: return L("Screenshots")
        case .processes: return L("Running processes")
        }
    }
}

// MARK: - Safety

/// SPEC §3. Exactly one per item.
enum Safety: String, Codable, CaseIterable {
    case safe, review, keep

    /// `keep` items can never be selected or acted on.
    var isSelectable: Bool { self != .keep }

    var title: String {
        switch self {
        case .safe: return L("SAFE")
        case .review: return L("TO REVIEW")
        case .keep: return L("KEPT")
        }
    }
}

// MARK: - Action

/// SPEC §4. What the Executor does with an item.
enum CleanAction: Codable, Hashable {
    /// User data → `FileManager.trashItem` (recoverable).
    case trash([String])
    /// Self-regenerating caches only → `FileManager.removeItem`.
    case delete([String])
    /// `git -C repo worktree remove path` (never --force); optional `git branch -d branch`.
    case gitWorktreeRemove(repo: String, path: String, branch: String?)
    /// `git -C repo worktree prune` for a worktree record whose folder is gone.
    case gitWorktreePrune(repo: String, path: String)
    /// `xcrun simctl delete udid` (not recoverable).
    case simctlDelete(udid: String)
    /// `xcrun simctl shutdown udid`: stops a running simulator, deletes nothing (boot it again to undo).
    /// Manual only, never on a scanned item's `action`: the UI builds it for a Booted row.
    case simctlShutdown(udid: String)
    /// `xcrun simctl erase udid`: deletes the apps and data inside a simulator that is not running and
    /// keeps the device (same name, runtime and UDID). Not recoverable. Manual only, never on a scanned
    /// item's `action`: the detail panel builds it ("Erase data…"), for kept rows too (SPEC §5.2).
    case simctlErase(udid: String)
    /// SPEC §15.3: `SIGTERM` to one process, or to the session's own process group; the Executor waits
    /// 10 s and reports "Still running" if it did not end. Manual only. Deletes nothing on disk.
    case processTerminate(pid: Int32, start: Date, scope: ProcessScope)
    /// `SIGKILL`, only offered after `processTerminate` left the process running. Manual only.
    case processKill(pid: Int32, start: Date, scope: ProcessScope)
    /// `docker -H unix://<socket> stop <id>…` (default grace period). Volumes and data are kept.
    case dockerStop(ids: [String], socket: String)

    enum Kind: String, Codable {
        case trash, delete, gitWorktreeRemove, gitWorktreePrune, simctlDelete, simctlShutdown, simctlErase
        case processTerminate, processKill, dockerStop
    }

    /// Stops something that runs (SPEC §15.3): nothing on disk changes, so the path allowlist does
    /// not apply; invariants 14–21 of §4 do.
    var isRunningAction: Bool { [.processTerminate, .processKill, .dockerStop].contains(kind) }

    var kind: Kind {
        switch self {
        case .trash: return .trash
        case .delete: return .delete
        case .gitWorktreeRemove: return .gitWorktreeRemove
        case .gitWorktreePrune: return .gitWorktreePrune
        case .simctlDelete: return .simctlDelete
        case .simctlShutdown: return .simctlShutdown
        case .simctlErase: return .simctlErase
        case .processTerminate: return .processTerminate
        case .processKill: return .processKill
        case .dockerStop: return .dockerStop
        }
    }

    /// Paths the action touches on disk (checked against the allowlist).
    var paths: [String] {
        switch self {
        case .trash(let p), .delete(let p): return p
        case .gitWorktreeRemove(let repo, let path, _): return [path, repo]
        case .gitWorktreePrune(let repo, _): return [repo]
        case .simctlDelete, .simctlShutdown, .simctlErase: return []
        case .processTerminate, .processKill, .dockerStop: return []
        }
    }
}

/// What a process stop signals (SPEC §4 invariant 17).
enum ProcessScope: String, Codable, Hashable {
    /// The process alone (tasks, MCP servers, dev servers, spinning orphans).
    case process
    /// The session's own process group (`killpg`): the session with its MCP servers and tasks.
    case group
}

// MARK: - Item

/// One thing found by a scan.
struct CleanItem: Identifiable, Hashable, Codable {
    /// Stable identity across scans (usually the path, or the UDID for simulators).
    var id: String
    var category: Category
    var title: String
    var path: String
    /// Root checkout of the repo the item belongs to, if any.
    var repoPath: String?
    var safety: Safety
    /// Human-readable reason for `safety`, shown to the user.
    var reason: String
    var bytes: Int64?
    /// Last time anything touched the item, as seen at scan time. The Executor skips the item if
    /// it has been touched since (SPEC §4.1).
    var lastUsed: Date?
    var action: CleanAction?
    /// Apps that own the item; the item is skipped while any of them is running.
    var ownerBundleIDs: [String] = []
    /// May hold cookies, logins or saved passwords (browser profiles): the confirm sheet must warn (SPEC §8).
    var sensitive: Bool = false
    /// Simulators only: running state, the tools holding it and the apps running on it (read at scan time).
    var simulator: SimulatorUsage? = nil
    /// Installers and screenshots only: what the scan read about the file (SPEC §5.7, §5.8).
    var file: UserFileInfo? = nil
    /// A short state drawn as a tag next to the title ("Deleted"); it stands in for the first part
    /// of the reason in the row, so the row does not say it twice.
    var tag: String? = nil
    /// Running processes only: the process row as classified (SPEC §15.2 a–d, f).
    var process: RunningItem? = nil
    /// Running processes only: a Docker stack (SPEC §15.2 e).
    var docker: DockerStackInfo? = nil

    /// Selectable for a clean. A shutdown or an erase is not a clean: it never goes through the selection.
    var isSelectable: Bool {
        safety.isSelectable && action != nil && action?.kind != .simctlShutdown && action?.kind != .simctlErase
    }

    /// A Booted simulator: the row offers "Shut down…".
    var canShutDown: Bool { category == .simulators && simulator?.booted == true && UUID(uuidString: id) != nil }

    /// The request the Executor runs for "Shut down…": the item as scanned, with the shutdown action.
    func shutdownRequest() -> CleanItem? {
        guard canShutDown else { return nil }
        var r = self
        r.action = .simctlShutdown(udid: id)
        return r
    }

    /// A simulator that is not running and whose runtime is installed: the detail panel offers
    /// "Erase data…" (SPEC §5.2). Any safety, `keep` included: an erase keeps the device.
    var canErase: Bool {
        guard category == .simulators, UUID(uuidString: id) != nil, let u = simulator else { return false }
        // Only a device at rest: not Booted, nor Booting / Shutting Down / Creating.
        return !u.booted && (u.state == nil || u.state == "Shutdown") && u.runtime != nil && u.isAvailable != false
    }

    /// The request the Executor runs for "Erase data…": the item as scanned, with the erase action.
    func eraseRequest() -> CleanItem? {
        guard canErase else { return nil }
        var r = self
        r.action = .simctlErase(udid: id)
        return r
    }

    /// SPEC §5.2: a kept simulator from this size up shows a "Large" hint (erasing its data gets the
    /// space back without deleting the device).
    static let largeSimulatorBytes: Int64 = 5_000_000_000

    var isLargeKeptSimulator: Bool {
        category == .simulators && safety == .keep && (bytes ?? 0) >= Self.largeSimulatorBytes
    }
}

// MARK: - Repo & grouping

struct RepoInfo: Identifiable, Hashable, Codable {
    var id: String { path }
    /// Root checkout (the folder whose `.git` is a directory), resolved.
    var path: String
    var name: String { (path as NSString).lastPathComponent }
    /// Raw `remote.origin.url`.
    var remote: String?
    /// Normalized remote, e.g. `github.com/owner/repo`.
    var remoteDisplay: String? { remote.map(RepoIndex.normalizeRemote) }
    var branch: String?
    var bundleIDs: [String] = []
}

/// A group of items shown together (by repo, by folder, or one flat group).
struct ItemGroup: Identifiable, Hashable {
    enum Kind: Hashable { case repo, folder, none }
    var id: String
    var kind: Kind
    var title: String
    var repo: RepoInfo?
    var items: [CleanItem]

    var totalBytes: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    var selectableItems: [CleanItem] { items.filter(\.isSelectable) }
    /// The most cautious safety among the group's items, for the group badge.
    var safety: Safety {
        if items.contains(where: { $0.safety == .keep }) && selectableItems.isEmpty { return .keep }
        if items.contains(where: { $0.safety == .review }) { return .review }
        return items.contains(where: { $0.safety == .safe }) ? .safe : .keep
    }

    /// Groups items by their repo; items without a repo go to a single "No repo" group.
    static func byRepo(_ items: [CleanItem], repos: [String: RepoInfo] = [:]) -> [ItemGroup] {
        var order: [String] = []
        var buckets: [String: [CleanItem]] = [:]
        for item in items {
            let key = item.repoPath ?? ""
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
        return order.map { key in
            if key.isEmpty {
                return ItemGroup(id: "norepo", kind: .none, title: L("No repo"), repo: nil, items: buckets[key]!)
            }
            let repo = repos[key] ?? RepoInfo(path: key)
            return ItemGroup(id: "repo:" + key, kind: .repo, title: repo.name, repo: repo, items: buckets[key]!)
        }
    }
}
