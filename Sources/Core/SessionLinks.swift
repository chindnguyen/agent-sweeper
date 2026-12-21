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
}

/// Claude Desktop's Claude Code sessions, by the CLI's session id (the transcript's name).
protocol DesktopSessionReading {
    func session(cliSessionID: String) -> DesktopSession?
}

/// Reads `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_<uuid>.json`.
/// Each file is read again only when it changed; files over 256 KB, links and other names are skipped.
final class ClaudeDesktopSessionIndex: DesktopSessionReading {
    let root: String
    private let lock = NSLock()
    private var cache: [String: (modified: Date, cli: String?, session: DesktopSession?)] = [:]
    private var byCLI: [String: DesktopSession] = [:]
    private var builtAt: Date?
    /// The list is listed again at most this often (the Running pages refresh every 10 s).
    var relist: TimeInterval = 30

    static let maxFileSize = 256 * 1024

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
                          let modified = attrs[.modificationDate] as? Date else { continue }
                    if let old = cache[path], old.modified == modified { seen[path] = old; continue }
                    let parsed = (try? Data(contentsOf: path.fileURL)).flatMap(Self.parse)
                    seen[path] = (modified, parsed?.cli, parsed?.session)
                }
            }
        }
        cache = seen
        var map: [String: DesktopSession] = [:]
        for entry in seen.values { if let cli = entry.cli, let s = entry.session { map[cli] = s } }
        byCLI = map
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

    /// `sessionId` (`local_…`), `cliSessionId` (a UUID) and `title`; anything else is ignored.
    static func parse(_ data: Data) -> (cli: String, session: DesktopSession)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["sessionId"] as? String, SessionLinks.isDesktopID(id),
              let cli = obj["cliSessionId"] as? String, UUID(uuidString: cli) != nil else { return nil }
        if (obj["isArchived"] as? Bool) == true { return nil }
        let title = (obj["title"] as? String).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
        return (cli.lowercased(), DesktopSession(id: id, title: title?.isEmpty == false ? title : nil))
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

    /// Editors whose Claude Code extension opens a session from a link: app name → URL scheme.
    static let editorSchemes: [String: String] = ["Cursor": "cursor", "VS Code": "vscode"]

    /// The link for a session row and its name in its app, or nil when the session cannot be opened
    /// by a link (a terminal session, or one the app's list does not hold).
    static func resolve(_ item: RunningItem, desktop: DesktopSessionReading?) -> (link: SessionLink, name: String?)? {
        guard item.group == .session, item.agent == "Claude Code", let id = item.agentSessionID,
              UUID(uuidString: id) != nil, let app = item.heldBy else { return nil }
        if app == "Claude" {
            guard let s = desktop?.session(cliSessionID: id), isDesktopID(s.id) else { return nil }
            return (SessionLink(url: "claude://code/continue?session=" + s.id, app: app), s.title)
        }
        if let scheme = editorSchemes[app] {
            return (SessionLink(url: scheme + "://anthropic.claude-code/open?session=" + id.lowercased(), app: app), nil)
        }
        return nil
    }

    /// Adds the links and names to the session rows of one pass.
    static func annotate(_ rows: [RunningItem], desktop: DesktopSessionReading?) -> [RunningItem] {
        rows.map { r in
            guard let found = resolve(r, desktop: desktop) else { return r }
            var r = r
            r.openLink = found.link
            r.sessionName = found.name
            return r
        }
    }
}
