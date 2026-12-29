import CoreServices
import Foundation

// Reuses folder-size walks between scans (performance only: nothing here decides what may be cleaned,
// and the Executor re-checks every item before acting whatever its size says).
//
// A full scan walks every file of every item: hundreds of GB and millions of files, minutes of kernel
// time on every launch, every few hours and after every clean. Most of it did not change. A walk taken
// at FSEvents id `since` is reused only while all of these hold:
//   • the macOS FSEvents log reports no change in or under any of its folders after `since`
//     (directory level: a file written anywhere below a folder reports that file's folder);
//   • each folder is still the same folder (same device and inode: a folder deleted and made again, or
//     another folder renamed into its place, does not count as unchanged);
//   • its volume still has the same FSEvents store (a volume FSEvents does not track is never reused);
//   • it is younger than `maxAge`, and was taken with the same big-file threshold (growth watching).
// When the log cannot answer (events dropped, ids wrapped, no answer in time) nothing is reused.

/// One change the FSEvents log reports.
struct FolderChange: Equatable {
    /// The folder whose contents changed (no trailing slash).
    var path: String
    var eventID: UInt64
    /// Everything under `path` may have changed (FSEvents asks for a rescan of the subtree, or a volume
    /// was mounted or unmounted there).
    var subtree: Bool = false
}

/// The FSEvents log, injectable for tests.
protocol FolderChangeFeed: Sendable {
    /// The latest event id, taken before walking.
    func currentEventID() -> UInt64
    /// Names the FSEvents store of the volume holding `path`; nil = FSEvents does not track it.
    func volumeID(_ path: String) -> String?
    /// Changes in or under `paths` after `since`; nil when the log cannot say.
    func changes(under paths: [String], since: UInt64) -> [FolderChange]?
}

/// The real FSEvents log (history replay, no live watching).
struct FSEventsFeed: FolderChangeFeed {
    var timeout: TimeInterval = 10

    func currentEventID() -> UInt64 { FSEventsGetCurrentEventId() }

    func volumeID(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    func changes(under paths: [String], since: UInt64) -> [FolderChange]? {
        guard !paths.isEmpty else { return [] }
        final class Box {
            let lock = NSLock()
            var changes: [FolderChange] = []
            var failed = false
            let done = DispatchSemaphore(value: 0)
        }
        let box = Box()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, flags, ids in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self)
            box.lock.lock(); defer { box.lock.unlock() }
            for i in 0..<count {
                let f = Int(flags[i])
                if f & kFSEventStreamEventFlagHistoryDone != 0 { box.done.signal(); continue }
                if f & (kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                        | kFSEventStreamEventFlagEventIdsWrapped) != 0 { box.failed = true; continue }
                guard var raw = paths[i] as? String else { box.failed = true; continue }
                raw.makeContiguousUTF8()
                let subtree = f & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagMount
                                   | kFSEventStreamEventFlagUnmount | kFSEventStreamEventFlagRootChanged) != 0
                box.changes.append(FolderChange(path: WalkCache.normalize(raw), eventID: ids[i], subtree: subtree))
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(since), 0, flags) else { return nil }
        // The callback uses `box` without owning it. A queue of its own can be emptied once the stream is
        // invalidated: on a shared one, a late callback could still run after `box` is gone.
        let queue = DispatchQueue(label: "app.chind.AgentSweeper.folder-changes", qos: .utility)
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
            queue.sync {}
            return nil
        }
        let answered = box.done.wait(timeout: .now() + timeout) == .success
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        queue.sync {}
        box.lock.lock(); defer { box.lock.unlock() }
        return answered && !box.failed ? box.changes : nil
    }
}

/// Walks kept between scans, checked against the FSEvents log before each reuse. Thread safe.
final class WalkCache: @unchecked Sendable {
    struct Entry: Codable, Equatable {
        var category: String
        var paths: [String]
        /// Device and inode of each folder when it was walked.
        var nodes: [[UInt64]]
        var volumes: [String]
        /// Unchanged as of this event id.
        var since: UInt64
        /// When the walk itself ran (a reuse does not make it younger).
        var walked: Date
        var bytes: Int64
        /// Growth watching: the threshold the profile was taken with, and the profile.
        var bigFileMin: Int64?
        var profile: ItemProfile?
    }

    struct Hit {
        var bytes: Int64
        var profile: ItemProfile?
    }

    static let version = 1
    let fileURL: URL?
    let feed: FolderChangeFeed
    let maxAge: TimeInterval
    private let lock = NSLock()
    private var entries: [String: Entry]

    private struct Stored: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    /// `fileURL` nil = memory only.
    init(fileURL: URL?, feed: FolderChangeFeed = FSEventsFeed(), maxAge: TimeInterval = 3 * 86_400) {
        self.fileURL = fileURL
        self.feed = feed
        self.maxAge = maxAge
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let s = try? JSONDecoder().decode(Stored.self, from: data), s.version == Self.version {
            entries = s.entries
        } else {
            entries = [:]
        }
    }

    static var standard: WalkCache {
        WalkCache(fileURL: AppEnvironment.current.dataDirectory.appendingPathComponent("walks.json"))
    }

    /// Event id to stamp walks with: take it before walking, so a change made during a walk shows next time.
    func mark() -> UInt64 { feed.currentEventID() }

