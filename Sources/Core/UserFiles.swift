import Foundation
import Darwin
import CoreServices

// MARK: - What a scan read about a user file (SPEC §5.7, §5.8)

/// Installers and screenshots are the user's own files: the scan keeps what it read so the
/// Executor can tell whether the file changed before moving it to the Trash (SPEC §4.8), and so
/// the UI can group and describe it.
struct UserFileInfo: Codable, Hashable {
    enum Kind: String, Codable { case diskImage, package, screenshot, recording }
    var kind: Kind
    /// Folder scanned (the file is directly inside it).
    var folder: String
    /// Logical size and modification time at scan time (re-checked before trashing).
    var size: Int64
    var modified: Date?
    /// Spotlight `kMDItemLastUsedDate`: last time the file was opened.
    var lastOpened: Date?
    /// When the file landed in its folder (downloads).
    var added: Date?
    /// When the screenshot was taken.
    var captured: Date?
    // Installers
    var appName: String? = nil
    var appBundleID: String? = nil
    var appVersion: String? = nil
    var installedVersion: String? = nil
    var installedPath: String? = nil
    // Screenshots
    /// Synced by iCloud, by its folder or on its own: trashing removes it on every device.
    var cloudSynced: Bool = false
}

/// User settings for the two file categories (SPEC §13).
struct UserFileOptions: Equatable {
    var installerStaleDays = 7
    var includePackages = true
    var screenshotMinAgeDays = 14
    var includeRecordings = true
}

// MARK: - Folders

enum UserFileFolders {
    /// `~/Downloads`.
    static func downloads(home: String) -> String { home + "/Downloads" }

    /// Where macOS saves screenshots (`defaults read com.apple.screencapture location`, `~` expanded),
    /// nil when unset or unreadable.
    static func screenshotLocation(home: String, runner: CommandRunning) -> String? {
        let r = runner.run("/usr/bin/defaults", ["read", "com.apple.screencapture", "location"],
                           environment: ProcessInfo.processInfo.environment)
        guard r.code == 0 else { return nil }
        var p = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return nil }
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + p.dropFirst(1) }
        guard p.hasPrefix("/") else { return nil }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// The screenshot location, then always `~/Desktop`; duplicates (after resolving) removed.
    static func screenshots(home: String, runner: CommandRunning) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for f in [screenshotLocation(home: home, runner: runner), home + "/Desktop"].compactMap({ $0 }) {
            if seen.insert(FS.resolvedOrSelf(f)).inserted { out.append(f) }
        }
        return out
    }

    /// Regular files directly inside `folder` (no recursion, symlinks and folders skipped), sorted.
    static func topLevelFiles(_ folder: String) -> [String] {
        ScanUtil.list(folder).filter { !$0.hasPrefix(".") }.map { folder + "/" + $0 }.filter { FS.kind($0) == .file }
    }

    /// Logical size (lstat).
    static func size(_ path: String) -> Int64? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Int64(st.st_size)
    }
}

// MARK: - Metadata (Spotlight, Finder tags, iCloud)

/// Everything read from Spotlight and file flags, behind a protocol so tests can fake it.
protocol FileMetadataProviding {
    /// `kMDItemIsScreenCapture`; nil when Spotlight has no answer.
    func isScreenCapture(_ path: String) -> Bool?
    /// `kMDItemLastUsedDate`.
    func lastUsedDate(_ path: String) -> Date?
    /// `kMDItemContentCreationDate`, else the file's creation date.
    func creationDate(_ path: String) -> Date?
    /// Date added to its folder (`addedToDirectoryDate`), else the creation date.
    func addedDate(_ path: String) -> Date?
    func finderTags(_ path: String) -> [String]
    /// iCloud file whose content is not on this Mac (`SF_DATALESS`).
    func isDataless(_ path: String) -> Bool
    /// The file or folder itself belongs to iCloud Drive (`isUbiquitousItem`).
    func isCloudItem(_ path: String) -> Bool
}

/// The parts of iCloud Desktop & Documents that show on disk.
enum ICloudFolders {
    /// macOS puts this attribute on `~/Desktop` and `~/Documents` while Desktop & Documents is on, as
    /// reported by brunerd.com (2022); Apple does not document it, so it is only one sign among others.
    static let syncAttribute = "com.apple.icloud.desktop"

    static func hasSyncAttribute(_ path: String) -> Bool { getxattr(path, syncAttribute, nil, 0, 0, 0) >= 0 }
}

