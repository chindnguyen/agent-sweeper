import Foundation

// MARK: - Links that open an agent session in its app (SPEC §15.2 a)
//
// Built only from what the app already reads (the process's command line, the transcript it was matched
// to) and Claude Desktop's own list of Claude Code sessions. The environment of a process is never read:
// it holds sign-in tokens. Opening a link only brings the session up in its app; nothing is sent to it.

/// A link that opens one session in the app that holds it.
struct SessionLink: Hashable, Codable {
    /// `claude://code/continue?session=local_…` or `cursor://anthropic.claude-code/open?session=<uuid>`.
    var url: String
    /// "Claude", "Cursor", "VS Code".
    var app: String
}

/// One Claude Code session in Claude Desktop's list.
struct DesktopSession: Equatable {
    /// `local_<uuid>`: what `claude://code/continue` takes.
    var id: String
    var title: String?
    /// The session's working folder.
    var cwd: String? = nil
    /// When the session was last active, as Desktop records it.
    var lastActivity: Date? = nil
    /// When Desktop last wrote the session's file: it writes it when it reopens the session, without
    /// moving `lastActivityAt`.
    var written: Date? = nil
}

/// Claude Desktop's Claude Code sessions, by the CLI's session id (the transcript's name) or by folder.
protocol DesktopSessionReading {
    func session(cliSessionID: String) -> DesktopSession?
    func sessions(cwd: String) -> [DesktopSession]
}

/// Reads `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_<uuid>.json`.
/// Each file is read again only when it changed. Files over 4 MB, files not changed for 30 days, links and
/// other names are skipped (Desktop keeps a session's messages in its file too, so a few hundred KB is common).
final class ClaudeDesktopSessionIndex: DesktopSessionReading {
    let root: String
    private let lock = NSLock()
    private var cache: [String: (modified: Date, cli: String?, session: DesktopSession?)] = [:]
    private var byCLI: [String: DesktopSession] = [:]
    private var byCwd: [String: [DesktopSession]] = [:]
    private var builtAt: Date?
    /// The list is listed again at most this often (the Running pages refresh every 10 s).
    var relist: TimeInterval = 30

    static let maxFileSize = 4 * 1024 * 1024
    /// A session file Desktop has not written for this long is not a session that is running now.
    static let maxAge: TimeInterval = 30 * 24 * 3600

    init(root: String) { self.root = root }

    private static var shared: [String: ClaudeDesktopSessionIndex] = [:]
    private static let sharedLock = NSLock()

    /// One index per folder for the life of the app, so unchanged files are not read again.
    static func shared(home: String) -> ClaudeDesktopSessionIndex {
        let root = home + "/Library/Application Support/Claude/claude-code-sessions"
        sharedLock.lock(); defer { sharedLock.unlock() }
        if let i = shared[root] { return i }
        let i = ClaudeDesktopSessionIndex(root: root)
        shared[root] = i
        return i
    }

    func session(cliSessionID: String) -> DesktopSession? {
        lock.lock(); defer { lock.unlock() }
        if builtAt.map({ Date().timeIntervalSince($0) >= relist }) ?? true { rebuild() }
        return byCLI[cliSessionID.lowercased()]
    }

    func sessions(cwd: String) -> [DesktopSession] {
        lock.lock(); defer { lock.unlock() }
        if builtAt.map({ Date().timeIntervalSince($0) >= relist }) ?? true { rebuild() }
        return byCwd[SessionLinks.folderKey(cwd)] ?? []
    }