    /// The walks of `wanted` (item id → folders) still valid; each one is then good as of `mark`.
    /// `bigFileMin` non-nil = a profile taken with that threshold is needed too.
    func reusable(_ wanted: [String: [String]], bigFileMin: Int64?, mark: UInt64, now: Date = Date()) -> [String: Hit] {
        lock.lock()
        var candidates: [String: Entry] = [:]
        for (id, paths) in wanted {
            guard let e = entries[id], e.paths == paths, now.timeIntervalSince(e.walked) < maxAge,
                  e.walked <= now.addingTimeInterval(60) else { continue }
            if let min = bigFileMin, e.bigFileMin != min || e.profile == nil { continue }
            candidates[id] = e
        }
        lock.unlock()
        guard !candidates.isEmpty else { return [:] }

        // Still the same folders on the same FSEvents store.
        candidates = candidates.filter { _, e in
            zip(e.paths, zip(e.nodes, e.volumes)).allSatisfy { path, nv in
                Self.node(path) == nv.0 && feed.volumeID(path) == nv.1
            }
        }
        guard !candidates.isEmpty else { return [:] }

        let folders = Array(Set(candidates.values.flatMap(\.paths))).sorted()
        let since = candidates.values.map(\.since).min() ?? mark
        guard let changes = feed.changes(under: folders, since: since) else { return [:] }

        let touched = Self.touched(candidates, by: changes)
        var out: [String: Hit] = [:]
        lock.lock()
        for (id, e) in candidates where !touched.contains(id) {
            out[id] = Hit(bytes: e.bytes, profile: e.profile)
            if var cur = entries[id], cur == e { cur.since = max(cur.since, mark); entries[id] = cur }
        }
        lock.unlock()
        return out
    }

    /// The entries with a change in or under one of their folders since they were walked. The log can hold
    /// a million changes and a scan hundreds of folders, so each changed folder is looked up through the
    /// folders above it, never compared with every item.
    static func touched(_ entries: [String: Entry], by changes: [FolderChange]) -> Set<String> {
        var byFolder: [String: [(id: String, since: UInt64)]] = [:]
        for (id, e) in entries {
            for p in e.paths { byFolder[normalize(p), default: []].append((id, e.since)) }
        }
        var out = Set<String>()
        // Newest first: a folder seen before was seen with a later change, and so were all above it.
        var seen = Set<String>()
        var rescans: [String: UInt64] = [:]
        for c in changes.sorted(by: { $0.eventID > $1.eventID }) {
            var folder: String? = normalize(c.path)
            if c.subtree, let f = folder { rescans[f] = max(rescans[f] ?? 0, c.eventID) }
            while let f = folder, seen.insert(f).inserted {
                for e in byFolder[f] ?? [] where c.eventID > e.since { out.insert(e.id) }
                folder = parent(f)
            }
        }
        // Everything below these may have changed: so did an item with one of them above it.
        guard !rescans.isEmpty else { return out }
        for (start, owners) in byFolder {
            var folder: String? = start
            while let f = folder {
                if let id = rescans[f] { for e in owners where id > e.since { out.insert(e.id) } }
                folder = parent(f)
            }
        }
        return out
    }

    /// A walk that just ran (started after `mark`). Folders FSEvents does not track are not kept.
    func store(_ id: String, category: Category, paths: [String], bytes: Int64, bigFileMin: Int64?,
               profile: ItemProfile?, mark: UInt64, now: Date = Date()) {
        var nodes: [[UInt64]] = []
        var volumes: [String] = []
        for p in paths {
            guard let n = Self.node(p), let v = feed.volumeID(p) else { return }
            nodes.append(n); volumes.append(v)
        }
        let e = Entry(category: category.rawValue, paths: paths, nodes: nodes, volumes: volumes, since: mark,
                      walked: now, bytes: bytes, bigFileMin: bigFileMin, profile: profile)
        lock.lock(); entries[id] = e; lock.unlock()
    }

    /// After a category is measured: forget its items no longer listed and walks too old to reuse, then save.
    func finish(_ category: Category, keeping ids: Set<String>, now: Date = Date()) {
        lock.lock()
        entries = entries.filter { id, e in
            (e.category != category.rawValue || ids.contains(id)) && now.timeIntervalSince(e.walked) < maxAge
        }
        lock.unlock()
        save()
    }

    func save() {
        lock.lock()
        let snapshot = Stored(version: Self.version, entries: entries)
        lock.unlock()
        guard let url = fileURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

    // MARK: Helpers

    static func normalize(_ path: String) -> String {
        var p = path
        while p.hasSuffix("/"), p.utf8.count > 1 { p.removeLast() }
        return p
    }

    /// The folder above a normalized path; nil at the top.
    static func parent(_ path: String) -> String? {
        guard path != "/", let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")) else { return nil }
        return slash == path.startIndex ? "/" : normalize(String(path[..<slash]))
    }

    /// `path` is `folder` or below it.
    static func within(_ path: String, _ folder: String) -> Bool {
        let p = normalize(path), f = normalize(folder)
        return p == f || p.hasPrefix(f == "/" ? "/" : f + "/")
    }

    /// Device and inode, without following a symlink.
    static func node(_ path: String) -> [UInt64]? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return [UInt64(UInt32(bitPattern: st.st_dev)), UInt64(st.st_ino)]
    }
}