extension FileMetadataProviding {
    /// The folder is synced by iCloud: it belongs to iCloud Drive or lies inside it, or Desktop &
    /// Documents is on and covers it. That shows as an attribute on the two folders, or as symlinks to
    /// them in iCloud Drive. A real folder named Desktop in iCloud Drive (left behind, or from another
    /// Mac) says nothing about this Desktop.
    func isCloudSynced(folder: String, home: String) -> Bool {
        if isCloudItem(folder) { return true }
        let resolved = FS.resolvedOrSelf(folder)
        let cloud = FS.resolvedOrSelf(home + "/Library/Mobile Documents/com~apple~CloudDocs")
        let own = [home + "/Desktop", home + "/Documents"].map(FS.resolvedOrSelf)
        let links = [cloud + "/Desktop", cloud + "/Documents"].filter(FS.isSymlink).map(FS.resolvedOrSelf)
        var synced = [cloud] + links
        // One switch covers both folders, and macOS may link or mark only one of them.
        if own.contains(where: { links.contains($0) || ICloudFolders.hasSyncAttribute($0) }) { synced += own }
        return synced.contains { resolved == $0 || resolved.hasPrefix($0 + "/") }
    }
}

struct SystemFileMetadata: FileMetadataProviding {
    private func attribute(_ path: String, _ name: String) -> Any? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, name as CFString)
    }

    private func values(_ path: String, _ keys: Set<URLResourceKey>) -> URLResourceValues? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: keys)
    }

    func isScreenCapture(_ path: String) -> Bool? {
        guard let v = attribute(path, "kMDItemIsScreenCapture") else { return nil }
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return nil
    }

    func lastUsedDate(_ path: String) -> Date? { attribute(path, "kMDItemLastUsedDate") as? Date }

    func creationDate(_ path: String) -> Date? {
        (attribute(path, "kMDItemContentCreationDate") as? Date) ?? values(path, [.creationDateKey])?.creationDate
    }

    func addedDate(_ path: String) -> Date? {
        let v = values(path, [.addedToDirectoryDateKey, .creationDateKey])
        return v?.addedToDirectoryDate ?? v?.creationDate
    }

    func finderTags(_ path: String) -> [String] { values(path, [.tagNamesKey])?.tagNames ?? [] }

    func isDataless(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return st.st_flags & UInt32(0x4000_0000) != 0   // SF_DATALESS
    }

    func isCloudItem(_ path: String) -> Bool {
        values(path, [.isUbiquitousItemKey])?.isUbiquitousItem == true
    }
}

// MARK: - Disk images (hdiutil)

/// What a `.dmg` holds, as far as cleaning goes.
enum DiskImageContent: Codable, Hashable {
    case app(name: String, bundleID: String, version: String)
    case noApp
    case licenseAgreement
    case encrypted
    case unreadable
}

protocol DiskImageInspecting {
    /// Paths of disk images attached right now (`hdiutil info -plist`), resolved.
    func mountedImages() -> Set<String>
    /// Reads the app inside a disk image (attached read-only, detached right after).
    func inspect(_ path: String) -> DiskImageContent
}

/// Runs a process with a short time limit; stdin is empty, so nothing can wait on a prompt.
struct TimedProcessRunner: CommandRunning {
    var timeout: TimeInterval = 30

    func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
        ProcessRunner(timeout: timeout).run(executable, args, environment: environment)
    }
}

/// `hdiutil`, read-only: `isencrypted`, `imageinfo`, `attach -readonly -nobrowse -noautoopen
/// -noverify`, `detach`. Results are cached by path + size + mtime so a disk image is attached at
/// most once.
final class HdiutilInspector: DiskImageInspecting {
    static let hdiutil = "/usr/bin/hdiutil"
    let runner: CommandRunning
    let cache: DiskImageCache?
    let mountRoot: String

    init(runner: CommandRunning = TimedProcessRunner(), cache: DiskImageCache? = DiskImageCache.standard(),
         mountRoot: String = NSTemporaryDirectory()) {
        self.runner = runner
        self.cache = cache
        self.mountRoot = mountRoot
    }

    private func hdiutil(_ args: [String]) -> ShellResult {
        runner.run(Self.hdiutil, args, environment: ProcessInfo.processInfo.environment)
    }

