import Foundation

// MARK: - Shared (SPEC §5.7, §5.8, §4.8)

enum UserFileRecheck {
    /// Rebuilds the item from its path, then refuses it (as kept) when the file is not the one that
    /// was scanned: other size or mtime, or opened since the scan.
    static func recheck(_ item: CleanItem, rebuild: (String) -> CleanItem?) -> RecheckResult {
        guard let kind = FS.kind(item.path) else { return .gone }
        guard kind == .file else { return .unverifiable(L("Not a regular file")) }
        guard var cur = rebuild(item.path) else { return .unverifiable(L("No longer listed")) }
        if let was = item.file, let now = cur.file {
            if was.size != now.size || !same(was.modified, now.modified) {
                cur.safety = .keep
                cur.reason = L("Changed since the scan")
            } else if let opened = now.lastOpened, opened.timeIntervalSince(was.lastOpened ?? .distantPast) > 1 {
                cur.safety = .keep
                cur.reason = L("Opened since the scan")
            }
        }
        return .current(cur)
    }

    static func same(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a.timeIntervalSince(b)) < 1
        default: return false
        }
    }

    static func days(since date: Date, now: Date) -> Int { max(0, Int(now.timeIntervalSince(date) / 86_400)) }
}

// MARK: - Installers (SPEC §5.7)

/// `.dmg`, `.pkg`, `.mpkg` directly in `~/Downloads`. Reads only; disk images are attached
/// read-only (and detached) by `DiskImageInspecting`, once per path + size + mtime.
struct InstallerScanner: Scanner, @unchecked Sendable {
    let category = Category.installers
    var metadata: FileMetadataProviding = SystemFileMetadata()
    var images: DiskImageInspecting = HdiutilInspector()
    /// nil = /Applications and ~/Applications.
    var appFolders: [String]? = nil

    static let extensions: Set<String> = ["dmg", "pkg", "mpkg"]

    func scan(_ ctx: ScanContext) async -> [CleanItem] { await offMain { items(ctx) } }

    func items(_ ctx: ScanContext) -> [CleanItem] {
        let folder = UserFileFolders.downloads(home: ctx.home)
        guard FS.isDirectory(folder) else { return [] }
        let files = UserFileFolders.topLevelFiles(folder).filter { Self.extensions.contains(($0 as NSString).pathExtension.lowercased()) }
        guard !files.isEmpty else { return [] }
        let env = Env(names: Set(ScanUtil.list(folder)), mounted: images.mountedImages(),
                      apps: InstalledApps(folders: appFolders ?? InstalledApps.defaultFolders(home: ctx.home)))
        return files.compactMap { classify($0, folder: folder, env: env, ctx) }
    }

    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        UserFileRecheck.recheck(item) { path in
            let folder = (path as NSString).deletingLastPathComponent
            let env = Env(names: Set(ScanUtil.list(folder)), mounted: images.mountedImages(),
                          apps: InstalledApps(folders: appFolders ?? InstalledApps.defaultFolders(home: ctx.home)))
            return classify(path, folder: folder, env: env, ctx)
        }
    }

    struct Env {
        var names: Set<String>
        var mounted: Set<String>
        var apps: InstalledApps
    }

    func classify(_ path: String, folder: String, env: Env, _ ctx: ScanContext) -> CleanItem? {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        guard Self.extensions.contains(ext), FS.kind(path) == .file else { return nil }
        let isPackage = ext != "dmg"
        if isPackage && !ctx.files.includePackages { return nil }
        if metadata.isDataless(path) { return nil }

        let opened = metadata.lastUsedDate(path)
        let added = metadata.addedDate(path)
        var info = UserFileInfo(kind: isPackage ? .package : .diskImage, folder: folder,
                                size: UserFileFolders.size(path) ?? 0, modified: FS.mtime(path),
                                lastOpened: opened, added: added)
        func item(_ safety: Safety, _ reason: String) -> CleanItem {
            CleanItem(id: path, category: .installers, title: name, path: path, repoPath: nil, safety: safety,
                      reason: reason, bytes: FS.allocatedSize(path), lastUsed: opened ?? added ?? info.modified,
                      action: safety == .keep ? nil : .trash([path]), file: info)
        }

        if !metadata.finderTags(path).isEmpty { return item(.keep, L("Has a Finder tag")) }
        if env.mounted.contains(FS.resolvedOrSelf(path)) { return item(.keep, L("Mounted right now")) }
        if let added, ctx.now.timeIntervalSince(added) < 86_400 { return item(.keep, L("Downloaded less than a day ago")) }
        if downloading(name, names: env.names) { return item(.keep, L("Download still in progress")) }
        if isPackage { return item(.review, L("Installer package: check what it installs")) }

        switch images.inspect(path) {
        case .encrypted: return item(.review, L("Encrypted disk image"))
        case .licenseAgreement: return item(.review, L("Has a license agreement"))
        case .unreadable: return item(.review, L("Couldn't read the disk image"))
        case .noApp: return item(.review, L("No app inside"))
        case .app(let appName, let bundleID, let version):
            info.appName = appName
            info.appBundleID = bundleID
            info.appVersion = version
            guard let installed = env.apps.app(bundleID) else {
                return item(.review, L("\(appName) isn't installed"))
            }
            info.installedVersion = installed.version
            info.installedPath = installed.path
            if InstalledApps.compare(installed.version, version) == .orderedAscending {
                return item(.review, L("Installed \(appName) \(installed.version) is older than the installer (\(version))"))
            }
            let since = opened ?? added ?? info.modified
            if ctx.isStale(since, days: ctx.files.installerStaleDays) {
                return item(.safe, L("\(appName) \(installed.version) installed (DMG has \(version))"))
            }
            return item(.review, L("\(appName) \(installed.version) installed, but opened in the last \(ctx.files.installerStaleDays) days"))
        }
    }

    /// A partial download next to the file: `X.dmg.crdownload`, `X.dmg.download`, or one that starts with `X`.
    func downloading(_ name: String, names: Set<String>) -> Bool {
        if names.contains(name + ".crdownload") || names.contains(name + ".download") { return true }
        let stem = (name as NSString).deletingPathExtension
        return names.contains { ($0.hasSuffix(".crdownload") || $0.hasSuffix(".download")) && $0.hasPrefix(stem) }
    }
}

