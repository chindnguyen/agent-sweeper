import Foundation

/// Every Claude Code session Claude Desktop knows, archived ones included, for one question: may this
/// transcript folder be cleaned? Unlike `ClaudeDesktopSessionIndex` (links for running sessions) nothing
/// is left out for its age or size, and what could not be read is reported: a session missing from an
/// incomplete list may still be in use.
struct DesktopSessionList: Equatable {
    /// CLI session ids (the transcripts' names) and folder names under `~/.claude/projects`, lowercased.
    var ids: Set<String> = []
    var folders: Set<String> = []
    var archivedIDs: Set<String> = []
    var archivedFolders: Set<String> = []
    /// False when the list, or one of its files, could not be read.
    var isComplete = true

    enum Status { case listed, archived, unlisted, unknown }

    /// `folder`: a name under `~/.claude/projects`; `cwds`: the working folders its transcripts name;
    /// `sessionIDs`: the sessions it holds. One session still listed is enough for the whole folder.
    func status(folder: String, cwds: [String] = [], sessionIDs: Set<String>) -> Status {
        let names = Set([Self.key(folder)] + cwds.flatMap { Self.keys(cwd: $0) })
        let sessionIDs = Set(sessionIDs.map { $0.lowercased() })
        if !folders.isDisjoint(with: names) || !ids.isDisjoint(with: sessionIDs) { return .listed }
        if !isComplete { return .unknown }
        if !archivedFolders.isDisjoint(with: names) || !archivedIDs.isDisjoint(with: sessionIDs) { return .archived }
        return .unlisted
    }

    /// The name Claude Code gives the transcript folder of a working folder: every character that is not
    /// an ASCII letter or digit becomes `-`.
    static func folderName(_ cwd: String) -> String {
        String(decoding: cwd.utf16.map { u -> UInt8 in
            switch u {
            case 48...57, 65...90, 97...122: return UInt8(u)
            default: return UInt8(ascii: "-")
            }
        }, as: UTF8.self)
    }

    /// Claude Code cuts long names at 200 characters and adds a hash: only the first 200 are compared.
    private static func key(_ folderName: String) -> String { String(folderName.lowercased().prefix(200)) }

    /// `/tmp`, `/var` and `/etc` are links into `/private`: a folder may be recorded either way.
    fileprivate static func keys(cwd: String) -> [String] {
        let short = SessionLinks.folderKey(cwd)
        let isLinked = ["/tmp", "/var", "/etc"].contains { short == $0 || short.hasPrefix($0 + "/") }
        return (isLinked ? [short, "/private" + short] : [short]).map { key(folderName($0)) }
    }
}

/// Reads `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_<id>.json`.
/// The folders are listed on every call (the check right before cleaning must be current); a file is
/// read again only when it changed.
final class DesktopSessionListReader {
    private struct Entry {
        var modified: Date
        var size: Int
        var id: String?
        var cwd: String?
        var archived: Bool
    }

    let root: String
    private let lock = NSLock()
    private var cache: [String: Entry] = [:]

    init(root: String) { self.root = root }

    private static var shared: [String: DesktopSessionListReader] = [:]
    private static let sharedLock = NSLock()

    static func shared(home: String) -> DesktopSessionListReader {
        let root = home + "/Library/Application Support/Claude/claude-code-sessions"
        sharedLock.lock(); defer { sharedLock.unlock() }
        if let r = shared[root] { return r }
        let r = DesktopSessionListReader(root: root)
        shared[root] = r
        return r
    }

    func read() -> DesktopSessionList {
        lock.lock(); defer { lock.unlock() }
        var list = DesktopSessionList()
        // No such folder: Claude Desktop has no Claude Code sessions here.
        if FS.presence(root) == .gone {
            // Unless Claude Desktop's folder is a link to somewhere not there now (an unplugged drive).
            let parent = (root as NSString).deletingLastPathComponent
            list.isComplete = !FS.isSymlink(parent) || FileManager.default.fileExists(atPath: parent)
            cache = [:]
            return list
        }
        var seen: [String: Entry] = [:]
        for account in folders(in: root, &list) {
            for org in folders(in: account, &list) {
                for name in names(in: org, &list) where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let path = org + "/" + name
                    guard let e = entry(path) else { list.isComplete = false; continue }
                    seen[path] = e
                    let keys = e.cwd.map(DesktopSessionList.keys(cwd:)) ?? []
                    if e.archived {
                        list.archivedFolders.formUnion(keys)
                        if let id = e.id { list.archivedIDs.insert(id) }
                    } else {
                        list.folders.formUnion(keys)
                        if let id = e.id { list.ids.insert(id) }
                    }
                }
            }
        }
        cache = seen
        return list
    }

    private func names(in dir: String, _ list: inout DesktopSessionList) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            list.isComplete = false
            return []
        }
        return names
    }

    private func folders(in dir: String, _ list: inout DesktopSessionList) -> [String] {
        names(in: dir, &list).map { dir + "/" + $0 }.filter { path in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
                list.isComplete = false   // a link to nothing, or no permission
                return false
            }
            return isDir.boolValue
        }
    }

    /// nil when the file cannot be read or is not whole JSON (Desktop may be writing it).
    private func entry(_ path: String) -> Entry? {
        let real = FS.isSymlink(path) ? (path as NSString).resolvingSymlinksInPath : path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: real),
              let size = attrs[.size] as? Int, let modified = attrs[.modificationDate] as? Date else { return nil }
        if let old = cache[path], old.modified == modified, old.size == size { return old }
        // These files hold the session's messages too: free each one's objects before the next.
        return autoreleasepool {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: real)),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return Entry(modified: modified, size: size, id: (obj["cliSessionId"] as? String)?.lowercased(),
                         cwd: (obj["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil },
                         archived: (obj["isArchived"] as? Bool) == true)
        }
    }
}