    private static func plist(_ text: String) -> Any? {
        // hdiutil may print a deprecation warning on stderr only; stdout is the plist.
        guard let start = text.range(of: "<?xml") else { return nil }
        return try? PropertyListSerialization.propertyList(from: Data(text[start.lowerBound...].utf8), format: nil)
    }

    /// A disk image attached right now, with what it can be detached by.
    private struct Attached {
        var image: String
        var device: String?
        var mounts: [String]
    }

    private func attached() -> [Attached] {
        let r = hdiutil(["info", "-plist"])
        guard r.code == 0, let root = Self.plist(r.out) as? [String: Any],
              let images = root["images"] as? [[String: Any]] else { return [] }
        return images.compactMap { i in
            guard let path = i["image-path"] as? String else { return nil }
            let entities = i["system-entities"] as? [[String: Any]] ?? []
            return Attached(image: FS.resolvedOrSelf(path), device: entities.compactMap { $0["dev-entry"] as? String }.first,
                            mounts: entities.compactMap { $0["mount-point"] as? String }.map(FS.resolvedOrSelf))
        }
    }

    func mountedImages() -> Set<String> {
        var images = attached()
        let old = images.flatMap(\.mounts).filter(isLeftover)
        if !old.isEmpty {
            for m in old {
                detach(m, force: false)   // someone may be looking at it by now
                rmdir((m as NSString).deletingLastPathComponent)
            }
            images = attached()
        }
        return Set(images.map(\.image))
    }

    /// Each image is attached in a folder of its own with this name, so a mount of ours is never taken for
    /// one the user opened.
    static let mountFolderPrefix = "agent-sweeper-image-"
    /// No reading takes this long: an older mount of ours was left by a run that stopped halfway.
    static let leftoverAge: TimeInterval = 600
    /// Wait between two looks for an image that `hdiutil` may still be attaching.
    var settle: TimeInterval = 1

    private func isLeftover(_ mount: String) -> Bool {
        let folder = (mount as NSString).deletingLastPathComponent
        guard (folder as NSString).lastPathComponent.hasPrefix(Self.mountFolderPrefix),
              (folder as NSString).deletingLastPathComponent == WalkCache.normalize(FS.resolvedOrSelf(mountRoot)),
              let made = FS.mtime(folder) else { return false }
        return Date().timeIntervalSince(made) > Self.leftoverAge
    }

    /// `force`: only for a mount this very call made, which nobody else can be using yet.
    private func detach(_ mount: String, force: Bool) {
        if hdiutil(["detach", mount]).code != 0, force { _ = hdiutil(["detach", mount, "-force"]) }
    }

    /// The mounts inside our own folder. `attach` also returns where the user already has the image open.
    private static func own(_ mounts: [String], in folder: String) -> [String] {
        let folders = [folder + "/", FS.resolvedOrSelf(folder) + "/"]
        return mounts.filter { m in folders.contains { m.hasPrefix($0) } }
    }

    /// After an `attach` that failed or ran out of time: macOS may have attached the image all the same, or
    /// do so a moment later. False when it may still come.
    private func detachUnfinished(_ image: String, in folder: String, timedOut: Bool) -> Bool {
        let image = FS.resolvedOrSelf(image)
        var found = false
        var unmounted: String?   // attached with no mount at the last look
        for look in 0..<(timedOut ? 5 : 1) {
            if look > 0 { Thread.sleep(forTimeInterval: settle) }
            let now = attached().filter { $0.image == image }
            let ours = now.flatMap { Self.own($0.mounts, in: folder) }
            // No mount yet may be the user opening it right now: only when it stays so.
            let device = now.first { $0.mounts.isEmpty }?.device
            if ours.isEmpty, device == nil, found { return true }
            ours.forEach { detach($0, force: true) }
            if let device, device == unmounted { detach(device, force: false); found = true }
            if !ours.isEmpty { found = true }
            unmounted = device
        }
        return !timedOut
    }

    func inspect(_ path: String) -> DiskImageContent {
        let key = DiskImageCache.key(path)
        if let key, let hit = cache?.get(key) { return hit }
        let result = read(path)
        if let key { cache?.set(key, result) }
        return result
    }

