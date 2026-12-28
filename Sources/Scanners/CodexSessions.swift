import Foundation

/// SPEC §5.5. Old Codex sessions. Codex writes each one to
/// `~/.codex/sessions/<year>/<month>/<day>/rollout-<time>-<id>.jsonl` (`archived_sessions` once archived) and
/// never removes any. One item per working folder, always `review`, to the Trash. Codex leaves a session whose
/// file is gone out of its list and shows it again when the file is put back.
///
/// Forks and subagents can continue from the file of another session, so sessions that refer to each other
/// count as one: a single recent one keeps them all.
enum CodexSessions {
    static let idPrefix = "codex-sessions:"

    struct Rollout {
        var path: String
        var id: String
        var modified: Date
        /// Other sessions this one names as its parent, root or base.
        var refs: Set<String>
        var cwd: String?
    }

    /// What the session folders hold.
    struct Found {
        var rollouts: [Rollout] = []
        /// The first thing that could not be read (a folder, a compressed session): what it needs is unknown.
        var unreadable: String?
    }

    /// `$CODEX_HOME` when it points inside the scanned home, else `~/.codex`.
    static func root(_ ctx: ScanContext) -> String {
        if var v = ctx.environment["CODEX_HOME"] {
            while v.count > 1 && v.hasSuffix("/") { v.removeLast() }
            if FS.components(v) != nil, v.hasPrefix(ctx.home + "/") { return v }
        }
        return ctx.path(".codex")
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        let found = items(read(root(ctx)), ctx)
        return found.contains { $0.action != nil } ? keepOpen(found, ctx) : found
    }

    /// A session open in Codex keeps its file open, and only writes to it with the next message: moved to the
    /// Trash meanwhile, everything that follows would go there.
    static func keepOpen(_ items: [CleanItem], _ ctx: ScanContext) -> [CleanItem] {
        let use = TempFolderUse(ctx, root: FS.resolvedOrSelf(root(ctx)))
        return items.map { item in
            guard let paths = item.action?.paths, let why = use.reason(for: paths.map(FS.resolvedOrSelf)) else { return item }
            var kept = item
            kept.safety = .keep; kept.reason = why; kept.action = nil; kept.tag = nil
            return kept
        }
    }

