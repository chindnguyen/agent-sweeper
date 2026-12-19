import Foundation

/// Sizes measured by the last scan, by item id, in `<data folder>/sizes.json`. A scan shows these at
/// once while `du` measures again in the background (a full walk of simulators, caches and worktrees
/// takes tens of seconds), so the sidebar and the cards show GB instead of a spinner.
/// Display only: nothing that decides what may be cleaned reads a size.
final class SizeCache {
    let fileURL: URL?
    private let lock = NSLock()
    /// Category raw value → item id → bytes.
    private var sizes: [String: [String: Int64]]

    /// `directory` nil = memory only (tests, `--scan-json`).
    init(directory: URL? = SizeCache.defaultDirectory) {
        fileURL = directory?.appendingPathComponent("sizes.json")
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let s = try? JSONDecoder().decode([String: [String: Int64]].self, from: data) {
            sizes = s
        } else {
            sizes = [:]
        }
    }

    static var defaultDirectory: URL { AppEnvironment.current.dataDirectory }

    func size(_ id: String, in c: Category) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        return sizes[c.rawValue]?[id]
    }

    /// After a category is done: its sizes are exactly these (items no longer listed are forgotten).
    func replace(_ c: Category, with measured: [String: Int64]) {
        lock.lock()
        sizes[c.rawValue] = measured
        let snapshot = sizes
        lock.unlock()
        guard let url = fileURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
    }
}