    private func read(_ path: String) -> DiskImageContent {
        let enc = hdiutil(["isencrypted", path])
        if enc.code == 0, enc.out.lowercased().contains("encrypted: yes") { return .encrypted }
        let info = hdiutil(["imageinfo", "-plist", path])
        if info.code == 0, let d = Self.plist(info.out) as? [String: Any] {
            if Self.find("Software License Agreement", in: d) == true { return .licenseAgreement }
            if Self.find("Encrypted", in: d) == true { return .encrypted }
        }
        let folder = (mountRoot as NSString).appendingPathComponent(Self.mountFolderPrefix + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)) != nil else { return .unreadable }
        // Only ever an empty folder. It stays while the image may still be mounted in it, so that a later
        // scan finds that mount.
        var done = true
        defer { if done { rmdir(folder) } }
        let attach = hdiutil(["attach", "-readonly", "-nobrowse", "-noautoopen", "-noverify",
                              "-mountrandom", folder, "-plist", path])
        guard attach.code == 0, let d = Self.plist(attach.out) as? [String: Any],
              let entities = d["system-entities"] as? [[String: Any]] else {
            done = detachUnfinished(path, in: folder, timedOut: attach.code == -2)
            return .unreadable
        }
        let mounts = entities.compactMap { $0["mount-point"] as? String }
        defer { Self.own(mounts, in: folder).forEach { detach($0, force: true) } }
        for m in mounts {
            for name in ScanUtil.list(m) where name.hasSuffix(".app") {
                if let app = InstalledApps.read(m + "/" + name) {
                    return .app(name: app.name, bundleID: app.bundleID, version: app.version)
                }
            }
        }
        return .noApp
    }

    private static func find(_ key: String, in value: Any) -> Bool? {
        if let d = value as? [String: Any] {
            if let b = d[key] as? Bool { return b }
            for v in d.values { if let r = find(key, in: v) { return r } }
        } else if let a = value as? [Any] {
            for v in a { if let r = find(key, in: v) { return r } }
        }
        return nil
    }
}

/// `installer-cache.json` in the app's data folder: disk image contents by path + size + mtime.
final class DiskImageCache {
    private let url: URL?
    private var entries: [String: DiskImageContent]
    private let lock = NSLock()

    init(url: URL?) {
        self.url = url
        if let url, let d = try? Data(contentsOf: url),
           let e = try? JSONDecoder().decode([String: DiskImageContent].self, from: d) { entries = e } else { entries = [:] }
    }

    static func standard() -> DiskImageCache {
        DiskImageCache(url: AppEnvironment.current.dataDirectory.appendingPathComponent("installer-cache.json"))
    }

    static func key(_ path: String) -> String? {
        guard let size = UserFileFolders.size(path), let m = FS.mtime(path) else { return nil }
        return "\(path)|\(size)|\(Int(m.timeIntervalSince1970))"
    }

    func get(_ key: String) -> DiskImageContent? {
        lock.lock(); defer { lock.unlock() }
        return entries[key]
    }

    func set(_ key: String, _ value: DiskImageContent) {
        lock.lock(); defer { lock.unlock() }
        entries[key] = value
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: url, options: .atomic) }
    }
}

// MARK: - Installed apps

/// Apps in /Applications (and one folder down) and ~/Applications, by bundle id.
struct InstalledApps {
    struct App: Hashable { var name: String; var bundleID: String; var version: String; var path: String }
    private(set) var byBundleID: [String: App] = [:]

    static func defaultFolders(home: String) -> [String] { ["/Applications", home + "/Applications"] }

    init(folders: [String]) {
        for f in folders {
            for name in ScanUtil.list(f) {
                let p = f + "/" + name
                if name.hasSuffix(".app") { add(p) }
                else if FS.isDirectory(p) {
                    for sub in ScanUtil.list(p) where sub.hasSuffix(".app") { add(p + "/" + sub) }
                }
            }
        }
    }

    private mutating func add(_ path: String) {
        guard let app = Self.read(path) else { return }
        // Keep the newest copy when the same app is installed twice.
        if let cur = byBundleID[app.bundleID], Self.compare(cur.version, app.version) != .orderedAscending { return }
        byBundleID[app.bundleID] = app
    }

    func app(_ bundleID: String) -> App? { byBundleID[bundleID] }

    /// Name, bundle id and version from `X.app/Contents/Info.plist`.
    static func read(_ appPath: String) -> App? {
        guard let info = ScanUtil.plist(appPath + "/Contents/Info.plist"),
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String) ?? ""
        let fileName = ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? fileName
        return App(name: name.isEmpty ? fileName : name, bundleID: id, version: version, path: appPath)
    }

    /// Numeric version order: "124.10" > "124.9", "4.38.0" > "4.36".
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = a.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        let pb = b.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