    static func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        guard item.action?.paths.contains(where: FS.exists) == true else { return .gone }
        guard let current = items(read(root(ctx)), ctx).first(where: { $0.id == item.id }) else {
            return .unverifiable(L("Modified since the scan"))
        }
        return .current(keepOpen([current], ctx)[0])
    }

    // MARK: Reading

    static func read(_ root: String) -> Found {
        var found = Found()
        func visit(_ dir: String, depth: Int) {
            guard FS.presence(dir) != .gone, !FS.isSymlink(dir) else { return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
                found.unreadable = found.unreadable ?? dir
                return
            }
            for name in names.sorted() {
                let path = dir + "/" + name
                if FS.isDirectory(path) {
                    if depth > 0 { visit(path, depth: depth - 1) }
                } else if name.hasPrefix("rollout-"), FS.kind(path) == .file {
                    // Anything else (the `.json` files of the first Codex) is no session Codex opens or builds on.
                    guard name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst") else { continue }
                    guard let id = sessionID(name) else { found.unreadable = found.unreadable ?? path; continue }
                    switch cached(path, id: id) {
                    case .session(let r): found.rollouts.append(r)
                    case .damaged: continue
                    case .unreadable: found.unreadable = found.unreadable ?? path
                    }
                }
            }
        }
        visit(root + "/sessions", depth: 3)
        visit(root + "/archived_sessions", depth: 0)
        return found
    }

    /// `rollout-2026-05-07T17-24-21-<uuid>.jsonl` → the uuid. nil for a compressed one (`.jsonl.zst`).
    static func sessionID(_ name: String) -> String? {
        guard name.hasSuffix(".jsonl") else { return nil }
        let id = String(name.dropLast(6).suffix(36)).lowercased()
        return UUID(uuidString: id) != nil ? id : nil
    }

    enum Reading {
        case session(Rollout)
        /// Empty, or cut off in the first line, and not just being written: Codex skips it, so it needs nothing.
        case damaged
        case unreadable
    }

    /// Every item's re-check reads all sessions again: an unchanged file is read once.
    private static let cacheLock = NSLock()
    private static var cache: [String: (size: Int64, modified: Date, reading: Reading)] = [:]

    private static func cached(_ path: String, id: String) -> Reading {
        var st = stat()
        guard lstat(path, &st) == 0, let modified = FS.mtime(path) else { return .unreadable }
        let size = Int64(st.st_size)
        cacheLock.lock()
        let hit = cache[path]
        cacheLock.unlock()
        if let hit, hit.size == size, hit.modified == modified { return hit.reading }
        let reading = rollout(path, id: id, modified: modified)
        if case .unreadable = reading { return reading }
        cacheLock.lock()
        cache[path] = (size, modified, reading)
        cacheLock.unlock()
        return reading
    }

    /// From the first line: `{"type":"session_meta","payload":{"id":…,"cwd":…}}`; the oldest versions wrote the
    /// payload alone, without a working folder.
    static func rollout(_ path: String, id: String, modified: Date) -> Reading {
        guard let (line, isWhole) = firstLine(path) else { return .unreadable }
        guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return isWhole || modified.timeIntervalSinceNow > -3600 ? .unreadable : .damaged
        }
        let meta: [String: Any]
        if json["type"] as? String == "session_meta", let payload = json["payload"] as? [String: Any] {
            meta = payload
        } else if json["type"] == nil, json["id"] is String {
            meta = json
        } else {
            return .unreadable   // a format this version does not know
        }
        var refs: Set<String> = []
        // Its own id too: after a revert the file is named after another one.
        for key in ["id", "session_id", "forked_from_id", "parent_thread_id", "history_base", "source"] { collectIDs(meta[key], into: &refs) }
        refs.remove(id)
        let cwd = (meta["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
        return .session(Rollout(path: path, id: id, modified: modified, refs: refs, cwd: cwd))
    }

    private static func collectIDs(_ value: Any?, into out: inout Set<String>) {
        switch value {
        case let s as String: if UUID(uuidString: s) != nil { out.insert(s.lowercased()) }
        case let d as [String: Any]: for v in d.values { collectIDs(v, into: &out) }
        case let a as [Any]: for v in a { collectIDs(v, into: &out) }
        default: break
        }
    }

    /// The first line, which holds the instructions of the session too, so it can be long. nil when it cannot
    /// be read or is longer than 8 MB.
    private static func firstLine(_ path: String) -> (line: Data, isWhole: Bool)? {
        autoreleasepool {
            guard let h = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? h.close() }
            var data = Data()
            while data.count < 8 * 1024 * 1024 {
                let chunk: Data
                do { chunk = try h.read(upToCount: 64 * 1024) ?? Data() } catch { return nil }
                if chunk.isEmpty { return (data, false) }
                if let end = chunk.firstIndex(of: UInt8(ascii: "\n")) {
                    return (data + chunk[chunk.startIndex..<end], true)
                }
                data += chunk
            }
            return nil
        }
    }

    // MARK: Classification

    /// Sessions that refer to each other, directly or through others.
    static func families(_ rollouts: [Rollout]) -> [[Rollout]] {
        var parent: [String: String] = [:]
        func top(_ id: String) -> String {
            var x = id
            while let p = parent[x], p != x { x = p }
            return x
        }
        for r in rollouts {
            for ref in r.refs {
                let a = top(r.id), b = top(ref)
                if a != b { parent[a] = b }
            }
        }
        return Dictionary(grouping: rollouts) { top($0.id) }.values.map { $0.sorted { $0.path < $1.path } }
    }

    static func items(_ found: Found, _ ctx: ScanContext) -> [CleanItem] {
        let old = families(found.rollouts).filter { family in
            family.allSatisfy { ctx.isStale($0.modified, days: ctx.staleDays) }
        }
        // A family belongs to the folder of the session it started from.
        let byFolder = Dictionary(grouping: old) { family -> String in
            let ids = Set(family.map(\.id))
            return (family.first { $0.refs.isDisjoint(with: ids) } ?? family[0]).cwd ?? ""
        }
        return byFolder.sorted { $0.key < $1.key }.compactMap { cwd, families in
            item(cwd: cwd, families.flatMap { $0 }.sorted { $0.path < $1.path }, unreadable: found.unreadable, ctx)
        }
    }

    private static func item(cwd: String, _ rollouts: [Rollout], unreadable: String?, _ ctx: ScanContext) -> CleanItem? {
        guard let first = rollouts.first else { return nil }
        let presence = cwd.isEmpty ? FS.Presence.unknown : FS.presence(cwd)
        let n = rollouts.count
        let unused = L("Not used for \(ctx.staleDays)+ days") + " · " + (n == 1 ? L("1 session") : L("\(n) sessions"))
        var safety = Safety.review
        var reason = unused
        if cwd.isEmpty {
            safety = .keep; reason = L("No working folder recorded")
        } else if let unreadable {
            safety = .keep; reason = L("Could not read a Codex session") + " · " + Fmt.abbreviate(unreadable, home: ctx.home)
        } else if presence == .unknown {
            safety = .keep; reason = L("Drive not connected")
        } else if presence == .gone {
            reason = L("Folder no longer exists") + " · " + unused
        }
        if !cwd.isEmpty { reason += " · " + cwd }
        return CleanItem(id: idPrefix + cwd, category: .sessions,
                         title: "Codex · " + (cwd.isEmpty ? L("Older sessions") : (cwd as NSString).lastPathComponent),
                         path: first.path, repoPath: cwd.isEmpty ? nil : RepoIndex.repoRoot(for: cwd), safety: safety, reason: reason,
                         bytes: nil, lastUsed: rollouts.map(\.modified).max(),
                         action: safety == .keep ? nil : .trash(rollouts.map(\.path)),
                         tag: safety == .review && presence == .gone ? L("Deleted") : nil)
    }
}
