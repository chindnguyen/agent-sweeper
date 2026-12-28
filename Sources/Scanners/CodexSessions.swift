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
        /// Something could not be read (a folder, a first line, a compressed session): what it needs is unknown.
        var unreadable = false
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
        items(read(root(ctx)), ctx)
    }

    static func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        guard item.action?.paths.contains(where: FS.exists) == true else { return .gone }
        guard let current = scan(ctx).first(where: { $0.id == item.id }) else {
            return .unverifiable(L("Modified since the scan"))
        }
        return .current(current)
    }

    // MARK: Reading

    static func read(_ root: String) -> Found {
        var found = Found()
        func visit(_ dir: String, depth: Int) {
            guard FS.presence(dir) != .gone, !FS.isSymlink(dir) else { return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { found.unreadable = true; return }
            for name in names.sorted() {
                let path = dir + "/" + name
                if FS.isDirectory(path) {
                    if depth > 0 { visit(path, depth: depth - 1) }
                } else if name.hasPrefix("rollout-"), FS.kind(path) == .file {
                    guard let id = sessionID(name), let r = rollout(path, id: id) else { found.unreadable = true; continue }
                    found.rollouts.append(r)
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

    /// From the first line: `{"type":"session_meta","payload":{"id":…,"cwd":…}}`; the oldest versions wrote the
    /// payload alone, without a working folder.
    static func rollout(_ path: String, id: String) -> Rollout? {
        guard let modified = FS.mtime(path), let line = firstLine(path),
              let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
        let meta: [String: Any]
        if json["type"] as? String == "session_meta", let payload = json["payload"] as? [String: Any] {
            meta = payload
        } else if json["type"] == nil, json["id"] is String {
            meta = json
        } else {
            return nil
        }
        var refs: Set<String> = []
        // Its own id too: after a revert the file is named after another one.
        for key in ["id", "session_id", "forked_from_id", "parent_thread_id", "history_base", "source"] { collectIDs(meta[key], into: &refs) }
        refs.remove(id)
        let cwd = (meta["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
        return Rollout(path: path, id: id, modified: modified, refs: refs, cwd: cwd)
    }

    private static func collectIDs(_ value: Any?, into out: inout Set<String>) {
        switch value {
        case let s as String: if UUID(uuidString: s) != nil { out.insert(s.lowercased()) }
        case let d as [String: Any]: for v in d.values { collectIDs(v, into: &out) }
        case let a as [Any]: for v in a { collectIDs(v, into: &out) }
        default: break
        }
    }

    /// The first line, which holds the instructions of the session too, so it can be long. nil when longer than 8 MB.
    private static func firstLine(_ path: String) -> Data? {
        autoreleasepool {
            guard let h = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? h.close() }
            var data = Data()
            while data.count < 8 * 1024 * 1024 {
                guard let chunk = try? h.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
                if let end = chunk.firstIndex(of: UInt8(ascii: "\n")) { return data + chunk[chunk.startIndex..<end] }
                data += chunk
            }
            return data.count < 8 * 1024 * 1024 && !data.isEmpty ? data : nil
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

    private static func item(cwd: String, _ rollouts: [Rollout], unreadable: Bool, _ ctx: ScanContext) -> CleanItem? {
        guard let first = rollouts.first else { return nil }
        let presence = cwd.isEmpty ? FS.Presence.unknown : FS.presence(cwd)
        let unused = L("\(rollouts.count) sessions not used for \(ctx.staleDays)+ days")
        var safety = Safety.review
        var reason = unused
        if cwd.isEmpty {
            safety = .keep; reason = L("No working folder recorded")
        } else if unreadable {
            safety = .keep; reason = L("Some Codex sessions could not be read")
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
