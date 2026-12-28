import Foundation

/// SPEC §5.4. `~/Library/Developer/Xcode/DerivedData/*`, DerivedData inside checkouts (`CheckoutDerivedData`)
/// and what exports leave in the temporary folder (`XcodeExportFiles`); every item uses `delete`.
struct DerivedDataScanner: Scanner {
    let category = Category.build

    /// Caches shared by every project: safe whatever their age. Like all the rest, skipped while Xcode runs.
    static let sharedDirs = ["ModuleCache.noindex", "SDKExplicitPrecompiledModules", "SDKStatCaches.noindex",
                             "CompilationCache.noindex"]

    static func root(_ ctx: ScanContext) -> String { ctx.path("Library/Developer/Xcode/DerivedData") }

    func scan(_ ctx: ScanContext) async -> [CleanItem] {
        await offMain {
            let root = Self.root(ctx)
            return ScanUtil.list(root).compactMap { Self.item(root + "/" + $0, ctx) }
                + ScanUtil.keepOutside(CheckoutDerivedData.scan(ctx), ctx)
                + [XcodeExportFiles.scan(ctx)].compactMap { $0 }
        }
    }

    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        if item.id == XcodeExportFiles.itemID { return XcodeExportFiles.recheck(item, ctx) }
        guard item.path.hasPrefix(Self.root(ctx) + "/") else { return CheckoutDerivedData.recheck(item, ctx) }
        return ScanUtil.recheckPath(item) { Self.item($0, ctx) }
    }

    static func item(_ path: String, _ ctx: ScanContext) -> CleanItem? {
        let name = (path as NSString).lastPathComponent
        guard !name.hasPrefix("."), FS.isDirectory(path) else { return nil }
        var lastUsed = FS.newestMtime(path, maxDepth: 2)
        let xcode = KnownApp.xcode.bundleID
        let open = ctx.runningOwner([xcode]) != nil

        if sharedDirs.contains(name) {
            let safety: Safety = open ? .keep : .safe
            return CleanItem(id: path, category: .build, title: name, path: path, repoPath: nil, safety: safety,
                             reason: open ? L("Xcode is open")
                                          : L("Shared Xcode cache, rebuilt on next build"),
                             bytes: nil, lastUsed: lastUsed, action: open ? nil : .delete([path]), ownerBundleIDs: [xcode])
        }

        let info = ScanUtil.plist(path + "/info.plist")
        let workspace = info?["WorkspacePath"] as? String
        if let opened = info?["LastAccessedDate"] as? Date, opened > (lastUsed ?? .distantPast) { lastUsed = opened }
        let title = workspace.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            ?? String(name.split(separator: "-").dropLast().joined(separator: "-")).nonEmpty ?? name
        var repo: String? = workspace.flatMap(RepoIndex.repoRoot(for:))
        if repo == nil, let ws = workspace { repo = ctx.repoIndex.repo(for: ws)?.path }

        var safety: Safety
        var reason: String
        // A project on a drive that is not mounted is not gone: its age decides, as for any other.
        if let ws = workspace, FS.presence(ws) == .gone {
            safety = .safe; reason = L("Project no longer exists")
        } else if workspace == nil {
            // No info.plist: we cannot tell what it belongs to → keep (SPEC unclear; safer).
            safety = .keep; reason = L("Unknown build folder")
        } else if ctx.isStale(lastUsed, days: ctx.staleDays) {
            safety = .safe; reason = L("Not built for \(ctx.staleDays)+ days")
        } else {
            safety = .keep; reason = L("Built in the last \(ctx.staleDays) days")
        }
        // Xcode may have the project open, or build it any moment.
        if safety != .keep, open { safety = .keep; reason = L("Xcode is open") }
        var paths: [String] = []
        if safety != .keep {
            do {
                paths = try DerivedDataParts.deletable(path, inCheckout: false)
                if paths.isEmpty { return nil }
            } catch {
                safety = .keep
                reason = (error as? DerivedDataParts.Unreadable)?.reason ?? error.localizedDescription
            }
        }
        return CleanItem(id: path, category: .build, title: title, path: path, repoPath: repo, safety: safety,
                         reason: reason, bytes: nil, lastUsed: lastUsed,
                         action: paths.isEmpty ? nil : .delete(paths), ownerBundleIDs: [xcode])
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