    private func rebuild() {
        builtAt = Date()
        let fm = FileManager.default
        var seen: [String: (modified: Date, cli: String?, session: DesktopSession?)] = [:]
        // Two levels of folders, then the session files.
        for a in Self.folders(root) {
            for b in Self.folders(a) {
                guard let names = try? fm.contentsOfDirectory(atPath: b) else { continue }
                for name in names where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let path = b + "/" + name
                    guard let attrs = try? fm.attributesOfItem(atPath: path),
                          (attrs[.type] as? FileAttributeType) == .typeRegular,
                          let size = attrs[.size] as? Int, size <= Self.maxFileSize,
                          let modified = attrs[.modificationDate] as? Date,
                          Date().timeIntervalSince(modified) <= Self.maxAge else { continue }
                    if let old = cache[path], old.modified == modified { seen[path] = old; continue }
                    // Large files: free each one's objects before the next.
                    let object: Any?? = autoreleasepool {
                        (try? Data(contentsOf: path.fileURL)).map { try? JSONSerialization.jsonObject(with: $0) }
                    }
                    // Not readable or not whole JSON (Desktop may be writing it): try again next time.
                    guard let read = object, let obj = read else { continue }
                    let parsed = Self.parse(object: obj)
                    var session = parsed?.session
                    session?.written = modified
                    seen[path] = (modified, parsed?.cli, session)
                }
            }
        }
        cache = seen
        // Two files for one CLI session (a copy): the newest wins, whatever the listing order.
        var map: [String: (Date, DesktopSession)] = [:]
        for entry in seen.values {
            guard let cli = entry.cli, let s = entry.session else { continue }
            if let old = map[cli], old.0 >= entry.modified { continue }
            map[cli] = (entry.modified, s)
        }
        byCLI = map.mapValues(\.1)
        byCwd = Dictionary(grouping: byCLI.values.filter { $0.cwd != nil }, by: { SessionLinks.folderKey($0.cwd!) })
    }

    private static func folders(_ path: String) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: path) else { return [] }
        return names.compactMap { name in
            let p = path + "/" + name
            guard let attrs = try? fm.attributesOfItem(atPath: p), (attrs[.type] as? FileAttributeType) == .typeDirectory else { return nil }
            return p
        }
    }

    /// Uses `sessionId` (`local_…`), `cliSessionId` (a UUID), `title` (masked like a command line: it
    /// often starts from the first prompt), `cwd`, `lastActivityAt` and `isArchived`; nothing else.
    static func parse(_ data: Data) -> (cli: String, session: DesktopSession)? {
        (try? JSONSerialization.jsonObject(with: data)).flatMap(parse(object:))
    }

    static func parse(object: Any) -> (cli: String, session: DesktopSession)? {
        guard let obj = object as? [String: Any],
              let id = obj["sessionId"] as? String, SessionLinks.isDesktopID(id),
              let cli = obj["cliSessionId"] as? String, UUID(uuidString: cli) != nil else { return nil }
        if (obj["isArchived"] as? Bool) == true { return nil }
        // Masked whole, then cut: a cut first could leave half a token that the masker no longer knows.
        let title = (obj["title"] as? String).map { String(SecretMasker.mask($0.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(120)) }
        let cwd = (obj["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
        return (cli.lowercased(), DesktopSession(id: id, title: title?.isEmpty == false ? title : nil, cwd: cwd,
                                                 lastActivity: date(obj["lastActivityAt"])))
    }

    /// A time as Desktop writes it: milliseconds or seconds since 1970, or ISO 8601.
    static func date(_ value: Any?) -> Date? {
        if let n = value as? Double { return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) }
        if let s = value as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
        return nil
    }
}

private extension String {
    var fileURL: URL { URL(fileURLWithPath: self) }
}

enum SessionLinks {
    /// What `claude://code/continue` accepts.
    static func isDesktopID(_ id: String) -> Bool {
        id.range(of: "^local_[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
    }

    /// One spelling per folder, so `/tmp/x` and `/private/tmp/x` (macOS links /tmp, /var and /etc into
    /// /private) or a trailing slash compare equal. Other symlinks are not followed.
    static func folderKey(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        for top in ["/tmp", "/var", "/etc"] where p == "/private" + top || p.hasPrefix("/private" + top + "/") {
            return String(p.dropFirst("/private".count))
        }
        return p
    }

    /// Editors whose Claude Code extension opens a session from a link: app name → URL scheme. VS Code
    /// is left out until its route is checked (and "VS Code" also names Insiders, which has another scheme).
    static let editorSchemes: [String: String] = ["Cursor": "cursor"]

    /// The link for a session row and its name in its app, or nil when the session cannot be opened
    /// by a link (a terminal session, or one the app's list does not hold).
    static func resolve(_ item: RunningItem, desktop: DesktopSessionReading?) -> (link: SessionLink, name: String?)? {
        guard item.group == .session, item.agent == "Claude Code", let id = item.agentSessionID,
              UUID(uuidString: id) != nil, let app = item.heldBy else { return nil }
        if app == "Claude" {
            // A transcript matched to the wrong process would name and open another session: the
            // folders must agree too.
            guard let s = desktop?.session(cliSessionID: id), isDesktopID(s.id), s.cwd == nil || item.cwd.map(folderKey) == folderKey(s.cwd!) else { return nil }
            return (SessionLink(url: "claude://code/continue?session=" + s.id, app: app), s.title)
        }
        if let scheme = editorSchemes[app] {
            return (SessionLink(url: scheme + "://anthropic.claude-code/open?session=" + id.lowercased(), app: app), nil)
        }
        return nil
    }

    /// Adds the links and names to the session rows of one pass.
    static func annotate(_ rows: [RunningItem], desktop: DesktopSessionReading?) -> [RunningItem] {
        var out = rows.map { r -> RunningItem in
            guard let found = resolve(r, desktop: desktop) else { return r }
            var r = r
            r.openLink = found.link
            r.sessionName = found.name
            return r
        }
        // A session Desktop brought back keeps writing to an old transcript, so no transcript matches
        // its process. Its folder still does, when exactly one Desktop-held process of that folder has no
        // link: the only one active since the process started, or whose file Desktop wrote as it started
        // the process (it rewrites the file when it reopens a session); or, for a process Desktop started
        // within 2 minutes of its own launch (it reopens its sessions then), the folder's only Desktop
        // session, else its most recently active one.
        guard let desktop else { return out }
        let used = Set(out.compactMap(\.openLink?.url))
        let open = out.indices.filter {
            out[$0].group == .session && out[$0].agent == "Claude Code" && out[$0].heldBy == "Claude"
                && out[$0].openLink == nil && out[$0].cwd != nil
                // A matched transcript that Desktop does not list (archived, removed) means no link.
                && out[$0].transcriptMatched != true
        }
        for (cwd, members) in Dictionary(grouping: open, by: { folderKey(out[$0].cwd!) }) where members.count == 1 {
            let i = members[0]
            let start = out[i].identity.start
            let all = desktop.sessions(cwd: cwd).filter { s in
                isDesktopID(s.id) && !used.contains("claude://code/continue?session=" + s.id)
            }
            // Active since the process started, or its file written as the process started (Desktop
            // reopening it). A later write alone (a rename, a pin) says nothing about this process.
            let since = start.addingTimeInterval(-60)
            let recent = all.filter { s in
                (s.lastActivity.map { $0 >= since } ?? false)
                    || (s.written.map { $0 >= since && $0 <= start.addingTimeInterval(300) } ?? false)
            }
            let atLaunch = out[i].heldBySince.map { abs(start.timeIntervalSince($0)) <= 120 } ?? false
            let candidates: [DesktopSession]
            if recent.count == 1 || !atLaunch {
                candidates = recent
            } else if all.count <= 1 {
                candidates = all
            } else {
                let times = all.compactMap(\.lastActivity)
                let newest = times.max()
                candidates = newest.map { n in all.filter { $0.lastActivity == n } } ?? []
            }
            guard candidates.count == 1 else { continue }
            out[i].openLink = SessionLink(url: "claude://code/continue?session=" + candidates[0].id, app: "Claude")
            out[i].sessionName = candidates[0].title
        }
        return out
    }
}
