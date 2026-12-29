import Foundation

/// `cli`: the `agent-sweeper` command, which may touch less than either of the others (`CLICleanSelector`).
enum Trigger: String, Codable { case manual, auto, cli }

enum ExecutionResult: String, Codable { case done, skipped, failed }

/// One line of `history.jsonl` (SPEC §4.6).
struct HistoryEntry: Codable, Equatable {
    var date: Date
    var category: Category
    var path: String
    var action: CleanAction.Kind?
    var bytes: Int64?
    var result: ExecutionResult
    var reason: String
    var trigger: Trigger
    /// true when the dev build only recorded what it would have done (nothing changed on disk).
    var dryRun: Bool? = nil
}

/// Append-only log of everything the Executor did, skipped or failed.
final class HistoryStore {
    let fileURL: URL
    private let lock = NSLock()

    /// `~/Library/Application Support/<bundle id>/`: the dev build and the installed app never share it.
    static var defaultDirectory: URL { AppEnvironment.current.dataDirectory }

    init(directory: URL = HistoryStore.defaultDirectory) {
        fileURL = directory.appendingPathComponent("history.jsonl")
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    @discardableResult
    func append(_ entry: HistoryEntry) -> Bool {
        guard var data = try? Self.encoder.encode(entry) else { return false }
        data.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // O_APPEND: the app and the command line may write at the same time; no line is overwritten.
            let fd = open(fileURL.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            defer { try? h.close() }
            try h.write(contentsOf: data)
            return true
        } catch {
            NSLog("Agent Sweeper: cannot write history: \(error)")
            return false
        }
    }

    /// The last `limit` entries, oldest first, read from the end of the file: nothing is ever removed from the
    /// history, and the window reads this on its main thread.
    func loadRecent(_ limit: Int) -> [HistoryEntry] {
        lock.lock(); defer { lock.unlock() }
        guard let h = try? FileHandle(forReadingFrom: fileURL) else { return [] }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return [] }
        var window: UInt64 = 256 * 1024
        while true {
            let start = size > window ? size - window : 0
            guard (try? h.seek(toOffset: start)) != nil, let data = try? h.read(upToCount: Int(size - start)) else { return [] }
            var lines = data.split(separator: 0x0A)
            // The window may begin inside a line.
            if start > 0, !lines.isEmpty { lines.removeFirst() }
            var out: [HistoryEntry] = []
            for line in lines.reversed() where out.count < limit {
                if let e = try? Self.decoder.decode(HistoryEntry.self, from: Data(line)) { out.append(e) }
            }
            if out.count >= limit || start == 0 { return out.reversed() }
            window *= 8
        }
    }

    /// All entries, oldest first. Lines that do not parse are skipped. Slow for a long history: call it off
    /// the main thread.
    func load() -> [HistoryEntry] {
        lock.lock(); defer { lock.unlock() }
        guard let s = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { try? Self.decoder.decode(HistoryEntry.self, from: Data($0.utf8)) }
    }
}