// MARK: - Screenshots (SPEC §5.8)

/// Screenshots and screen recordings directly in the screenshot location and `~/Desktop`.
struct ScreenshotScanner: Scanner, @unchecked Sendable {
    let category = Category.screenshots
    var metadata: FileMetadataProviding = SystemFileMetadata()

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif"]
    static let videoExtensions: Set<String> = ["mov"]
    static let recordingPrefixes = ["Screen Recording", "Bản ghi màn hình"]
    static let prefixes = ["Screenshot", "Screen Shot", "Ảnh màn hình", "Ảnh chụp màn hình"] + recordingPrefixes

    /// macOS' default name: "<prefix> 2026-11-03 …" (EN or VI, compared in NFC).
    static func hasDefaultName(_ name: String) -> Bool {
        let n = name.precomposedStringWithCanonicalMapping
        for p in prefixes {
            let pre = p.precomposedStringWithCanonicalMapping + " "
            guard n.hasPrefix(pre) else { continue }
            let rest = n.dropFirst(pre.count)
            if rest.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil { return true }
        }
        return false
    }

    static func isRecordingName(_ name: String) -> Bool {
        let n = name.precomposedStringWithCanonicalMapping
        return recordingPrefixes.contains { n.hasPrefix($0.precomposedStringWithCanonicalMapping) }
    }

    func scan(_ ctx: ScanContext) async -> [CleanItem] { await offMain { items(ctx) } }

    func folders(_ ctx: ScanContext) -> [String] { UserFileFolders.screenshots(home: ctx.home, runner: ctx.runner) }

    func items(_ ctx: ScanContext) -> [CleanItem] {
        var out: [CleanItem] = []
        for folder in folders(ctx) where FS.isDirectory(folder) {
            let synced = metadata.isCloudSynced(folder: folder, home: ctx.home)
            out += UserFileFolders.topLevelFiles(folder).compactMap { classify($0, folder: folder, synced: synced, ctx) }
        }
        return out
    }

    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        UserFileRecheck.recheck(item) { path in
            let folder = (path as NSString).deletingLastPathComponent
            return classify(path, folder: folder, synced: metadata.isCloudSynced(folder: folder, home: ctx.home), ctx)
        }
    }

    func classify(_ path: String, folder: String, synced: Bool, _ ctx: ScanContext) -> CleanItem? {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        let isVideo = Self.videoExtensions.contains(ext)
        guard Self.imageExtensions.contains(ext) || isVideo, FS.kind(path) == .file else { return nil }
        let defaultName = Self.hasDefaultName(name)
        let spotlight = metadata.isScreenCapture(path) == true
        guard spotlight || defaultName else { return nil }
        // A .mov is a screen recording only with a recording name (or Spotlight says so).
        let recording = isVideo
        if isVideo && !(Self.isRecordingName(name) || spotlight) { return nil }
        if recording && !ctx.files.includeRecordings { return nil }
        if metadata.isDataless(path) { return nil }

        // The file is asked too, in case its folder does not say that it is synced.
        let synced = synced || metadata.isCloudItem(path)
        let modified = FS.mtime(path)
        let captured = metadata.creationDate(path) ?? modified ?? ctx.now
        let minAge = ctx.files.screenshotMinAgeDays
        guard ctx.isStale(captured, days: minAge) else { return nil }   // newer than N days: not listed
        let opened = metadata.lastUsedDate(path)
        let info = UserFileInfo(kind: recording ? .recording : .screenshot, folder: folder,
                                size: UserFileFolders.size(path) ?? 0, modified: modified,
                                lastOpened: opened, added: nil, captured: captured, cloudSynced: synced)
        func item(_ safety: Safety, _ reason: String) -> CleanItem {
            CleanItem(id: path, category: .screenshots, title: name, path: path, repoPath: nil, safety: safety,
                      reason: reason, bytes: FS.allocatedSize(path), lastUsed: opened,
                      action: safety == .keep ? nil : .trash([path]), file: info)
        }

        if !metadata.finderTags(path).isEmpty { return item(.keep, L("Has a Finder tag")) }
        if spotlight && !defaultName { return item(.keep, L("Renamed")) }

        var safety: Safety
        var reason: String
        if let opened, opened.timeIntervalSince(captured) > 60 {
            if ctx.isStale(opened, days: minAge) {
                safety = .review
                let n = UserFileRecheck.days(since: opened, now: ctx.now)
                reason = n == 1 ? L("Last opened 1 day ago") : L("Last opened \(n) days ago")
            } else {
                return item(.keep, L("Opened recently"))
            }
        } else {
            safety = .safe
            let n = UserFileRecheck.days(since: captured, now: ctx.now)
            reason = n == 1 ? L("Taken 1 day ago, not opened since") : L("Taken \(n) days ago, not opened since")
        }
        if synced {
            if safety == .safe { safety = .review }
            reason += " · " + L("Synced by iCloud: moving it to the Trash removes it on every device")
        }
        return item(safety, reason)
    }
}
