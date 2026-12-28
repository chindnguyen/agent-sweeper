import Foundation

/// SPEC §5.4: DerivedData inside a checkout (`xcodebuild -derivedDataPath build/dd`), in the repos of the
/// project folders and their linked worktrees. Found by what it holds, not by name, and only when git
/// ignores it. What else is in `build/` (archives, exports, logs) is never touched.
enum CheckoutDerivedData {
    /// Built longer ago than this: can be picked by hand, before it counts as safe.
    static let reviewDays = 3

    struct Checkout {
        var path: String
        /// The main checkout.
        var repo: String
        var isLinked: Bool
        var isLocked: Bool
        /// Checkouts of the same repo inside this one: what runs in them does not use this one.
        var nested: [String]
    }

    // MARK: Scan

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        let checkouts = Parallel.map(ctx.repoIndex.repos.map(\.path)) { Self.checkouts(repo: $0, ctx) }.flatMap { $0 }
        let found = Parallel.map(checkouts) { c in find(in: c.path).map { (checkout: c, path: $0) } }.flatMap { $0 }
        guard !found.isEmpty else { return [] }
        let using = ctx.inUse.snapshot()
        let rows = Parallel.map(found) { f in item(f.path, in: f.checkout, ctx, using).map { (f.checkout, $0) } }.compactMap { $0 }
        // A worktree that is offered for removal takes its build data with it: listing both would count
        // the same bytes twice.
        let linked = rows.map { $0.0 }.filter(\.isLinked)
        guard ctx.listsWorktrees, !linked.isEmpty else { return rows.map { $0.1 } }
        let inspector = WorktreeInspector(runner: ctx.runner)
        // Every worktree when that is read for its own category anyway, else only those that matter here.
        let infos = ctx.sharesWorktrees
            ? ctx.worktreeInfos.read(for: .build) { inspector.scan(repos: ctx.repoIndex.repos.map(\.path)) }
            : inspector.scan(repos: Set(linked.map(\.repo)).sorted(), only: Set(linked.map(\.path)))
        let removable = Set(infos.compactMap { info -> String? in
            guard case .gitWorktreeRemove? = info.cleanItem(idleDays: ctx.idleDays, mergedIdleDays: ctx.mergedIdleDays).action,
                  using.reason(for: [info.path]) == nil else { return nil }
            return FS.resolvedOrSelf(info.path)
        })
        return rows.filter { !removable.contains($0.0.path) }.map { $0.1 }
    }

    // MARK: Re-check

    static func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        guard FS.exists(item.path) else { return .gone }
        guard let repo = item.repoPath else { return .unverifiable(L("No repo")) }
        let path = FS.resolvedOrSelf(item.path)
        let owner = checkouts(repo: repo, ctx).filter { WalkCache.within(path, $0.path) }.max { $0.path.count < $1.path.count }
        guard let owner else { return .gone }
        // Reads the whole folder, so only here: someone may have cloned or edited something in it.
        let inner = WorktreeInspector(runner: ctx.runner).innerCheckout(in: item.path)
        guard var now = Self.item(item.path, in: owner, ctx, ctx.inUse) else { return .gone }
        switch inner {
        case .none:
            if case .delete(let paths)? = now.action, paths.contains(where: { holdsArchive($0, levels: .max) }) { keep(&now, archiveReason) }
        case .found(let rel): keep(&now, L("contains git checkout \(rel)"))
        case .unreadable(let rel): keep(&now, L("could not look inside \(rel)"))
        }
        // Last, on processes read now: the search above can take a while.
        if now.action != nil, let why = inUse(owner, ctx, ctx.inUse) { keep(&now, why) }
        return .current(now)
    }

    // MARK: Finding

    /// The main checkout and its linked worktrees that are on disk (resolved paths).
    static func checkouts(repo: String, _ ctx: ScanContext) -> [Checkout] {
        let main = FS.resolvedOrSelf(repo)
        let linked = WorktreeInspector(runner: ctx.runner).listWorktrees(repo: repo)
            .filter { !$0.prunable && FS.isDirectory($0.path) && FS.exists($0.path + "/.git") }
            .map { (path: FS.resolvedOrSelf($0.path), locked: $0.locked) }
        let all = [main] + linked.map(\.path)
        func nested(_ p: String) -> [String] { all.filter { $0 != p && WalkCache.within($0, p) } }
        return [Checkout(path: main, repo: main, isLinked: false, isLocked: false, nested: nested(main))]
            + linked.map { Checkout(path: $0.path, repo: main, isLinked: true, isLocked: $0.locked, nested: nested($0.path)) }
    }

    /// Folders not worth a look: hidden ones, dependencies, packages.
    private static func isSkipped(_ name: String) -> Bool {
        name.hasPrefix(".") || ["node_modules", "Pods", "Carthage"].contains(name)
            || ["xcassets", "xcodeproj", "xcworkspace", "xcarchive", "xcresult", "app", "framework", "xcframework", "bundle"]
                .contains((name as NSString).pathExtension)
    }

    /// DerivedData folders in a checkout: up to three folders down, and three more below each `build` or
    /// `DerivedData`. Never in another checkout inside it, never through a symlink.
    static func find(in checkout: String) -> [String] {
        var out: [String] = []
        var queue = [(path: checkout, left: 3)]
        while let (dir, left) = queue.popLast() {
            guard let entries = FS.subfolders(dir) else { continue }
            if dir != checkout {
                if entries.hasGit { continue }
                if entries.folders.contains("Build"), workspace(dir, in: checkout) != nil { out.append(dir); continue }
            }
            for f in entries.folders where !isSkipped(f) {
                let isBuild = ["build", "deriveddata"].contains(f.lowercased())
                if isBuild { queue.append((dir + "/" + f, 3)) } else if left > 0 { queue.append((dir + "/" + f, left - 1)) }
            }
        }
        return out.sorted()
    }

    /// What Xcode notes in the folder it builds into, when that is a project of this same checkout.
    private static func workspace(_ dir: String, in checkout: String) -> [String: Any]? {
        guard FS.kind(dir + "/info.plist") == .file, let info = ScanUtil.plist(dir + "/info.plist"),
              let path = info["WorkspacePath"] as? String,
              WalkCache.within(FS.resolvedOrSelf(path).lowercased(), checkout.lowercased()) else { return nil }
        return info
    }

    // MARK: Classifying

    /// What Xcode writes at the top of a DerivedData folder. Anything else there is someone's (`-resultBundlePath`,
    /// a log, an archive) and stays. `Build` and `info.plist` last: until the rest is gone, the folder is still
    /// recognized.
    static let xcodeEntries = ["Index", "Index.noindex", "TextIndex", "Logs", "SourcePackages",
                               "ModuleCache", "ModuleCache.noindex", "SDKStatCaches.noindex",
                               "SDKExplicitPrecompiledModules", "CompilationCache.noindex", "Build", "info.plist"]

    /// The item as it is now; nil when it is not DerivedData of this checkout that git ignores.
    static func item(_ path: String, in c: Checkout, _ ctx: ScanContext, _ using: InUseChecking) -> CleanItem? {
        let real = FS.resolvedOrSelf(path)
        guard FS.isDirectory(path), real != c.path, WalkCache.within(real, c.path), FS.isDirectory(path + "/Build"),
              let info = workspace(path, in: c.path),
              // A build of another checkout inside this one: what runs there would not count as using it.
              !c.nested.contains(where: { workspace(path, in: $0) != nil }) else { return nil }
        let rel = String(real.dropFirst(c.path.count + 1))
        guard Shell.git(["check-ignore", "-q", "--", "./" + rel], in: c.path, runner: ctx.runner).code == 0 else { return nil }
        let tracked = Shell.git(["ls-files", "--", ":(literal,icase)" + rel], in: c.path, runner: ctx.runner)
        guard tracked.code == 0, tracked.out.isEmpty else { return nil }

        var lastUsed = FS.newestMtime(path, maxDepth: 2)
        if let opened = info["LastAccessedDate"] as? Date, opened > (lastUsed ?? .distantPast) { lastUsed = opened }

        let entries = ScanUtil.list(path).filter { $0 != ".DS_Store" }
        // Test results can't be made again: `Logs` stays whole when it has some.
        let keepsLogs = holds(["xcresult"], path + "/Logs", levels: .max)
        let paths = !keepsLogs && entries.allSatisfy(xcodeEntries.contains) ? [path]
            : xcodeEntries.filter { entries.contains($0) && !(keepsLogs && $0 == "Logs") }.map { path + "/" + $0 }

        // A linked worktree is left behind sooner than the main checkout.
        let safeDays = c.isLinked ? min(ctx.idleDays, ctx.staleDays) : ctx.staleDays
        let safety: Safety
        let reason: String
        if ctx.isStale(lastUsed, days: safeDays) {
            safety = .safe; reason = L("Not built for \(safeDays)+ days")
        } else if ctx.isStale(lastUsed, days: reviewDays) {
            let days = lastUsed.map { Int(ctx.now.timeIntervalSince($0) / 86400) } ?? reviewDays
            safety = .review; reason = L("Built \(days) days ago; the next build starts from scratch")
        } else {
            safety = .keep; reason = L("Built in the last \(reviewDays) days")
        }
        var item = CleanItem(id: path, category: .build, title: (c.path as NSString).lastPathComponent + "/" + rel, path: path,
                             repoPath: c.repo, safety: safety, reason: reason, bytes: nil, lastUsed: lastUsed,
                             action: safety == .keep ? nil : .delete(paths))
        guard safety != .keep else { return item }
        if c.isLocked {
            keep(&item, L("Locked"))
        } else if paths.contains(where: { holdsArchive($0, levels: 4) }) {
            keep(&item, archiveReason)
        } else if let why = inUse(c, ctx, using) {
            keep(&item, why)
        }
        return item
    }

    private static func keep(_ item: inout CleanItem, _ why: String) {
        item.safety = .keep
        item.action = nil
        item.reason = why
    }

    /// Why the checkout is in use, or nil. The whole checkout, not only the folder: a build names that
    /// relative to where it runs.
    private static func inUse(_ c: Checkout, _ ctx: ScanContext, _ using: InUseChecking) -> String? {
        using.reason(for: spellings(c.path, ctx), except: c.nested.flatMap { spellings($0, ctx) })
    }

    /// A resolved path as a command line may give it: through a project folder that is a link, or without
    /// the `/private` in front of `/tmp` and `/var`.
    static func spellings(_ path: String, _ ctx: ScanContext) -> [String] {
        var out = [path]
        for folder in ctx.projectFolders.map(WalkCache.normalize) {
            let real = FS.resolvedOrSelf(folder)
            if real != folder, WalkCache.within(path, real) { out.append(folder + path.dropFirst(real.count)) }
        }
        for p in ["/private/tmp/", "/private/var/"] where path.hasPrefix(p) { out.append(String(path.dropFirst("/private".count))) }
        return out
    }

    private static var archiveReason: String { L("Holds an Xcode archive, an exported app or test results") }

    /// What someone put with the build data and no build makes again: an archive (needed to read crash
    /// logs), an exported app, a disk image, a package, test results.
    private static func holdsArchive(_ path: String, levels: Int) -> Bool {
        holds(["xcarchive", "ipa", "dmg", "pkg", "xcresult"], path, levels: levels)
    }

    /// `path` is, or holds at most `levels` folders down, something with one of these extensions. Follows no
    /// link. Leaves out dependencies, whose test files include some, and Xcode's own caches.
    private static func holds(_ extensions: Set<String>, _ path: String, levels: Int) -> Bool {
        func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }
        func isSkipped(_ name: String) -> Bool {
            ["SourcePackages", "Index", "Index.noindex", "TextIndex", "ModuleCache", "ModuleCache.noindex", "SDKStatCaches.noindex",
             "SDKExplicitPrecompiledModules", "CompilationCache.noindex"].contains(name)
                || ["app", "framework", "xcframework", "bundle", "xctest", "appex", "dsym"].contains(ext(name))
        }
        if extensions.contains(ext(path)) { return true }
        // The whole folder may have any name (`-derivedDataPath build/Index`).
        guard FS.isDirectory(path), FS.isDirectory(path + "/Build") || !isSkipped((path as NSString).lastPathComponent) else { return false }
        var queue = [(path: path, left: levels)]
        while let (dir, left) = queue.popLast() {
            for name in ScanUtil.list(dir) {
                if extensions.contains(ext(name)) { return true }
                if left > 0, !isSkipped(name), FS.isDirectory(dir + "/" + name) { queue.append((dir + "/" + name, left - 1)) }
            }
        }
        return false
    }
}

/// The state of every worktree, for two scanners of one scan: it takes many git commands and a walk of
/// the merged ones. The first to ask reads it, the other waits and gets the same answer, once.
final class SharedWorktreeInfos: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: (reader: Category, infos: [WorktreeInfo])?

    func read(for reader: Category, _ make: () -> [WorktreeInfo]) -> [WorktreeInfo] {
        lock.lock(); defer { lock.unlock() }
        if let k = kept, k.reader != reader { kept = nil; return k.infos }
        let infos = make()
        kept = (reader, infos)
        return infos
    }
}
